//
//  TVTransferClient.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import Network
import RealmSwift
import IceCream
import KeychainAccess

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
        let token: String
        var appVersion: String
    }
    
    /// A host found through Bonjour, not yet resolved or paired.
    struct DiscoveredHost: Equatable {
        let name: String
        let endpoint: NWEndpoint
    }
    
    enum State: Equatable {
        case idle, connecting, syncing, ready, offline
    }
    
    enum TransferError: Error {
        case unreachable
        case versionMismatch(hostVersion: String)
        case wrongCode
        case unauthorized
        case server(Int)
        case invalidResponse
        
        var message: String {
            switch self {
            case .unreachable: return R.string.localizable.tvTransferErrorUnreachable()
            case .versionMismatch(let hostVersion): return R.string.localizable.tvTransferErrorVersion(hostVersion, R.Config.AppVersion)
            case .wrongCode: return R.string.localizable.tvTransferErrorWrongCode()
            case .unauthorized: return R.string.localizable.tvTransferErrorUnauthorized()
            case .server, .invalidResponse: return R.string.localizable.tvTransferErrorServer()
            }
        }
    }
    
    /// Records and files waiting to be written back to the host.
    private struct PendingQueue: Codable {
        /// `"<recordType>|<primaryKey>"`
        var records: [String] = []
        /// Wire paths, e.g. `Nestopia/Game.srm`.
        var files: [String] = []
        var isEmpty: Bool { records.isEmpty && files.isEmpty }
    }
    
    private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
        }
    }
    
    private(set) var currentHost: HostRecord?
    private var pending = PendingQueue()
    private var etags: [String: String] = [:]
    private var notificationTokens: [NotificationToken] = []
    private var saveFlushObserver: Any?
    private var isFlushing = false
    private var isRefreshing = false
    private var flushWorkItem: DispatchWorkItem?
    /// Games whose ROM / saves were refreshed for the launch in progress.
    private var preparedGameIds = Set<String>()
    
    private static let keychain = Keychain(service: R.Config.AppIdentifier + ".tv.transfer-hosts")
    private static let hostsKey = "Hosts"
    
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
        TVStorage.shared.removeModeData(.transfer(hostId: hostId))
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
                                      appVersion: pairResponse.host.appVersion)
                saveHost(host)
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
        guard let host = pairedHosts.first(where: { $0.hostId == hostId }) else {
            state = .offline
            return
        }
        currentHost = host
        loadPersistedState()
        observeLocalChanges()
        saveFlushObserver = NotificationCenter.default.addObserver(forName: .tvGameSavesDidFlush, object: nil, queue: .main) { [weak self] notification in
            guard let self, let gameId = notification.object as? String else { return }
            self.enqueueSaveFile(gameId: gameId)
            if notification.userInfo?[tvGameDidExitKey] as? Bool == true {
                self.preparedGameIds.remove(gameId)
                UIView.makeToast(message: R.string.localizable.tvTransferWritingBack())
            }
            self.scheduleFlush(after: 0.5)
        }
        refresh()
    }
    
    func stop() {
        notificationTokens.forEach { $0.invalidate() }
        notificationTokens.removeAll()
        if let saveFlushObserver {
            NotificationCenter.default.removeObserver(saveFlushObserver)
        }
        saveFlushObserver = nil
        flushWorkItem?.cancel()
        currentHost = nil
        pending = PendingQueue()
        etags = [:]
        preparedGameIds.removeAll()
        state = .idle
    }
    
    /// Scene became active again: retry write-backs and re-sync when idle.
    func resume() {
        guard currentHost != nil else { return }
        refresh()
    }
    
    func discardPendingWriteBacks() {
        pending = PendingQueue()
        savePending()
        NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
    }
    
    /// Write back first, then mirror the host. A snapshot is never merged over unsent local changes.
    private func refresh() {
        guard let host = currentHost, !isRefreshing else { return }
        isRefreshing = true
        state = .connecting
        Task {
            defer { Task { @MainActor in self.isRefreshing = false } }
            guard let reachable = await self.ensureReachable(host) else {
                await MainActor.run { self.state = .offline }
                return
            }
            await MainActor.run { self.currentHost = reachable }
            let flushed = await self.flushNow()
            let canPull = await MainActor.run { flushed && self.pending.isEmpty && !PlayViewController.isGaming }
            guard canPull else {
                await MainActor.run { self.state = flushed ? .ready : .offline }
                return
            }
            await MainActor.run { self.state = .syncing }
            do {
                try await self.pullSnapshot(from: reachable)
                await MainActor.run { self.state = .ready }
                await self.prefetchMissingAssets(from: reachable)
            } catch {
                Log.error("TV transfer snapshot failed: \(error)")
                await MainActor.run { self.state = .offline }
            }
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
        var replacedAssets: [CreamAsset] = []
        
        local.beginWrite()
        for game in remote.objects(Game.self) where allowedTypes.contains(game.gameType) {
            if let existing = local.object(ofType: Game.self, forPrimaryKey: game.id) {
                replacedAssets.append(contentsOf: Self.assets(of: existing))
                for state in existing.gameSaveStates {
                    replacedAssets.append(contentsOf: Self.assets(of: state))
                }
            }
            local.create(Game.self, value: game, update: .modified)
            keptGames.insert(game.id)
            game.gameSaveStates.forEach { keptStates.insert($0.name) }
            game.gameCheats.forEach { keptCheats.insert($0.id) }
        }
        let staleGames = Array(local.objects(Game.self).filter { !keptGames.contains($0.id) })
        for game in staleGames {
            replacedAssets.append(contentsOf: Self.assets(of: game))
        }
        let staleStates = Array(local.objects(GameSaveState.self).filter { !keptStates.contains($0.name) })
        for state in staleStates {
            replacedAssets.append(contentsOf: Self.assets(of: state))
        }
        let staleCheats = Array(local.objects(GameCheat.self).filter { !keptCheats.contains($0.id) })
        local.delete(staleStates)
        local.delete(staleCheats)
        local.delete(staleGames)
        // Only the rows go; the files keep their names and are reused by the new rows.
        // The same row can be listed twice, so check validity right before each delete.
        for asset in replacedAssets where !asset.isInvalidated {
            local.delete(asset)
        }
        try local.commitWrite(withoutNotifying: notificationTokens)
    }
    
    private static func assets(of object: Object) -> [CreamAsset] {
        object.objectSchema.properties
            .filter { $0.type == .object && !$0.isArray && $0.objectClassName == CreamAsset.className() }
            .compactMap { object[$0.name] as? CreamAsset }
    }
    
    /// Covers and save-state files are fetched after the library appears.
    private func prefetchMissingAssets(from host: HostRecord) async {
        let fileNames: [String] = await MainActor.run {
            let local = Database.realm
            var names: [String] = []
            for game in local.objects(Game.self) {
                names.append(contentsOf: Self.assets(of: game).map { $0.filePath.lastPathComponent })
                for state in game.gameSaveStates {
                    names.append(contentsOf: Self.assets(of: state).map { $0.filePath.lastPathComponent })
                }
            }
            let root = CreamAsset.creamAssetDefaultURL()
            return names.filter { !FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
        }
        for name in fileNames {
            _ = try? await download(host: host, wirePath: ManicTransferProtocol.Root.creamAsset.rawValue + "/" + name)
        }
        if !fileNames.isEmpty {
            await MainActor.run {
                // Cover views read the files directly; a theme refresh redraws them.
                NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
            }
        }
    }
    
    // MARK: Game launch
    
    /// Transfer mode refreshes the ROM and saves before every launch.
    func needsPreparation(for game: Game) -> Bool {
        TVStorage.shared.currentMode?.isTransfer == true && !preparedGameIds.contains(game.id)
    }
    
    func prepare(game: Game, completion: @escaping (Bool) -> Void) {
        guard let host = currentHost else {
            completion(game.isRomExtsts)
            return
        }
        let gameId = game.id
        let romPath = ManicTransferProtocol.wirePath(forLocalPath: game.romUrl.path)
        let savePath = ManicTransferProtocol.wirePath(forLocalPath: game.gameSaveUrl.path)
        let stateAssets = game.gameSaveStates.flatMap { Self.assets(of: $0) }.map { $0.filePath }
        let pendingFiles = Set(pending.files)
        UIView.makeLoading()
        Task {
            var romReady = false
            if let romPath {
                romReady = (try? await self.download(host: host, wirePath: romPath)) != nil
            }
            // A save not yet written back is newer than the host copy.
            if let savePath, !pendingFiles.contains(savePath) {
                _ = try? await self.download(host: host, wirePath: savePath, allowMissing: true)
            }
            for url in stateAssets where !FileManager.default.fileExists(atPath: url.path) {
                _ = try? await self.download(host: host, wirePath: ManicTransferProtocol.Root.creamAsset.rawValue + "/" + url.lastPathComponent)
            }
            await MainActor.run {
                UIView.hideLoading()
                let romExists = Database.realm.object(ofType: Game.self, forPrimaryKey: gameId)?.isRomExtsts ?? false
                if romReady || romExists {
                    self.preparedGameIds.insert(gameId)
                    completion(true)
                } else {
                    UIView.makeToast(message: R.string.localizable.tvTransferErrorUnreachable())
                    completion(false)
                }
            }
        }
    }
    
    // MARK: Write-back
    
    private func observeLocalChanges() {
        let realm = Database.realm
        notificationTokens = [
            observe(realm.objects(Game.self)) { "\(Game.className())|\($0.id)" },
            observe(realm.objects(GameSaveState.self)) { "\(GameSaveState.className())|\($0.name)" },
            observe(realm.objects(GameCheat.self)) { "\(GameCheat.className())|\($0.id)" }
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
    
    private func enqueueSaveFile(gameId: String) {
        guard let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameId),
              FileManager.default.fileExists(atPath: game.gameSaveUrl.path),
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
        let snapshot: (host: HostRecord, queue: PendingQueue, package: TransferRecordCodec.Package?)? = await MainActor.run {
            guard let host = self.currentHost, !self.isFlushing, !self.pending.isEmpty else { return nil }
            self.isFlushing = true
            let objects = self.pending.records.compactMap { Self.object(forKey: $0) }
            // Covers stay on the host; only save states created here carry their files.
            let package = try? TransferRecordCodec.encode(objects) { object, _ in object is GameSaveState }
            return (host, self.pending, package)
        }
        guard let snapshot else {
            return await MainActor.run { self.pending.isEmpty }
        }
        var sentRecords = false
        var sentFiles: [String] = []
        do {
            if let package = snapshot.package, !snapshot.queue.records.isEmpty {
                for asset in package.assetFiles {
                    try await upload(host: snapshot.host, fileURL: asset, wirePath: ManicTransferProtocol.Root.inbox.rawValue + "/" + asset.lastPathComponent)
                }
                var request = request(host: snapshot.host, path: ManicTransferProtocol.Endpoint.records)
                request.httpMethod = "POST"
                request.httpBody = package.data
                request.setValue("application/x-plist", forHTTPHeaderField: "Content-Type")
                let (_, response) = try await session.data(for: request)
                try Self.check(response)
            }
            sentRecords = true
            for wirePath in snapshot.queue.files {
                guard let localPath = ManicTransferProtocol.localPath(for: wirePath),
                      FileManager.default.fileExists(atPath: localPath) else {
                    sentFiles.append(wirePath)
                    continue
                }
                try await upload(host: snapshot.host, fileURL: URL(fileURLWithPath: localPath), wirePath: wirePath)
                sentFiles.append(wirePath)
            }
        } catch {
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
    
    /// GET with `If-None-Match`; replaces the local file atomically. Returns the local path.
    @discardableResult
    private func download(host: HostRecord, wirePath: String, allowMissing: Bool = false) async throws -> String? {
        guard let localPath = ManicTransferProtocol.localPath(for: wirePath) else { return nil }
        let exists = FileManager.default.fileExists(atPath: localPath)
        var request = request(host: host, path: ManicTransferProtocol.Endpoint.file,
                              query: [URLQueryItem(name: ManicTransferProtocol.pathQueryKey, value: wirePath)])
        if exists, let etag = await MainActor.run(body: { self.etags[wirePath] }) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (tempURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 304 { return localPath }
        if status == 404, allowMissing { return nil }
        try Self.check(response)
        try FileManager.default.createDirectory(atPath: localPath.deletingLastPathComponent, withIntermediateDirectories: true)
        let stagingPath = localPath.deletingLastPathComponent.appendingPathComponent(".\(UUID().uuidString).download")
        try FileManager.default.moveItem(atPath: tempURL.path, toPath: stagingPath)
        guard rename(stagingPath, localPath) == 0 else {
            try? FileManager.default.removeItem(atPath: stagingPath)
            throw TransferError.invalidResponse
        }
        if let etag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag") {
            await MainActor.run {
                self.etags[wirePath] = etag
                self.saveEtags()
            }
        }
        return localPath
    }
    
    private func upload(host: HostRecord, fileURL: URL, wirePath: String) async throws {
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
    
    /// Try the last address; if it no longer answers as this host, look it up again through Bonjour.
    private func ensureReachable(_ host: HostRecord) async -> HostRecord? {
        if let info = try? await fetchInfo(address: host.address), info.hostId == host.hostId {
            return host
        }
        let found = await TVTransferBrowser.discover(timeout: 5)
        for candidate in found {
            guard let address = await Self.resolve(candidate.endpoint),
                  let info = try? await fetchInfo(address: address),
                  info.hostId == host.hostId else { continue }
            var updated = host
            updated.address = address
            updated.hostName = info.hostName
            updated.appVersion = info.appVersion
            saveHost(updated)
            return updated
        }
        return nil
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

/// Bonjour browser for `ManicTransferProtocol.serviceType`.
final class TVTransferBrowser {
    private var browser: NWBrowser?
    var onUpdate: (([TVTransferClient.DiscoveredHost]) -> Void)?
    
    func start() {
        stop()
        let browser = NWBrowser(for: .bonjour(type: ManicTransferProtocol.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap { result -> TVTransferClient.DiscoveredHost? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return TVTransferClient.DiscoveredHost(name: name, endpoint: result.endpoint)
            }
            self?.onUpdate?(hosts.sorted { $0.name < $1.name })
        }
        browser.start(queue: .main)
        self.browser = browser
    }
    
    func stop() {
        browser?.cancel()
        browser = nil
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
