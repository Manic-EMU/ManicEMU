//
//  TVTransferClient.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import CryptoKit
import Network
import RealmSwift
import IceCream
import KeychainAccess
#if canImport(CocoaAsyncSocket)
import CocoaAsyncSocket
#endif

/// Apple TV side of Transfer mode. The iPhone / iPad host owns the data:
/// the TV mirrors its library from a Realm snapshot, pulls ROMs and saves on demand,
/// and writes changed records and save files back (see `ManicTransferProtocol`).
final class TVTransferClient {
    static let shared = TVTransferClient()
    static let stateDidChange = Notification.Name("TVTransferClientStateDidChange")
    
    /// A paired host. The token lives in the Keychain with the rest of the record.
    struct HostRecord: Codable, Equatable {
        let hostId: String
        var hostName: String
        /// Last reachable `host:port`; refreshed through Bonjour when it stops answering.
        var address: String
        var token: String
        var appVersion: String
        /// Marketing name from the host, e.g. "iPhone 18 Pro Max". Empty for records saved before it existed.
        var deviceModel: String
        /// TCP port of the host heartbeat listener. Zero until `/v1/info` reports it.
        var tcpPort: Int
        
        init(hostId: String, hostName: String, address: String, token: String, appVersion: String, deviceModel: String, tcpPort: Int) {
            self.hostId = hostId
            self.hostName = hostName
            self.address = address
            self.token = token
            self.appVersion = appVersion
            self.deviceModel = deviceModel
            self.tcpPort = tcpPort
        }
        
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hostId = try container.decode(String.self, forKey: .hostId)
            hostName = try container.decode(String.self, forKey: .hostName)
            address = try container.decode(String.self, forKey: .address)
            token = try container.decode(String.self, forKey: .token)
            appVersion = try container.decode(String.self, forKey: .appVersion)
            deviceModel = try container.decodeIfPresent(String.self, forKey: .deviceModel) ?? ""
            tcpPort = try container.decodeIfPresent(Int.self, forKey: .tcpPort) ?? 0
        }
        
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(hostId, forKey: .hostId)
            try container.encode(hostName, forKey: .hostName)
            try container.encode(address, forKey: .address)
            try container.encode(token, forKey: .token)
            try container.encode(appVersion, forKey: .appVersion)
            try container.encode(deviceModel, forKey: .deviceModel)
            try container.encode(tcpPort, forKey: .tcpPort)
        }
        
        private enum CodingKeys: String, CodingKey {
            case hostId, hostName, address, token, appVersion, deviceModel, tcpPort
        }
    }
    
    /// A host found through Bonjour, not yet resolved or paired.
    struct DiscoveredHost: Equatable {
        let name: String
        let endpoint: NWEndpoint
        /// From the host's Bonjour TXT. Empty until the record arrives.
        let deviceModel: String
        let appVersion: String
        /// Stable id from the host's TXT or `/v1/info`. Empty until either arrives.
        let hostId: String
    }
    
    enum State: Equatable {
        case idle, connecting, syncing, ready, offline
    }
    
    enum TransferError: Error {
        case unreachable
        case versionMismatch(hostVersion: String)
        case wrongCode
        case unauthorized
        case pairingExpired
        case server(Int)
        case invalidResponse
        
        var message: String {
            switch self {
            case .unreachable: return R.string.localizable.tvTransferErrorUnreachable()
            case .versionMismatch(let hostVersion): return R.string.localizable.tvTransferErrorVersion(hostVersion, R.Config.AppVersion)
            case .wrongCode: return R.string.localizable.tvTransferErrorWrongCode()
            case .unauthorized, .pairingExpired: return R.string.localizable.tvTransferPairingExpired()
            case .server, .invalidResponse: return R.string.localizable.tvTransferErrorServer()
            }
        }
    }
    
    /// Records and files waiting to be written back to the host.
    private struct PendingQueue: Codable {
        /// `"<recordType>|<primaryKey>"`
        var records: [String] = []
        /// Wire paths, e.g. `Documents/Nestopia/Game.srm`.
        var files: [String] = []
        var isEmpty: Bool { records.isEmpty && files.isEmpty }
    }
    
    private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
            guard blockLibraryUntilReady, state == .ready || state == .offline || state == .idle else { return }
            blockLibraryUntilReady = false
            DispatchQueue.main.async { UIView.hideLoading() }
        }
    }
    
    private(set) var currentHost: HostRecord?
    private var pending = PendingQueue()
    private var etags: [String: String] = [:]
    private var notificationTokens: [NotificationToken] = []
    private var saveFlushObserver: Any?
    private var isFlushing = false
    private var isRefreshing = false
    /// Bumped by `stop`. In-flight pulls compare it so they do not open the next mode's Realm.
    private var sessionID = 0
    /// A pull started while another was running. It runs once the current one finishes.
    private var refreshQueued = false
    /// The queued pull should discard the TV's Settings / Theme / mapping queue and take the host's.
    private var refreshQueuedPreferHost = false
    /// First entry stays behind a loading cover until the library, BIOS and Shaders have arrived.
    private var blockLibraryUntilReady = false
    private var flushWorkItem: DispatchWorkItem?
    /// Games whose ROM / saves were refreshed for the launch in progress.
    private var preparedGameIds = Set<String>()
    /// True while the heartbeat socket is accepted. File transfers still go over HTTP.
    private var linkUp = false
    /// Set after the user picks offline use, until the host comes back and drops again.
    private var offlineAlertSuppressed = false
    private var repairPending = false
    private var latestHeartbeat: TransferHeartbeat.Payload?
    private var syncedHeartbeat: TransferHeartbeat.Payload?
    /// The first heartbeat after a fresh pull is the baseline, not another reason to pull.
    private var acceptNextHeartbeatAsBaseline = false
    private var lastPing = Date.distantPast
    private var pingTimer: DispatchSourceTimer?
    private var suppressLinkLoss = false
    private let heartbeatClient = TransferHeartbeatClient()
    
    private static let keychain = Keychain(service: R.Config.AppIdentifier + ".tv.transfer-hosts")
    private static let hostsKey = "Hosts"
    private static let lastConnectedHostKey = "TVTransferLastConnectedHostId"
    
    /// Host that last completed a probe or a pairing. Top Shelf uses it for the transfer card.
    static var lastConnectedHostId: String? {
        UserDefaults.standard.string(forKey: lastConnectedHostKey)
    }
    
    static func rememberLastConnectedHost(_ hostId: String) {
        guard !hostId.isEmpty else { return }
        UserDefaults.standard.set(hostId, forKey: lastConnectedHostKey)
    }
    
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    
    private init() {}
    
    // MARK: Status
    
    var pendingWriteBackCount: Int {
        pending.records.count + pending.files.count
    }
    
    /// Line shown in Settings next to the mode name.
    var statusSummary: String? {
        guard let currentHost else { return nil }
        var text: String
        switch state {
        case .idle, .connecting: text = R.string.localizable.tvTransferStatusConnecting()
        case .syncing: text = R.string.localizable.tvTransferStatusSyncing()
        case .ready: text = R.string.localizable.tvTransferStatusConnected(currentHost.hostName)
        case .offline: text = R.string.localizable.tvTransferStatusOffline()
        }
        if pendingWriteBackCount > 0 {
            text += " · " + R.string.localizable.tvTransferPendingCount(pendingWriteBackCount)
        }
        return text
    }
    
    // MARK: Paired hosts
    
    var pairedHosts: [HostRecord] {
        guard let data = try? Self.keychain.getData(Self.hostsKey),
              let hosts = try? JSONDecoder().decode([HostRecord].self, from: data) else { return [] }
        return hosts
    }
    
    private func saveHost(_ host: HostRecord) {
        var hosts = pairedHosts.filter { $0.hostId != host.hostId }
        hosts.append(host)
        if let data = try? JSONEncoder().encode(hosts) {
            try? Self.keychain.set(data, key: Self.hostsKey)
        }
    }
    
    /// Remove a host, its token and its cached library. Tells the host to revoke when reachable.
    func forget(hostId: String) {
        if let host = pairedHosts.first(where: { $0.hostId == hostId }) {
            Task { _ = try? await self.send(host: host, method: "POST", path: ManicTransferProtocol.Endpoint.unpair) }
        }
        let hosts = pairedHosts.filter { $0.hostId != hostId }
        if let data = try? JSONEncoder().encode(hosts) {
            try? Self.keychain.set(data, key: Self.hostsKey)
        }
        UserDefaults.standard.removeObject(forKey: Self.pendingKey(hostId))
        if Self.lastConnectedHostId == hostId {
            UserDefaults.standard.removeObject(forKey: Self.lastConnectedHostKey)
        }
        TVStorage.shared.removeModeData(.transfer(hostId: hostId))
        TVTopShelfPublisher.shared.publish()
    }
    
    /// Check that a saved host is serving before the library is opened.
    func probe(hostId: String, completion: @escaping (Result<Void, TransferError>) -> Void) {
        guard let host = pairedHosts.first(where: { $0.hostId == hostId }) else {
            completion(.failure(.unreachable))
            return
        }
        Task {
            let result: Result<Void, TransferError>
            switch await ensureReachable(host) {
            case .host:
                result = .success(())
            case .incompatible(let hostVersion):
                result = .failure(.versionMismatch(hostVersion: hostVersion))
            case .down:
                result = .failure(.unreachable)
            }
            await MainActor.run {
                if case .success = result {
                    Self.rememberLastConnectedHost(hostId)
                }
                completion(result)
            }
        }
    }
    
    private static var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? "AppleTV"
    }
    
    // MARK: Pairing
    
    /// Resolve a Bonjour result, check versions and exchange the six-digit code for a token.
    func pair(with discovered: DiscoveredHost, code: String, completion: @escaping (Result<HostRecord, TransferError>) -> Void) {
        Task {
            let result: Result<HostRecord, TransferError>
            do {
                guard let address = await Self.resolve(discovered.endpoint) else { throw TransferError.unreachable }
                let info = try await fetchInfo(address: address)
                guard ManicTransferProtocol.isCompatible(info) else { throw TransferError.versionMismatch(hostVersion: info.appVersion) }
                let body = ManicTransferProtocol.PairRequest(code: code, deviceId: Self.deviceId, deviceName: UIDevice.current.name)
                var request = URLRequest(url: Self.url(address: address, path: ManicTransferProtocol.Endpoint.pair))
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == ManicTransferProtocol.ErrorCode.forbidden.rawValue { throw TransferError.wrongCode }
                guard status == 200 else { throw TransferError.server(status) }
                let pairResponse = try JSONDecoder().decode(ManicTransferProtocol.PairResponse.self, from: data)
                let host = HostRecord(hostId: pairResponse.host.hostId,
                                      hostName: pairResponse.host.hostName,
                                      address: address,
                                      token: pairResponse.token,
                                      appVersion: pairResponse.host.appVersion,
                                      deviceModel: pairResponse.host.deviceModel.isEmpty ? discovered.deviceModel : pairResponse.host.deviceModel,
                                      tcpPort: pairResponse.host.tcpPort)
                saveHost(host)
                Self.rememberLastConnectedHost(host.hostId)
                result = .success(host)
            } catch let error as TransferError {
                result = .failure(error)
            } catch {
                result = .failure(.unreachable)
            }
            await MainActor.run { completion(result) }
        }
    }
    
    // MARK: Session lifecycle
    
    /// Called after `TVStorage.activate(.transfer)` and `Database.setup`.
    func start(hostId: String) {
        stop()
        suppressLinkLoss = false
        guard let host = pairedHosts.first(where: { $0.hostId == hostId }) else {
            state = .offline
            return
        }
        currentHost = host
        blockLibraryUntilReady = true
        UIView.makeLoading()
        loadPersistedState()
        observeLocalChanges()
        saveFlushObserver = NotificationCenter.default.addObserver(forName: .tvGameSavesDidFlush, object: nil, queue: .main) { [weak self] notification in
            guard let self, let gameId = notification.object as? String else { return }
            let didExit = notification.userInfo?[tvGameDidExitKey] as? Bool == true
            self.handleSavesFlushed(gameId: gameId, didExit: didExit)
        }
        heartbeatClient.owner = self
        startPingWatch()
        refresh(preferHostLibrary: true)
    }
    
    func stop() {
        sessionID += 1
        isRefreshing = false
        refreshQueued = false
        refreshQueuedPreferHost = false
        notificationTokens.forEach { $0.invalidate() }
        notificationTokens.removeAll()
        if let saveFlushObserver {
            NotificationCenter.default.removeObserver(saveFlushObserver)
        }
        saveFlushObserver = nil
        flushWorkItem?.cancel()
        suppressLinkLoss = true
        heartbeatClient.disconnect()
        pingTimer?.cancel()
        pingTimer = nil
        linkUp = false
        latestHeartbeat = nil
        syncedHeartbeat = nil
        currentHost = nil
        pending = PendingQueue()
        etags = [:]
        preparedGameIds.removeAll()
        state = .idle
    }
    
    /// Scene became active again: retry write-backs and re-sync when idle.
    func resume() {
        guard currentHost != nil else { return }
        refresh(preferHostLibrary: !linkUp)
    }
    
    func discardPendingWriteBacks() {
        pending = PendingQueue()
        savePending()
        NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
    }
    
    /// Write back first, then mirror the host. A snapshot is never merged over unsent game changes.
    /// `ignoreGaming` is for the pull that follows a successful game-end write-back.
    /// `preferHostLibrary` drops queued Settings, Theme, Prefference and ControllerMapping so edits
    /// made on the host while it was stopped are not overwritten by the TV's older copy before the pull.
    private func refresh(ignoreGaming: Bool = false, preferHostLibrary: Bool = false) {
        guard currentHost != nil else { return }
        if isRefreshing {
            refreshQueued = true
            if preferHostLibrary { refreshQueuedPreferHost = true }
            return
        }
        guard let host = currentHost else { return }
        let session = self.sessionID
        isRefreshing = true
        state = .connecting
        Task {
            defer { self.releaseRefresh(session: session) }
            if preferHostLibrary {
                await MainActor.run { self.dropPendingHostConfig() }
            }
            switch await self.ensureReachable(host) {
            case .down:
                guard await self.isSession(session) else { return }
                await MainActor.run { self.markLinkDown() }
                return
            case .incompatible(let hostVersion):
                guard await self.isSession(session) else { return }
                await MainActor.run {
                    self.state = .offline
                    UIView.makeToast(message: R.string.localizable.tvTransferErrorVersion(hostVersion, R.Config.AppVersion))
                }
                return
            case .host(let reachable):
                guard await self.isSession(session) else { return }
                await MainActor.run {
                    guard session == self.sessionID else { return }
                    self.currentHost = reachable
                    self.connectHeartbeat(to: reachable)
                }
                guard await self.isSession(session) else { return }
                let flushed = await self.flushNow()
                guard await self.isSession(session) else { return }
                let canPull = await MainActor.run {
                    flushed && self.pending.isEmpty && (ignoreGaming || !PlayViewController.isGaming)
                }
                guard canPull else {
                    await MainActor.run {
                        guard session == self.sessionID else { return }
                        self.state = flushed ? .ready : .offline
                    }
                    return
                }
                await MainActor.run {
                    guard session == self.sessionID else { return }
                    self.state = .syncing
                }
                guard await self.isSession(session) else { return }
                let baseline = await MainActor.run { self.latestHeartbeat }
                do {
                    try await self.pullSnapshot(from: reachable)
                    guard await self.isSession(session) else { return }
                    try await self.pullDocumentsTree(host: reachable, root: "BIOS")
                    try await self.pullDocumentsTree(host: reachable, root: "Shaders")
                    await MainActor.run {
                        guard session == self.sessionID else { return }
                        self.finishPull(startedFrom: baseline)
                        if !self.refreshQueued { self.state = .ready }
                    }
                    guard await self.isSession(session) else { return }
                    await self.prefetchMissingAssets(from: reachable)
                } catch is SessionEnded {
                    return
                } catch TransferError.pairingExpired {
                    guard await self.isSession(session) else { return }
                    await MainActor.run { self.notePairingExpired() }
                } catch {
                    Log.error("TV transfer snapshot failed: \(error)")
                    await MainActor.run {
                        guard session == self.sessionID else { return }
                        self.state = .offline
                    }
                }
            }
        }
    }
    
    /// The transfer session ended while this pull was still running.
    private struct SessionEnded: Error {}
    
    private func isSession(_ session: Int) async -> Bool {
        await MainActor.run { session == self.sessionID }
    }
    
    private func releaseRefresh(session: Int) {
        Task { @MainActor in
            guard session == self.sessionID else { return }
            self.isRefreshing = false
            guard self.refreshQueued else { return }
            self.refreshQueued = false
            let preferHostLibrary = self.refreshQueuedPreferHost
            self.refreshQueuedPreferHost = false
            self.refresh(ignoreGaming: true, preferHostLibrary: preferHostLibrary)
        }
    }
    
    /// Remember the heartbeat this pull caught up to. A newer one that arrived mid-pull is pulled next.
    private func finishPull(startedFrom baseline: TransferHeartbeat.Payload?) {
        if let latest = latestHeartbeat, let baseline, latest != baseline {
            refreshQueued = true
            return
        }
        if latestHeartbeat == nil {
            acceptNextHeartbeatAsBaseline = true
        } else {
            syncedHeartbeat = latestHeartbeat
            acceptNextHeartbeatAsBaseline = false
        }
    }
    
    // MARK: Snapshot
    
    private func pullSnapshot(from host: HostRecord) async throws {
        let (fileURL, response) = try await session.download(for: request(host: host, path: ManicTransferProtocol.Endpoint.snapshot))
        try Self.check(response)
        let snapshotURL = URL(fileURLWithPath: R.Path.Temp.appendingPathComponent("TVTransferSnapshot-\(UUID().uuidString).realm"))
        try FileManager.default.moveItem(at: fileURL, to: snapshotURL)
        defer {
            for suffix in ["", ".lock", ".note", ".management"] {
                try? FileManager.default.removeItem(atPath: snapshotURL.path + suffix)
            }
        }
        try await MainActor.run {
            // Mode switch clears the host. Do not merge into whichever Realm is open now.
            guard self.currentHost != nil else { throw SessionEnded() }
            try self.merge(snapshotURL: snapshotURL)
        }
    }
    
    /// Mirror Game / GameSaveState / GameCheat of the enabled platforms. Writes skip the write-back observers.
    private func merge(snapshotURL: URL) throws {
        let configuration = Realm.Configuration(fileURL: snapshotURL, readOnly: true, schemaVersion: Database.schemaVersion)
        let remote = try Realm(configuration: configuration)
        let local = Database.realm
        let allowedTypes = Set(System.allGameTypes)
        
        var keptGames = Set<String>()
        var keptStates = Set<String>()
        var keptCheats = Set<Int>()
        
        local.beginWrite()
        // Rows linked before the copy. `create` may replace them; cleanup runs only after the new links are bound.
        let previouslyLinked = Self.linkedCreamAssets(in: local)
        let previousFolders = Array(local.objects(Game.self).compactMap { $0.folderROM })
        let previousVita = PSVTitle.live(in: local)
        for game in remote.objects(Game.self) where allowedTypes.contains(game.gameType) {
            local.create(Game.self, value: game, update: .modified)
            keptGames.insert(game.id)
            game.gameSaveStates.forEach { keptStates.insert($0.name) }
            game.gameCheats.forEach { keptCheats.insert($0.id) }
        }
        Self.replaceAll(Settings.self, remote: remote, local: local, key: { $0.name })
        Self.replaceAll(Theme.self, remote: remote, local: local, key: { $0.name })
        Self.replaceAll(Prefference.self, remote: remote, local: local, key: { $0.name })
        Self.replaceAll(ControllerMapping.self, remote: remote, local: local, key: { $0.id })
        let staleGames = Array(local.objects(Game.self).filter { !keptGames.contains($0.id) })
        let staleStates = Array(local.objects(GameSaveState.self).filter { !keptStates.contains($0.name) })
        let staleCheats = Array(local.objects(GameCheat.self).filter { !keptCheats.contains($0.id) })
        local.delete(staleStates)
        local.delete(staleCheats)
        local.delete(staleGames)
        // The copy can drop a CreamAsset link or its file name. Bind from the snapshot before deleting old rows,
        // then drop only rows that nothing links anymore. `==` is pointer identity for this class.
        let copiedLinked = Self.linkedCreamAssets(in: local)
        Self.bindTransferredAssets(from: remote, to: local, allowedTypes: allowedTypes)
        let live = Self.linkedCreamAssets(in: local)
        for asset in previouslyLinked + copiedLinked where !asset.isInvalidated && !Self.isStillLinked(asset, among: live) {
            local.delete(asset)
        }
        try local.commitWrite(withoutNotifying: notificationTokens)
        if !previousVita.isEmpty {
            let current = PSVTitle.live(in: local)
            let retained = Set(current.flatMap { $0.roots + [$0.save] })
            let removed = Set(previousVita.flatMap { $0.roots + [$0.save] }).subtracting(retained)
            do { try PSVTitle.remove(removed) }
            catch { Log.error("TV Vita cache cleanup failed: \(error)") }
            preparedGameIds = preparedGameIds.filter { id in
                guard let game = local.object(ofType: Game.self, forPrimaryKey: id), !game.isDeleted else { return false }
                return game.gameType != .psv
            }
        }
        // The host owns ROM content. Evict only this mode's stale game or detached add-ons.
        for old in previousFolders {
            let game = local.object(ofType: Game.self, forPrimaryKey: old.id)
            let current = game?.isDeleted == false ? game?.folderROM : nil
            guard current != old else { continue }
            preparedGameIds.remove(old.id)
            let stale = current == nil ? [old.root] : old.parts.compactMap {
                current?.part($0.role) == nil ? old.directory($0.role) : nil
            }
            for url in stale {
                do {
                    try FolderROM.checkPath(url, under: URL(fileURLWithPath: R.Path.Document))
                    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                } catch {
                    Log.error("TV folder cache cleanup failed: \(error)")
                }
            }
        }
        NotificationCenter.default.post(name: ManicTransferProtocol.libraryDidMerge, object: nil)
    }
    
    /// CreamAsset rows linked from the types this transfer copies.
    private static func linkedCreamAssets(in realm: Realm) -> [CreamAsset] {
        var assets: [CreamAsset] = []
        func collect<T: Object>(_ type: T.Type) {
            for object in realm.objects(type) {
                for property in object.objectSchema.properties where CreamAssetLinks.isAsset(property) {
                    if let asset = object[property.name] as? CreamAsset, !asset.isInvalidated {
                        assets.append(asset)
                    }
                }
            }
        }
        collect(Game.self)
        collect(GameSaveState.self)
        collect(Settings.self)
        collect(Theme.self)
        collect(Prefference.self)
        collect(ControllerMapping.self)
        return assets
    }
    
    /// Same Realm row. CreamAsset has no primary key, so `==` compares the Swift wrapper instead.
    private static func isStillLinked(_ asset: CreamAsset, among live: [CreamAsset]) -> Bool {
        live.contains { !$0.isInvalidated && asset.isSameObject(as: $0) }
    }
    
    /// Point every synced CreamAsset at the snapshot's file. Save states are resolved through the game list
    /// because a nested insert can leave the child out of that list.
    private static func bindTransferredAssets(from remote: Realm, to local: Realm, allowedTypes: Set<GameType>) {
        for remoteGame in remote.objects(Game.self) where allowedTypes.contains(remoteGame.gameType) {
            guard let localGame = local.object(ofType: Game.self, forPrimaryKey: remoteGame.id) else { continue }
            CreamAssetLinks.bind(from: remoteGame, to: localGame)
            for remoteState in remoteGame.gameSaveStates {
                let localState = resolveState(remoteState, game: localGame, local: local)
                CreamAssetLinks.bind(from: remoteState, to: localState)
            }
        }
        bindCopied(Settings.self, from: remote, to: local)
        bindCopied(Theme.self, from: remote, to: local)
        bindCopied(Prefference.self, from: remote, to: local)
        bindCopied(ControllerMapping.self, from: remote, to: local)
    }
    
    private static func bindCopied<T: Object>(_ type: T.Type, from remote: Realm, to local: Realm) {
        guard let primary = T().objectSchema.primaryKeyProperty?.name else { return }
        for source in remote.objects(type) {
            guard let destination = local.object(ofType: type, forPrimaryKey: source[primary]) else { continue }
            CreamAssetLinks.bind(from: source, to: destination)
        }
    }
    
    private static func resolveState(_ remoteState: GameSaveState, game: Game, local: Realm) -> GameSaveState {
        if let existing = game.gameSaveStates.first(where: { $0.name == remoteState.name }) {
            return existing
        }
        if let existing = local.object(ofType: GameSaveState.self, forPrimaryKey: remoteState.name) {
            game.gameSaveStates.append(existing)
            return existing
        }
        let created = local.create(GameSaveState.self, value: remoteState, update: .modified)
        game.gameSaveStates.append(created)
        return created
    }
    
    /// iOS names save-state bytes `{name}_stateData`. Use that when the row's link is missing but the file is already here.
    private func repairSaveStateLinks(gameId: String? = nil) {
        let realm = Database.realm
        let games: [Game]
        if let gameId {
            guard let game = realm.object(ofType: Game.self, forPrimaryKey: gameId) else { return }
            games = [game]
        } else {
            games = Array(realm.objects(Game.self))
        }
        let root = CreamAsset.creamAssetDefaultURL()
        var fixes: [(GameSaveState, String)] = []
        for game in games {
            for state in game.gameSaveStates {
                let dataName = "\(state.name)_stateData"
                guard CreamAssetLinks.fileName(state.stateData) != dataName,
                      FileManager.default.fileExists(atPath: root.appendingPathComponent(dataName).path) else { continue }
                fixes.append((state, dataName))
            }
        }
        guard !fixes.isEmpty else { return }
        do {
            realm.beginWrite()
            for (state, name) in fixes where !state.isInvalidated {
                state.stateData = CreamAsset.reference(fileName: name)
            }
            try realm.commitWrite(withoutNotifying: notificationTokens)
        } catch {
            if realm.isInWriteTransaction { realm.cancelWrite() }
            Log.error("TV transfer save-state link repair failed: \(error)")
        }
    }
    
    /// Copy one synced type from the snapshot. An empty remote set leaves the local rows alone so a singleton cannot disappear.
    /// `.all` overwrites every persisted field, including `extras` Data, on a row that already exists.
    /// Do not gate this on `T.primaryKey()`. `@Persisted(primaryKey:)` never overrides that method, so it stays nil and the copy would be skipped.
    private static func replaceAll<T: Object, Key: Hashable>(_ type: T.Type, remote: Realm, local: Realm, key: (T) -> Key) {
        let remoteObjects = Array(remote.objects(T.self))
        guard !remoteObjects.isEmpty else { return }
        var kept = Set<Key>()
        for object in remoteObjects {
            local.create(T.self, value: object, update: .all)
            kept.insert(key(object))
        }
        var stale: [T] = []
        for object in local.objects(T.self) where !kept.contains(key(object)) {
            stale.append(object)
        }
        local.delete(stale)
    }
    
    /// Covers and save-state files are fetched after the library appears.
    /// The snapshot only carries CreamAsset file names, so the grid has already drawn placeholders.
    private func prefetchMissingAssets(from host: HostRecord) async {
        let missing = await MainActor.run { Self.missingCreamAssetNames() }
        // Library artwork first. Save-state blobs are larger and the grid does not show them.
        // File-backed assets first, including save-state blobs. Online covers are only a fallback.
        let savedFiles = await downloadAssets(host: host, names: missing.covers + missing.others)
        let savedDisplayed = await fetchDisplayedCovers(from: host)
        await MainActor.run {
            // Download uses the file name. Load uses stateData, which the first insert may have left nil.
            self.repairSaveStateLinks()
            if savedFiles > 0 || savedDisplayed > 0 {
                NotificationCenter.default.post(name: R.NotificationName.GameCoverChange, object: nil)
            }
        }
    }
    
    /// Games whose local cover bytes are not an image. The host returns the picture it displays.
    private static func gameIdsMissingDisplayedCover() -> [String] {
        Database.realm.objects(Game.self).compactMap { game in
            if let data = game.gameCover?.storedData(), UIImage(data: data) != nil { return nil }
            let hasURL = !(game.onlineCoverUrl ?? "").isEmpty
            if !hasURL && game.gameCover == nil { return nil }
            return game.id
        }
    }
    
    /// Ask the host for each missing cover and store it locally. The write skips the upload observer.
    private func fetchDisplayedCovers(from host: HostRecord) async -> Int {
        let ids = await MainActor.run { Self.gameIdsMissingDisplayedCover() }
        var saved = 0
        for id in ids {
            guard let data = try? await downloadCover(host: host, gameId: id),
                  UIImage(data: data) != nil else { continue }
            let wrote = await MainActor.run { self.storeDisplayedCover(gameId: id, data: data) }
            if wrote { saved += 1 }
        }
        return saved
    }
    
    private func downloadCover(host: HostRecord, gameId: String) async throws -> Data {
        var request = request(host: host, path: ManicTransferProtocol.Endpoint.cover,
                              query: [URLQueryItem(name: ManicTransferProtocol.coverGameIdQueryKey, value: gameId)])
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        try Self.check(response)
        return data
    }
    
    private func storeDisplayedCover(gameId: String, data: Data) -> Bool {
        let realm = Database.realm
        guard let game = realm.object(ofType: Game.self, forPrimaryKey: gameId), !game.isDeleted,
              let asset = CreamAsset.create(objectID: gameId, propName: "gameCover", data: data) else { return false }
        do {
            realm.beginWrite()
            game.gameCover = asset
            try realm.commitWrite(withoutNotifying: notificationTokens)
            return true
        } catch {
            if realm.isInWriteTransaction { realm.cancelWrite() }
            Log.error("TV transfer cover save failed \(gameId): \(error)")
            return false
        }
    }
    
    /// File names under `CreamAsset/` that the snapshot referenced but this device does not have yet.
    private static func missingCreamAssetNames() -> (covers: [String], others: [String]) {
        let local = Database.realm
        let root = CreamAsset.creamAssetDefaultURL()
        let coverProperties: Set<String> = ["gameCover", "icon", "banner"]
        var seen = Set<String>()
        var covers: [String] = []
        var others: [String] = []
        
        func collect(from object: Object) {
            for property in object.objectSchema.properties where CreamAssetLinks.isAsset(property) {
                guard let asset = object[property.name] as? CreamAsset else { continue }
                let name = asset.filePath.lastPathComponent
                // An empty uniqueFileName resolves to the directory itself.
                guard !name.isEmpty, name != root.lastPathComponent, seen.insert(name).inserted,
                      !FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) else { continue }
                if coverProperties.contains(property.name) {
                    covers.append(name)
                } else {
                    others.append(name)
                }
            }
        }
        
        for game in local.objects(Game.self) {
            collect(from: game)
            for state in game.gameSaveStates {
                collect(from: state)
                // First insert can leave stateData nil while the host file is still `{name}_stateData`.
                let dataName = "\(state.name)_stateData"
                guard CreamAssetLinks.fileName(state.stateData) == nil,
                      !dataName.contains("/"),
                      seen.insert(dataName).inserted,
                      !FileManager.default.fileExists(atPath: root.appendingPathComponent(dataName).path) else { continue }
                others.append(dataName)
            }
        }
        for settings in local.objects(Settings.self) { collect(from: settings) }
        for theme in local.objects(Theme.self) { collect(from: theme) }
        for preference in local.objects(Prefference.self) { collect(from: preference) }
        for mapping in local.objects(ControllerMapping.self) { collect(from: mapping) }
        return (covers, others)
    }
    
    /// Returns how many files were written. A missing file on the host is logged and skipped.
    private func downloadAssets(host: HostRecord, names: [String]) async -> Int {
        var saved = 0
        for name in names {
            do {
                if try await download(host: host, wirePath: ManicTransferProtocol.StorageRoot.creamAsset.rawValue + "/" + name) != nil {
                    saved += 1
                }
            } catch {
                Log.error("TV transfer asset failed \(name): \(error)")
            }
        }
        return saved
    }
    
    // MARK: Game launch
    
    /// Transfer mode refreshes the ROM and saves before every launch.
    func needsPreparation(for game: Game) -> Bool {
        TVStorage.shared.currentMode?.isTransfer == true && !preparedGameIds.contains(game.id)
    }
    
    func prepare(game: Game, completion: @escaping (Bool) -> Void) {
        guard currentHost != nil else {
            finishOfflinePrepare(gameId: game.id, completion: completion)
            return
        }
        let gameId = game.id
        let folder = game.folderROM
        let vita = PSVTitle(game: game)
        if game.gameType == .psv && vita == nil { completion(false); return }
        let transferSession = sessionID
        let coreName = Self.coreDirectoryName(for: game)
        // PSV and Symbian install into the core directory. romUrl is not a file that can be fetched.
        let installedInCore = Self.installsIntoCoreDirectory(game)
        let romPath = installedInCore ? nil : (game.romUrl.isFileURL ? game.romUrl.path : nil)
        let savePath = installedInCore ? nil : (game.gameSaveUrl.isFileURL ? game.gameSaveUrl.path : nil)
        let multiRoot: String? = {
            guard !installedInCore, game.isMultiFileGame, game.romUrl.isFileURL else { return nil }
            return ManicTransferProtocol.documentsRelative(forLocalPath: game.romUrl.deletingLastPathComponent().path)
        }()
        let saveWire = savePath.flatMap { ManicTransferProtocol.wirePath(forLocalPath: $0) }
        // List.flatMap stays lazy. The Task below runs off this Realm's thread, so copy the names out now.
        var stateAssetNames: [String] = []
        for state in game.gameSaveStates {
            var names: [String] = []
            if let linked = CreamAssetLinks.fileName(state.stateData) {
                names.append(linked)
            }
            let fallback = "\(state.name)_stateData"
            if !fallback.contains("/") {
                names.append(fallback)
            }
            if let cover = CreamAssetLinks.fileName(state.stateCover) {
                names.append(cover)
            }
            for name in names where !stateAssetNames.contains(name) {
                stateAssetNames.append(name)
            }
        }
        let pendingFiles = Set(pending.files)
        let assetRoot = CreamAsset.creamAssetDefaultURL()
        UIView.makeLoading()
        Task {
            // Offline use stays offline until the next pull or write-back. Try the host once here.
            guard let host = await self.reconnectForInteraction() else {
                await MainActor.run {
                    UIView.hideLoading()
                    guard transferSession == self.sessionID else { completion(false); return }
                    self.finishOfflinePrepare(gameId: gameId, completion: completion)
                }
                return
            }
            var failed = false
            do {
                if let vita {
                    try await self.prepareVita(vita, host: host, session: transferSession, pending: pendingFiles)
                }
                if let coreName {
                    try await self.pullDocumentsTree(host: host, root: coreName)
                }
                if let multiRoot {
                    try await self.pullDocumentsTree(host: host, root: multiRoot)
                }
                if let folder {
                    try await folder.prepare { url, hash in
                        guard await self.isSession(transferSession),
                              let wire = ManicTransferProtocol.wirePath(forLocalPath: url.path) else { throw SessionEnded() }
                        _ = try await self.download(host: host, wirePath: wire, expectedHash: hash, transferSession: transferSession)
                    }
                    guard await self.isSession(transferSession) else { throw SessionEnded() }
                    try folder.pruneTransferCache()
                } else if let romPath {
                    try await self.pullFile(host: host, localPath: romPath, required: true)
                }
                // A save not yet written back is newer than the host copy.
                if let savePath, saveWire.map({ pendingFiles.contains($0) }) != true {
                    try await self.pullFile(host: host, localPath: savePath, required: false)
                }
                for name in stateAssetNames where !FileManager.default.fileExists(atPath: assetRoot.appendingPathComponent(name).path) {
                    // A save state the host does not have must not block launching the game.
                    _ = try await self.download(host: host, wirePath: ManicTransferProtocol.StorageRoot.creamAsset.rawValue + "/" + name, allowMissing: true)
                }
            } catch TransferError.pairingExpired {
                await MainActor.run { self.notePairingExpired() }
                failed = true
            } catch {
                Log.error("TV transfer prepare failed: \(error)")
                failed = true
            }
            await MainActor.run {
                UIView.hideLoading()
                let current = Database.realm.object(ofType: Game.self, forPrimaryKey: gameId)
                guard transferSession == self.sessionID, let current, !current.isDeleted, current.folderROM == folder,
                      vita?.matches(current) ?? (current.gameType != .psv) else {
                    completion(false)
                    return
                }
                let romExists = folder != nil || vita != nil || current.isRomExtsts
                let romOptional = romPath == nil && vita == nil
                if !failed && (romOptional || romExists) {
                    // Bytes may already be in CreamAsset while stateData is still nil from the first insert.
                    self.repairSaveStateLinks(gameId: gameId)
                    self.preparedGameIds.insert(gameId)
                    completion(true)
                } else {
                    UIView.makeToast(message: R.string.localizable.tvTransferErrorUnreachable())
                    completion(false)
                }
            }
        }
    }
    
    /// The host did not answer. Play a ROM that is already on disk, otherwise tell the user.
    private func verifyOfflineVita(_ title: PSVTitle, gameID: String, completion: @escaping (Bool) -> Void) {
        let session = sessionID
        Task {
            let verified = (try? await title.prepare { _, _ in throw TransferError.unreachable }) != nil
            await MainActor.run {
                let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameID)
                let ready = session == self.sessionID && verified && game?.isDeleted == false
                    && game.map({ title.matches($0) }) == true
                if ready { self.preparedGameIds.insert(gameID) }
                else { UIView.makeToast(message: R.string.localizable.tvTransferErrorUnreachable()) }
                completion(ready)
            }
        }
    }

    private func finishOfflinePrepare(gameId: String, completion: @escaping (Bool) -> Void) {
        repairSaveStateLinks(gameId: gameId)
        let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameId)
        if let game, !game.isDeleted, let title = PSVTitle(game: game) {
            verifyOfflineVita(title, gameID: gameId, completion: completion)
            return
        }
        let ready = game?.isDeleted == false && game?.isRomExtsts == true
        if ready {
            preparedGameIds.insert(gameId)
        } else {
            UIView.makeToast(message: R.string.localizable.tvTransferErrorUnreachable())
        }
        completion(ready)
    }
    
    // MARK: Write-back
    
    private func observeLocalChanges() {
        let realm = Database.realm
        notificationTokens = [
            observe(realm.objects(Game.self)) { "\(Game.className())|\($0.id)" },
            observe(realm.objects(GameSaveState.self)) { "\(GameSaveState.className())|\($0.name)" },
            observe(realm.objects(GameCheat.self)) { "\(GameCheat.className())|\($0.id)" },
            observe(realm.objects(Settings.self)) { "\(Settings.className())|\($0.name)" },
            observe(realm.objects(Theme.self)) { "\(Theme.className())|\($0.name)" },
            observe(realm.objects(Prefference.self)) { "\(Prefference.className())|\($0.name)" },
            observe(realm.objects(ControllerMapping.self)) { "\(ControllerMapping.className())|\($0.id)" }
        ]
    }
    
    private func observe<T: Object>(_ results: Results<T>, key: @escaping (T) -> String) -> NotificationToken {
        results.observe { [weak self] change in
            guard let self, case .update(let objects, _, let insertions, let modifications) = change else { return }
            let keys = (insertions + modifications).compactMap { $0 < objects.count ? key(objects[$0]) : nil }
            guard !keys.isEmpty else { return }
            for key in keys where !self.pending.records.contains(key) {
                self.pending.records.append(key)
            }
            self.savePending()
            self.scheduleFlush(after: 2)
        }
    }
    
    /// Keep native folder saves pending too, so reconnecting cannot replace offline progress.
    private func enqueueSaveFile(gameId: String) {
        var isDirectory: ObjCBool = false
        guard let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameId),
              !game.isDeleted, game.gameType != .symbian,
              FileManager.default.fileExists(atPath: game.gameSaveUrl.path, isDirectory: &isDirectory),
              !isDirectory.boolValue || game.isFolderROM || game.gameType == .psv,
              let wirePath = ManicTransferProtocol.wirePath(forLocalPath: game.gameSaveUrl.path),
              !pending.files.contains(wirePath) else { return }
        pending.files.append(wirePath)
        savePending()
    }
    
    private func scheduleFlush(after delay: TimeInterval) {
        flushWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { _ = await self?.flushNow() }
        }
        flushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
    
    /// Send queued records (with new save-state assets) and save files. Returns false if anything is left.
    @discardableResult
    private func flushNow() async -> Bool {
        let needsLink = await MainActor.run { !self.pending.isEmpty && self.currentHost != nil && !self.isFlushing }
        if needsLink {
            // A write-back is an interaction: try the host again, and stay offline if it is still gone.
            guard await self.reconnectForInteraction() != nil else {
                return await MainActor.run { self.pending.isEmpty }
            }
        }
        let snapshot: (host: HostRecord, queue: PendingQueue, package: TransferRecordCodec.Package?)? = await MainActor.run {
            guard let host = self.currentHost, !self.isFlushing, !self.pending.isEmpty else { return nil }
            self.isFlushing = true
            let objects = self.pending.records.compactMap { Self.object(forKey: $0) }
            // Save states, covers, and other CreamAssets changed on the TV go with the record.
            let package = try? TransferRecordCodec.encode(objects) { _, _ in true }
            return (host, self.pending, package)
        }
        guard let snapshot else {
            return await MainActor.run { self.pending.isEmpty }
        }
        var sentRecords = false
        var sentFiles: [String] = []
        do {
            if snapshot.queue.records.isEmpty {
                sentRecords = true
            } else if let package = snapshot.package {
                for asset in package.assetFiles {
                    try await upload(host: snapshot.host, fileURL: asset, wirePath: ManicTransferProtocol.StorageRoot.inbox.rawValue + "/" + asset.lastPathComponent)
                }
                var request = request(host: snapshot.host, path: ManicTransferProtocol.Endpoint.records)
                request.httpMethod = "POST"
                request.httpBody = package.data
                request.setValue("application/x-plist", forHTTPHeaderField: "Content-Type")
                let (_, response) = try await session.data(for: request)
                try Self.check(response)
                sentRecords = true
            }
            for wirePath in snapshot.queue.files {
                guard let localPath = ManicTransferProtocol.localPath(for: wirePath) else {
                    sentFiles.append(wirePath)
                    continue
                }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDirectory) else {
                    sentFiles.append(wirePath)
                    continue
                }
                if isDirectory.boolValue {
                    if let path = ManicTransferProtocol.documentsRelative(forLocalPath: localPath),
                       path.hasPrefix(PSVTitle.saves + "/") {
                        try await pushDocumentsTree(host: snapshot.host, root: path)
                        sentFiles.append(wirePath)
                        continue
                    }
                    for child in Self.fileWirePaths(under: localPath) {
                        guard let childPath = ManicTransferProtocol.localPath(for: child) else { continue }
                        try await upload(host: snapshot.host, fileURL: URL(fileURLWithPath: childPath), wirePath: child)
                    }
                    sentFiles.append(wirePath)
                    continue
                }
                try await upload(host: snapshot.host, fileURL: URL(fileURLWithPath: localPath), wirePath: wirePath)
                sentFiles.append(wirePath)
            }
        } catch {
            if let error = error as? TransferError, case .pairingExpired = error {
                await MainActor.run { self.notePairingExpired() }
            }
            Log.error("TV transfer write-back failed: \(error)")
        }
        return await MainActor.run {
            if sentRecords {
                self.pending.records.removeAll { snapshot.queue.records.contains($0) }
            }
            self.pending.files.removeAll { sentFiles.contains($0) }
            self.savePending()
            self.isFlushing = false
            NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
            return self.pending.isEmpty
        }
    }
    
    private static func object(forKey key: String) -> Object? {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let realm = Database.realm
        switch parts[0] {
        case Game.className(): return realm.object(ofType: Game.self, forPrimaryKey: parts[1])
        case GameSaveState.className(): return realm.object(ofType: GameSaveState.self, forPrimaryKey: parts[1])
        case GameCheat.className(): return Int(parts[1]).flatMap { realm.object(ofType: GameCheat.self, forPrimaryKey: $0) }
        case Settings.className(): return realm.object(ofType: Settings.self, forPrimaryKey: parts[1])
        case Theme.className(): return realm.object(ofType: Theme.self, forPrimaryKey: parts[1])
        case Prefference.className(): return realm.object(ofType: Prefference.self, forPrimaryKey: parts[1])
        case ControllerMapping.className(): return Int(parts[1]).flatMap { realm.object(ofType: ControllerMapping.self, forPrimaryKey: $0) }
        default: return nil
        }
    }
    
    // MARK: Persistence (per host)
    
    private static func pendingKey(_ hostId: String) -> String { "TVTransferPending-" + hostId }
    
    private var etagsURL: URL {
        URL(fileURLWithPath: R.Path.Library.appendingPathComponent("Transfer/etags.json"))
    }
    
    private func loadPersistedState() {
        guard let hostId = currentHost?.hostId else { return }
        if let data = UserDefaults.standard.data(forKey: Self.pendingKey(hostId)),
           let queue = try? JSONDecoder().decode(PendingQueue.self, from: data) {
            pending = queue
        }
        if let data = try? Data(contentsOf: etagsURL),
           let stored = try? JSONDecoder().decode([String: String].self, from: data) {
            etags = stored
        }
    }
    
    private func savePending() {
        guard let hostId = currentHost?.hostId, let data = try? JSONEncoder().encode(pending) else { return }
        UserDefaults.standard.set(data, forKey: Self.pendingKey(hostId))
    }
    
    /// Host-owned rows. A queued TV copy would be upserted onto the host before the snapshot, then pulled back.
    private static let hostConfigRecordPrefixes = [
        Settings.className() + "|",
        Theme.className() + "|",
        Prefference.className() + "|",
        ControllerMapping.className() + "|"
    ]
    
    /// Forget queued config so the next snapshot keeps the host's Settings, Theme, Prefference and mappings.
    /// Game, save and cheat records stay queued and still write back first.
    private func dropPendingHostConfig() {
        let before = pending.records.count
        pending.records.removeAll { key in
            Self.hostConfigRecordPrefixes.contains { key.hasPrefix($0) }
        }
        guard pending.records.count != before else { return }
        savePending()
        NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
    }
    
    private func saveEtags() {
        try? FileManager.default.createDirectory(at: etagsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(etags) {
            try? data.write(to: etagsURL, options: .atomic)
        }
    }
    
    // MARK: Networking
    
    private static func url(address: String, path: String, query: [URLQueryItem]? = nil) -> URL {
        var components = URLComponents(string: "http://" + address)!
        components.path = path
        components.queryItems = query
        return components.url!
    }
    
    private func request(host: HostRecord, path: String, query: [URLQueryItem]? = nil) -> URLRequest {
        var request = URLRequest(url: Self.url(address: host.address, path: path, query: query))
        request.setValue(host.token, forHTTPHeaderField: ManicTransferProtocol.tokenHeader)
        return request
    }
    
    private func send(host: HostRecord, method: String, path: String) async throws -> Data {
        var request = request(host: host, path: path)
        request.httpMethod = method
        let (data, response) = try await session.data(for: request)
        try Self.check(response)
        return data
    }
    
    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw TransferError.invalidResponse }
        switch http.statusCode {
        case 200..<300, 304: return
        case ManicTransferProtocol.ErrorCode.pairingExpired.rawValue: throw TransferError.pairingExpired
        case 401: throw TransferError.unauthorized
        default: throw TransferError.server(http.statusCode)
        }
    }
    
    private func fetchInfo(address: String) async throws -> ManicTransferProtocol.HostInfo {
        var request = URLRequest(url: Self.url(address: address, path: ManicTransferProtocol.Endpoint.info))
        request.timeoutInterval = 5
        let (data, response) = try await session.data(for: request)
        try Self.check(response)
        return try JSONDecoder().decode(ManicTransferProtocol.HostInfo.self, from: data)
    }
    
    /// Fill model and version from `/v1/info` when the Bonjour TXT record did not arrive.
    func details(for discovered: DiscoveredHost) async -> DiscoveredHost {
        guard discovered.hostId.isEmpty || discovered.deviceModel.isEmpty || discovered.appVersion.isEmpty else { return discovered }
        guard let address = await Self.resolve(discovered.endpoint),
              let info = try? await fetchInfo(address: address) else { return discovered }
        return DiscoveredHost(name: discovered.name,
                              endpoint: discovered.endpoint,
                              deviceModel: info.deviceModel.isEmpty ? discovered.deviceModel : info.deviceModel,
                              appVersion: info.appVersion.isEmpty ? discovered.appVersion : info.appVersion,
                              hostId: info.hostId)
    }
    
    /// GET with `If-None-Match`; replaces the local file atomically. Returns the local path.
    @discardableResult
    private func download(host: HostRecord, wirePath: String, allowMissing: Bool = false,
                          expectedHash: String? = nil, transferSession: Int? = nil) async throws -> String? {
        guard let localPath = ManicTransferProtocol.localPath(for: wirePath) else { return nil }
        let exists = FileManager.default.fileExists(atPath: localPath)
        var request = request(host: host, path: ManicTransferProtocol.Endpoint.file,
                              query: [URLQueryItem(name: ManicTransferProtocol.pathQueryKey, value: wirePath)])
        if expectedHash == nil, exists, let etag = await MainActor.run(body: { self.etags[wirePath] }) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (tempURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 304 { return localPath }
        if status == 404, allowMissing { return nil }
        try Self.check(response)
        if let expectedHash {
            guard TransferHashCache.sha256(ofFileAt: tempURL.path) == expectedHash else { throw TransferError.invalidResponse }
        }
        if let transferSession, !(await isSession(transferSession)) { throw SessionEnded() }
        try FileManager.default.createDirectory(atPath: localPath.deletingLastPathComponent, withIntermediateDirectories: true)
        let stagingPath = localPath.deletingLastPathComponent.appendingPathComponent(".\(UUID().uuidString).download")
        try FileManager.default.moveItem(atPath: tempURL.path, toPath: stagingPath)
        guard rename(stagingPath, localPath) == 0 else {
            try? FileManager.default.removeItem(atPath: stagingPath)
            throw TransferError.invalidResponse
        }
        if expectedHash == nil, let etag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag") {
            await MainActor.run {
                self.etags[wirePath] = etag
                self.saveEtags()
            }
        }
        return localPath
    }
    
    /// Regular files under a Documents directory, as wire paths. Skips the directory itself.
    private static func fileWirePaths(under localPath: String) -> [String] {
        guard let relative = ManicTransferProtocol.documentsRelative(forLocalPath: localPath) else { return [] }
        return TransferHashCache.shared.entries(inDirectory: localPath).compactMap { entry in
            ManicTransferProtocol.documentsWirePath(root: relative, relative: entry.path)
        }
    }
    
    private func upload(host: HostRecord, fileURL: URL, wirePath: String) async throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw TransferError.invalidResponse
        }
        var request = request(host: host, path: ManicTransferProtocol.Endpoint.file,
                              query: [URLQueryItem(name: ManicTransferProtocol.pathQueryKey, value: wirePath)])
        request.httpMethod = "PUT"
        let (_, response) = try await session.upload(for: request, fromFile: fileURL)
        try Self.check(response)
        // The host's new ETag means the next GET of this file is a cheap 304.
        if let etag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag") {
            await MainActor.run {
                self.etags[wirePath] = etag
                self.saveEtags()
            }
        }
    }
    
    // MARK: Discovery
    
    private enum Reachability {
        case host(HostRecord)
        case incompatible(String)
        case down
    }
    
    /// Before a pull or write-back while the link is down, try the host once.
    /// Success restores the connected state. Failure leaves offline mode as it is.
    private func reconnectForInteraction() async -> HostRecord? {
        let snapshot: (host: HostRecord, needsProbe: Bool)? = await MainActor.run {
            guard let host = self.currentHost else { return nil }
            return (host, !self.linkUp || self.state == .offline)
        }
        guard let snapshot else { return nil }
        guard snapshot.needsProbe else { return snapshot.host }
        switch await ensureReachable(snapshot.host) {
        case .host(let reachable):
            await MainActor.run {
                self.currentHost = reachable
                self.connectHeartbeat(to: reachable)
                self.linkUp = true
                self.lastPing = Date()
                self.suppressLinkLoss = false
                self.offlineAlertSuppressed = false
                // A refresh already on the way owns `.connecting` / `.syncing` and the loading cover.
                if !self.isRefreshing && (self.state == .offline || self.state == .idle) {
                    self.state = .ready
                }
            }
            return reachable
        case .down, .incompatible:
            return nil
        }
    }
    
    /// Try the last address; if it no longer answers as this host, look it up again through Bonjour.
    private func ensureReachable(_ host: HostRecord) async -> Reachability {
        if let info = try? await fetchInfo(address: host.address), info.hostId == host.hostId {
            guard ManicTransferProtocol.isCompatible(info) else { return .incompatible(info.appVersion) }
            return .host(refreshed(host, info: info, address: host.address))
        }
        let found = await TVTransferBrowser.discover(timeout: 5)
        for candidate in found {
            guard let address = await Self.resolve(candidate.endpoint),
                  let info = try? await fetchInfo(address: address),
                  info.hostId == host.hostId else { continue }
            guard ManicTransferProtocol.isCompatible(info) else { return .incompatible(info.appVersion) }
            return .host(refreshed(host, info: info, address: address))
        }
        return .down
    }
    
    /// Keep the saved name, version and model in step with the host that is actually answering.
    private func refreshed(_ host: HostRecord, info: ManicTransferProtocol.HostInfo, address: String) -> HostRecord {
        var updated = host
        updated.address = address
        updated.hostName = info.hostName
        updated.appVersion = info.appVersion
        if !info.deviceModel.isEmpty {
            updated.deviceModel = info.deviceModel
        }
        updated.tcpPort = info.tcpPort
        if updated != host {
            saveHost(updated)
        }
        return updated
    }
    
    /// Resolve a Bonjour endpoint to `ipv4:port` with a short-lived connection.
    static func resolve(_ endpoint: NWEndpoint) async -> String? {
        await withCheckedContinuation { continuation in
            let parameters = NWParameters.tcp
            if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ip.version = .v4
            }
            let connection = NWConnection(to: endpoint, using: parameters)
            var finished = false
            let finish: (String?) -> Void = { address in
                guard !finished else { return }
                finished = true
                connection.cancel()
                continuation.resume(returning: address)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint,
                       case .ipv4(let address) = host {
                        let ip = address.rawValue.map(String.init).joined(separator: ".")
                        finish("\(ip):\(port.rawValue)")
                    } else {
                        finish(nil)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(nil) }
        }
    }
}

extension TVTransferClient {
    fileprivate func connectHeartbeat(to host: HostRecord) {
        #if canImport(CocoaAsyncSocket)
        guard host.tcpPort > 0 else { return }
        heartbeatClient.connect(host: host)
        #endif
    }
    
    fileprivate func startPingWatch() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self, self.linkUp,
                  Date().timeIntervalSince(self.lastPing) > ManicTransferProtocol.heartbeatTimeout else { return }
            self.markLinkDown()
        }
        timer.resume()
        pingTimer = timer
    }
    
    fileprivate func markLinkUp() {
        let wasDown = !linkUp
        linkUp = true
        lastPing = Date()
        suppressLinkLoss = false
        if wasDown {
            offlineAlertSuppressed = false
        }
        if wasDown, state == .offline, !isRefreshing {
            refresh(preferHostLibrary: true)
        }
    }
    
    fileprivate func markLinkDown() {
        if suppressLinkLoss { return }
        let wasUp = linkUp
        linkUp = false
        state = .offline
        guard wasUp else { return }
        let model = offlineDeviceName()
        if PlayViewController.isGaming {
            UIView.makeToast(message: R.string.localizable.tvTransferOfflineToast(model))
            return
        }
        guard !offlineAlertSuppressed else { return }
        presentOfflineAlert()
    }
    
    /// Shown when the host drops outside a game, and again when a game ends while the host is still gone.
    fileprivate func presentOfflineAlert() {
        let model = offlineDeviceName()
        UIView.makeAlert(identifier: "TVTransferOffline",
                         title: R.string.localizable.tvTransferOfflineAlertTitle(model),
                         detail: R.string.localizable.tvTransferOfflineAlertDetail(),
                         cancelTitle: R.string.localizable.tvTransferOfflineUse(),
                         confirmTitle: R.string.localizable.tvTransferSwitchLibrary(),
                         cancelAction: { [weak self] in
            self?.offlineAlertSuppressed = true
        }, confirmAction: {
            TVSceneDelegate.leaveTransferAfterOfflineChoice()
        })
    }
    
    func acceptsControllerProof(_ proof: [UInt8], for message: Data) -> Bool {
        guard linkUp, let token = currentHost?.token, !token.isEmpty else { return false }
        let key = SymmetricKey(data: Data(token.utf8))
        return HMAC<SHA256>.isValidAuthenticationCode(Data(proof.prefix(32)), authenticating: message, using: key)
    }

    func announceControllerPort() {
        #if canImport(CocoaAsyncSocket)
        guard linkUp, let token = currentHost?.token, !token.isEmpty,
              let challenge = latestHeartbeat?.controllerChallenge,
              latestHeartbeat?.tokenStamp == ManicTransferProtocol.tokenStamp(token) else { return }
        let reply = TransferHeartbeat.controllerReply(port: TVControllerServer.shared.port, challenge: challenge, token: token)
        heartbeatClient.sendControllerReply(reply)
        #endif
    }

    fileprivate func receiveHeartbeat(_ payload: TransferHeartbeat.Payload) {
        latestHeartbeat = payload
        lastPing = Date()
        if !linkUp {
            markLinkUp()
        }
        guard let token = currentHost?.token else { return }
        if !token.isEmpty, payload.tokenStamp != ManicTransferProtocol.tokenStamp(token) {
            notePairingExpired()
            return
        }
        announceControllerPort()
        if acceptNextHeartbeatAsBaseline {
            acceptNextHeartbeatAsBaseline = false
            syncedHeartbeat = payload
            return
        }
        let revisionChanged = syncedHeartbeat.map {
            $0.realmRevision != payload.realmRevision || $0.biosStamp != payload.biosStamp || $0.shadersStamp != payload.shadersStamp
        } ?? true
        guard revisionChanged else { return }
        scheduleRequiredPull()
    }
    
    /// Pull only the library, BIOS, or Shaders whose heartbeat stamp changed.
    fileprivate func scheduleRequiredPull() {
        guard linkUp, !isRefreshing, pending.isEmpty, !PlayViewController.isGaming, !repairPending,
              let host = currentHost else { return }
        let latest = latestHeartbeat
        let synced = syncedHeartbeat
        let pullRealm = synced.map { latest?.realmRevision != $0.realmRevision } ?? true
        let pullBIOS = synced.map { latest?.biosStamp != $0.biosStamp } ?? true
        let pullShaders = synced.map { latest?.shadersStamp != $0.shadersStamp } ?? true
        guard pullRealm || pullBIOS || pullShaders else { return }
        let session = self.sessionID
        isRefreshing = true
        state = .syncing
        Task {
            defer { self.releaseRefresh(session: session) }
            do {
                guard await self.isSession(session) else { return }
                if pullRealm { try await self.pullSnapshot(from: host) }
                guard await self.isSession(session) else { return }
                if pullBIOS { try await self.pullDocumentsTree(host: host, root: "BIOS") }
                if pullShaders { try await self.pullDocumentsTree(host: host, root: "Shaders") }
                await MainActor.run {
                    guard session == self.sessionID else { return }
                    self.finishPull(startedFrom: latest)
                    if !self.refreshQueued, self.state != .offline { self.state = .ready }
                }
                guard await self.isSession(session) else { return }
                if pullRealm { await self.prefetchMissingAssets(from: host) }
            } catch is SessionEnded {
                return
            } catch TransferError.pairingExpired {
                guard await self.isSession(session) else { return }
                await MainActor.run { self.notePairingExpired() }
            } catch {
                Log.error("TV transfer update failed: \(error)")
                await MainActor.run {
                    guard session == self.sessionID else { return }
                    if self.linkUp { self.state = .ready }
                }
            }
        }
    }
    
    fileprivate func notePairingExpired() {
        guard !repairPending else { return }
        repairPending = true
        if blockLibraryUntilReady {
            blockLibraryUntilReady = false
            UIView.hideLoading()
        }
        if var host = currentHost {
            host.token = ""
            saveHost(host)
            currentHost = host
        }
        if PlayViewController.isGaming {
            UIView.makeToast(message: R.string.localizable.tvTransferPairingExpired())
        } else {
            TVTransferRepairPrompt.show()
        }
    }
    
    /// Called after the code page stores a new token for the current host.
    func didRepair() {
        repairPending = false
        refresh(preferHostLibrary: true)
    }
    
    /// The code page was closed without a new token. The next heartbeat asks again.
    func didDismissRepair() {
        repairPending = false
    }
    
    func repair(code: String, completion: @escaping (Result<HostRecord, TransferError>) -> Void) {
        guard let host = currentHost, !host.address.isEmpty else {
            completion(.failure(.unreachable))
            return
        }
        Task {
            let result: Result<HostRecord, TransferError>
            do {
                let body = ManicTransferProtocol.PairRequest(code: code, deviceId: Self.deviceId, deviceName: UIDevice.current.name)
                var request = URLRequest(url: Self.url(address: host.address, path: ManicTransferProtocol.Endpoint.pair))
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == ManicTransferProtocol.ErrorCode.forbidden.rawValue { throw TransferError.wrongCode }
                guard status == 200 else { throw TransferError.server(status) }
                let pairResponse = try JSONDecoder().decode(ManicTransferProtocol.PairResponse.self, from: data)
                var updated = host
                updated.token = pairResponse.token
                updated.hostName = pairResponse.host.hostName
                updated.appVersion = pairResponse.host.appVersion
                updated.tcpPort = pairResponse.host.tcpPort
                if !pairResponse.host.deviceModel.isEmpty {
                    updated.deviceModel = pairResponse.host.deviceModel
                }
                result = .success(updated)
                await MainActor.run {
                    self.saveHost(updated)
                    self.currentHost = updated
                    self.repairPending = false
                }
            } catch let error as TransferError {
                result = .failure(error)
            } catch {
                result = .failure(.unreachable)
            }
            await MainActor.run { completion(result) }
        }
    }
    
    fileprivate func handleSavesFlushed(gameId: String, didExit: Bool) {
        enqueueSaveFile(gameId: gameId)
        if didExit {
            preparedGameIds.remove(gameId)
            UIView.makeToast(message: R.string.localizable.tvTransferWritingBack())
        }
        Task {
            // One probe covers both the queued records and the game files from this exit.
            let connected = await self.reconnectForInteraction() != nil
            if connected {
                _ = await self.flushNow()
            }
            let pushed: Bool
            if connected, let host = await MainActor.run(body: { self.linkUp ? self.currentHost : nil }) {
                pushed = await self.pushGameFiles(host: host, gameId: gameId)
            } else {
                pushed = false
            }
            await MainActor.run {
                if pushed, self.linkUp, self.pending.isEmpty, !self.repairPending {
                    self.refresh(ignoreGaming: true)
                }
                guard didExit else { return }
                if self.repairPending {
                    TVTransferRepairPrompt.show()
                } else if !self.linkUp {
                    self.presentOfflineAlert()
                }
            }
        }
    }
    
    private func prepareVita(_ title: PSVTitle, host: HostRecord, session: Int, pending: Set<String>) async throws {
        let documents = URL(fileURLWithPath: R.Path.Document)
        for root in PSVTitle.firmware {
            _ = try await pullVitaTree(host: host, root: root, session: session)
        }
        var keep = Set<String>()
        if title.hash != nil {
            try await title.prepare { url, hash in
                guard let wire = ManicTransferProtocol.wirePath(forLocalPath: url.path),
                      await self.isSession(session) else { throw SessionEnded() }
                _ = try await self.download(host: host, wirePath: wire, expectedHash: hash, transferSession: session)
            }
            keep = Set(try title.inventory().map(\.path))
        } else {
            // Older installations have no manifest. Resolve shared IDs from the host's SFO first.
            let app = try await pullVitaTree(host: host, root: title.app, session: session)
            guard title.hasBase, let installed = PSVTitle(id: title.id) else { throw FolderROM.Failure.missingBase }
            guard app?.contains(title.app + "/eboot.bin") != false else { throw FolderROM.Failure.missingBase }
            keep.formUnion(app ?? [])
            for root in installed.content.dropFirst() {
                if let paths = try await pullVitaTree(host: host, root: root, session: session) {
                    keep.formUnion(paths)
                }
            }
        }
        guard await isSession(session) else { throw SessionEnded() }
        let installed = title.hash == nil ? (PSVTitle(id: title.id) ?? title) : title
        let shared = try await MainActor.run { () throws -> Set<String> in
            let live = PSVTitle.live(in: Database.realm)
            guard session == self.sessionID, live.contains(installed) else { throw SessionEnded() }
            return Set(live.filter { $0.id != installed.id }.flatMap(\.roots))
        }
        // Only host-owned ROM files are pruned. Saves and shared DLC are never swept.
        if keep.contains(installed.app + "/eboot.bin") {
            for root in installed.content where !shared.contains(root) {
                let directory = PSVTitle.directory(root)
                try FolderROM.checkPath(directory, under: documents)
                guard FileManager.default.fileExists(atPath: directory.path) else { continue }
                var local = [String: URL]()
                try FolderROMImporter.collectFiles(directory, prefix: root, files: &local)
                for (path, url) in local where !keep.contains(path) {
                    guard await isSession(session) else { throw SessionEnded() }
                    try FolderROM.checkPath(url, under: documents)
                    try FileManager.default.removeItem(at: url)
                    PSVTitle.pruneEmptyParents(of: url, root: root)
                }
            }
        }
        if let wire = ManicTransferProtocol.documentsWirePath(root: installed.save, relative: ""), !pending.contains(wire) {
            _ = try await pullVitaTree(host: host, root: installed.save, session: session)
        }
    }

    private func pullVitaTree(host: HostRecord, root: String, session: Int) async throws -> Set<String>? {
        guard await isSession(session) else { throw SessionEnded() }
        let directory = PSVTitle.directory(root)
        let documents = URL(fileURLWithPath: R.Path.Document)
        try FolderROM.checkPath(directory, under: documents)
        let entries = TransferHashCache.shared.entries(inDirectory: directory.path)
        let delta = try await diffResponse(host: host, root: root, intent: .pull, entries: entries)
        let hashes = Dictionary((delta.inventory ?? []).map { ($0.path, $0.sha256) }, uniquingKeysWith: { _, last in last })
        for path in delta.paths {
            guard FolderROM.safePath(path), let wire = ManicTransferProtocol.documentsWirePath(root: root, relative: path),
                  delta.inventory == nil || hashes[path] != nil else { throw TransferError.invalidResponse }
            try FolderROM.checkPath(directory.appendingPathComponent(path), under: documents)
            _ = try await download(host: host, wirePath: wire, expectedHash: hashes[path], transferSession: session)
        }
        return delta.inventory.map { Set($0.map { root + "/" + $0.path }) }
    }

    fileprivate func pullDocumentsTree(host: HostRecord, root: String) async throws {
        guard let directory = ManicTransferProtocol.documentsDirectory(relativeRoot: root) else { return }
        let entries = TransferHashCache.shared.entries(inDirectory: directory)
        let paths = try await diff(host: host, root: root, intent: .pull, entries: entries)
        for path in paths {
            guard let wire = ManicTransferProtocol.documentsWirePath(root: root, relative: path) else { continue }
            _ = try await download(host: host, wirePath: wire)
        }
    }
    
    fileprivate func pushDocumentsTree(host: HostRecord, root: String) async throws {
        guard let directory = ManicTransferProtocol.documentsDirectory(relativeRoot: root) else { return }
        let entries = TransferHashCache.shared.entries(inDirectory: directory)
        let paths = try await diff(host: host, root: root, intent: .push, entries: entries)
        for path in paths {
            guard let wire = ManicTransferProtocol.documentsWirePath(root: root, relative: path),
                  let local = ManicTransferProtocol.localPath(for: wire) else { continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: local, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            try await upload(host: host, fileURL: URL(fileURLWithPath: local), wirePath: wire)
        }
    }
    
    /// Download a Documents file or directory when the host copy differs. A missing host file is skipped.
    fileprivate func pullFile(host: HostRecord, localPath: String, required: Bool) async throws {
        guard let relative = ManicTransferProtocol.documentsRelative(forLocalPath: localPath) else { return }
        let stat = try await stat(host: host, path: relative)
        if stat.isDirectory {
            try await pullDocumentsTree(host: host, root: relative)
            return
        }
        let localExists = FileManager.default.fileExists(atPath: localPath)
        if !stat.exists {
            if required && !localExists { throw TransferError.unreachable }
            return
        }
        let localHash = localExists ? TransferHashCache.shared.hash(ofFile: localPath)?.sha256 : nil
        if localHash == stat.sha256 { return }
        guard let wire = ManicTransferProtocol.documentsWirePath(root: relative, relative: "") else { return }
        _ = try await download(host: host, wirePath: wire)
    }
    
    /// Upload a new or changed Documents file. Host files that are absent locally stay on the host.
    fileprivate func pushFile(host: HostRecord, localPath: String) async throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDirectory),
              let relative = ManicTransferProtocol.documentsRelative(forLocalPath: localPath) else { return }
        if isDirectory.boolValue {
            try await pushDocumentsTree(host: host, root: relative)
            return
        }
        let stat = try await stat(host: host, path: relative)
        let localHash = TransferHashCache.shared.hash(ofFile: localPath)?.sha256
        guard !stat.exists || stat.sha256 != localHash else { return }
        guard let wire = ManicTransferProtocol.documentsWirePath(root: relative, relative: "") else { return }
        try await upload(host: host, fileURL: URL(fileURLWithPath: localPath), wirePath: wire)
    }
    
    /// PSV and Symbian have no ROM file. The installed title, firmware, and saves live in the core directory.
    private static func installsIntoCoreDirectory(_ game: Game) -> Bool {
        game.gameType == .psv || game.gameType == .symbian
    }
    
    /// Vita games use per-title inventories. Never diff the whole console on launch or exit.
    /// Symbian's libretro core name is already the EKA2L1 directory.
    private static func coreDirectoryName(for game: Game) -> String? {
        if game.gameType == ._3ds {
            return ManicTransferProtocol.documentsRelative(forLocalPath: R.Path.ThreeDS) ?? "3DS"
        }
        if game.gameType == .psv { return nil }
        if game.isFolderROM { return nil }
        return game.libretroCore?.name
    }
    
    private func pushGameFiles(host: HostRecord, gameId: String) async -> Bool {
        let paths: (core: String?, save: String?)? = await MainActor.run {
            guard let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameId) else { return nil }
            // Installed titles keep saves inside the core directory pushed below.
            // Folder ROM saves already went through the persistent queue, including offline changes.
            let save = Self.installsIntoCoreDirectory(game) || game.isFolderROM ? nil : (game.gameSaveUrl.isFileURL ? game.gameSaveUrl.path : nil)
            return (Self.coreDirectoryName(for: game), save)
        }
        guard let paths else { return false }
        do {
            if let core = paths.core {
                try await pushDocumentsTree(host: host, root: core)
            }
            if let save = paths.save {
                try await pushFile(host: host, localPath: save)
            }
            return true
        } catch TransferError.pairingExpired {
            await MainActor.run { self.notePairingExpired() }
            return false
        } catch {
            Log.error("TV transfer game push failed: \(error)")
            return false
        }
    }
    
    private func diff(host: HostRecord, root: String, intent: ManicTransferProtocol.DiffIntent, entries: [ManicTransferProtocol.FileEntry]) async throws -> [String] {
        let result = try await diffResponse(host: host, root: root, intent: intent, entries: entries)
        return result.paths
    }

    private func diffResponse(host: HostRecord, root: String, intent: ManicTransferProtocol.DiffIntent,
                              entries: [ManicTransferProtocol.FileEntry]) async throws -> ManicTransferProtocol.DiffResponse {
        var request = request(host: host, path: ManicTransferProtocol.Endpoint.diff)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(ManicTransferProtocol.DiffRequest(root: root, intent: intent, entries: entries))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        let (data, response) = try await session.data(for: request)
        try Self.check(response)
        return try JSONDecoder().decode(ManicTransferProtocol.DiffResponse.self, from: data)
    }
    
    private func stat(host: HostRecord, path: String) async throws -> ManicTransferProtocol.StatResponse {
        var request = request(host: host, path: ManicTransferProtocol.Endpoint.stat)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(ManicTransferProtocol.StatRequest(path: path))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        try Self.check(response)
        return try JSONDecoder().decode(ManicTransferProtocol.StatResponse.self, from: data)
    }
    
    private func offlineDeviceName() -> String {
        if let model = currentHost?.deviceModel, !model.isEmpty { return model }
        return currentHost?.hostName ?? ""
    }
}

#if canImport(CocoaAsyncSocket)
/// Keeps one TCP connection to the host and reads its heartbeats.
private final class TransferHeartbeatClient: NSObject, GCDAsyncSocketDelegate {
    weak var owner: TVTransferClient?
    private let queue = DispatchQueue(label: "com.aoshuang.manicemu.transfer-heartbeat-client")
    private var socket: GCDAsyncSocket?
    private var intentional = false
    
    func sendControllerReply(_ reply: Data) {
        queue.async {
            self.socket?.write(reply, withTimeout: 5, tag: 3)
        }
    }

    func connect(host: TVTransferClient.HostRecord) {
        queue.async {
            self.intentional = false
            let parts = host.address.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let port = UInt16(exactly: host.tcpPort), port > 0 else { return }
            if let socket = self.socket, socket.isConnected, socket.connectedHost == parts[0], socket.connectedPort == port {
                return
            }
            let previous = self.socket
            let socket = GCDAsyncSocket(delegate: self, delegateQueue: self.queue)
            self.socket = socket
            previous?.disconnect()
            do {
                try socket.connect(toHost: parts[0], onPort: port)
            } catch {
                Log.error("TV transfer heartbeat connect failed: \(error)")
                DispatchQueue.main.async { self.owner?.markLinkDown() }
            }
        }
    }
    
    func disconnect() {
        queue.async {
            self.intentional = true
            self.socket?.disconnect()
            self.socket = nil
        }
    }
    
    func socket(_ sock: GCDAsyncSocket, didConnectToHost host: String, port: UInt16) {
        sock.readData(toLength: 4, withTimeout: -1, tag: 1)
        DispatchQueue.main.async { self.owner?.markLinkUp() }
    }
    
    func socket(_ sock: GCDAsyncSocket, didRead data: Data, withTag tag: Int) {
        if tag == 1 {
            let length = data.withUnsafeBytes { raw -> UInt32 in
                guard raw.count >= 4 else { return 0 }
                return UInt32(bigEndian: raw.loadUnaligned(as: UInt32.self))
            }
            guard length > 0, length < 1_000_000 else {
                sock.disconnect()
                return
            }
            sock.readData(toLength: UInt(length), withTimeout: -1, tag: 2)
            return
        }
        if let payload = TransferHeartbeat.payload(from: data) {
            DispatchQueue.main.async { self.owner?.receiveHeartbeat(payload) }
        }
        sock.readData(toLength: 4, withTimeout: -1, tag: 1)
    }
    
    func socketDidDisconnect(_ sock: GCDAsyncSocket, withError err: Error?) {
        guard sock === socket, !intentional else { return }
        DispatchQueue.main.async { self.owner?.markLinkDown() }
    }
}
#endif

/// Bonjour browser for `ManicTransferProtocol.serviceType`.
final class TVTransferBrowser {
    private var browser: NWBrowser?
    private var latest: [TVTransferClient.DiscoveredHost] = []
    private var detailTasks: [String: Task<Void, Never>] = [:]
    var onUpdate: (([TVTransferClient.DiscoveredHost]) -> Void)?
    
    func start() {
        stop()
        // `.bonjour` does not query TXT records, so the model and version never arrive.
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: ManicTransferProtocol.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.apply(results)
        }
        browser.start(queue: .main)
        self.browser = browser
    }
    
    func stop() {
        detailTasks.values.forEach { $0.cancel() }
        detailTasks.removeAll()
        latest.removeAll()
        browser?.cancel()
        browser = nil
    }
    
    private func apply(_ results: Set<NWBrowser.Result>) {
        let found = results.compactMap { result -> TVTransferClient.DiscoveredHost? in
            guard case .service(let name, _, _, _) = result.endpoint else { return nil }
            var deviceModel = ""
            var appVersion = ""
            var hostId = ""
            if case .bonjour(let record) = result.metadata {
                deviceModel = record[ManicTransferProtocol.TXTKey.deviceModel] ?? ""
                appVersion = record[ManicTransferProtocol.TXTKey.appVersion] ?? ""
                hostId = record[ManicTransferProtocol.TXTKey.hostId] ?? ""
            }
            if let previous = latest.first(where: { $0.name == name }) {
                if deviceModel.isEmpty { deviceModel = previous.deviceModel }
                if appVersion.isEmpty { appVersion = previous.appVersion }
                if hostId.isEmpty { hostId = previous.hostId }
            }
            return TVTransferClient.DiscoveredHost(name: name,
                                                   endpoint: result.endpoint,
                                                   deviceModel: deviceModel,
                                                   appVersion: appVersion,
                                                   hostId: hostId)
        }.sorted { $0.name < $1.name }
        latest = found
        onUpdate?(found)
        let visible = Set(found.map(\.name))
        for name in detailTasks.keys where !visible.contains(name) {
            detailTasks[name]?.cancel()
            detailTasks[name] = nil
        }
        for host in found where host.hostId.isEmpty || host.deviceModel.isEmpty || host.appVersion.isEmpty {
            guard detailTasks[host.name] == nil else { continue }
            detailTasks[host.name] = Task { [weak self] in
                let described = await TVTransferClient.shared.details(for: host)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.detailTasks[host.name] = nil
                    guard let index = self.latest.firstIndex(where: { $0.name == host.name }) else { return }
                    let current = self.latest[index]
                    let merged = TVTransferClient.DiscoveredHost(name: current.name,
                                                                 endpoint: current.endpoint,
                                                                 deviceModel: current.deviceModel.isEmpty ? described.deviceModel : current.deviceModel,
                                                                 appVersion: current.appVersion.isEmpty ? described.appVersion : current.appVersion,
                                                                 hostId: current.hostId.isEmpty ? described.hostId : current.hostId)
                    guard merged != current else { return }
                    self.latest[index] = merged
                    self.onUpdate?(self.latest)
                }
            }
        }
    }
    
    /// One-shot browse used when a paired host changed its address.
    static func discover(timeout: TimeInterval) async -> [TVTransferClient.DiscoveredHost] {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                let browser = TVTransferBrowser()
                var latest: [TVTransferClient.DiscoveredHost] = []
                browser.onUpdate = { latest = $0 }
                browser.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                    browser.stop()
                    continuation.resume(returning: latest)
                }
            }
        }
    }
}

/// Full-screen code entry used when the saved token no longer matches the host.
enum TVTransferRepairPrompt {
    private static var showing = false
    
    static func show() {
        DispatchQueue.main.async {
            guard !showing, let presenter = topPresenter() else { return }
            showing = true
            let controller = TVTransferCodeViewController(repairingCurrentHost: ())
            controller.modalPresentationStyle = .fullScreen
            controller.onCancel = {
                showing = false
                TVTransferClient.shared.didDismissRepair()
            }
            controller.onPaired = { _ in
                showing = false
                TVTransferClient.shared.didRepair()
            }
            presenter.present(controller, animated: true)
        }
    }
    
    private static func topPresenter() -> UIViewController? {
        var controller = TVSceneDelegate.applicationWindow?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }
}
