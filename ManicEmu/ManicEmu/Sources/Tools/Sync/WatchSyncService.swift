//
//  WatchSyncService.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Kingfisher
import Photos
import RealmSwift
import UIKit
import WatchConnectivity

/// iPhone side of Play on Apple Watch. The phone owns the library and pushes
/// ROM, cover, and BIOS files. Battery saves move both ways, and a different
/// existing save is kept aside until the user confirms the overwrite.
final class WatchSyncService: NSObject, WCSessionDelegate {
    static let shared = WatchSyncService()

    private let defaults = UserDefaults.standard
    private var activated = false
    /// Online covers already requested, so a catalog rebuild does not download the same URL again.
    private var coverFetches: Set<String> = []
    private var fetchedCovers: [String: Data] = [:]
    private var playingGameId = ""
    private var remote = WatchSyncCatalog.empty
    private var romInFlight = false
    private var queuedROMs: [(URL, [String: Any])] = []
    private var pendingPrompt = false
    /// Catalog hashing and cover encoding run here. WCSession calls stay on the main queue.
    private let catalogQueue = DispatchQueue(label: "com.aoshuang.manicemu.watchsync.catalog", qos: .utility)
    private var catalogPending = CatalogRequest()
    private var catalogBusy = false
    private var catalogScheduled = false
    private var placeholderHex = ""

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.deferredVMUs.removeAll()
            self.presentPendingSave()
            if !self.subscriptions.isEmpty || !self.removedVMUs.isEmpty { self.refresh() }
        }
    }

    func activate() {
        guard WCSession.isSupported() else {
            WatchSyncLog.iOS("activate skipped: WatchConnectivity is not supported")
            return
        }
        observeLCD()
        restoreEnabledFromRealm()
        let session = WCSession.default
        WatchSyncLog.iOS("activate enabled=\(enabledIDs().count) paired=\(session.isPaired) watchApp=\(session.isWatchAppInstalled) reachable=\(session.isReachable)")
        session.delegate = self
        session.activate()
    }

    /// The game currently open in the iOS player. Saves for it are not pushed until it closes.
    func setPlaying(gameId: String?) {
        let next = gameId ?? ""
        guard next != playingGameId else {
            if next.isEmpty { presentPendingSave() }
            return
        }
        WatchSyncLog.iOS("playing \(next.isEmpty ? "cleared" : String(next.prefix(8)))")
        playingGameId = next
        publishCatalog()
        if next.isEmpty {
            presentPendingSave()
            reconcile()
        }
    }

    func setEnabled(_ enabled: Bool, game: Game) {
        WatchSyncLog.iOS("setEnabled \(enabled) \(game.name) id=\(String(game.id.prefix(8))) system=\(Self.systemIdentifier(game.effectiveGameType) ?? "-")")
        var ids = enabledIDs()
        if enabled {
            ids.insert(game.id)
        } else {
            ids.remove(game.id)
            sendDelete(game.id)
        }
        storeEnabledIDs(ids)
        publishCatalog()
        reconcile()
    }

    func refresh() {
        publishCatalog()
        reconcile()
    }

    // A new id on every enable prevents delayed deletes and files from reaching a replacement card.
    private var subscriptions: [String: String] {
        get { defaults.dictionary(forKey: "watch.vmu") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "watch.vmu") }
    }

    private var removedVMUs: Set<String> {
        get { Set(defaults.stringArray(forKey: "watch.removedVMUs") ?? []) }
        set { defaults.set(Array(newValue), forKey: "watch.removedVMUs") }
    }
    private let vmuRetries = VMUTransferRetries()
    private var deferredVMUs = Set<String>()
    private var cardsDueAfterPlay = Set<String>()
    private var watchCatalogRefreshID = ""

    private var watchAvailable: Bool {
        guard activated else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    var vmuWaitingForWatch: Bool { !watchAvailable }

    func sendsVMU(_ url: URL) -> Bool { subscriptions[VMUCards.key(url)] != nil }

    func setVMU(_ url: URL, enabled: Bool) {
        let name = VMUCards.key(url)
        if activated {
            let session = WCSession.default
            Log.debug("VMU sync enabled=\(enabled), paired=\(session.isPaired), installed=\(session.isWatchAppInstalled), reachable=\(session.isReachable)")
        }
        if enabled {
            guard VMUCards.urls.contains(url), (try? VMUCards.read(url)) != nil else { return }
            if subscriptions[name] == nil { subscriptions[name] = "card-" + UUID().uuidString }
        } else if let id = subscriptions.removeValue(forKey: name) {
            removedVMUs.insert(id)
            deferredVMUs.remove(id)
            cardsDueAfterPlay.remove(id)
            if activated {
                cancelOutstanding(gameId: id, kind: .save)
                cancelOutstanding(gameId: id, kind: .bios)
            }
            sendDelete(id)
            try? FileManager.default.removeItem(at: pendingURL(id))
            for key in [syncedKey(id), rejectedKey(id), "watch.vmuBase." + id] { defaults.removeObject(forKey: key) }
        }
        refresh()
    }

    private func cardURL(_ id: String) -> URL? {
        guard let key = subscriptions.first(where: { $0.value == id })?.key else { return nil }
        return VMUCards.card(for: key)
    }

    private func pushVMU(_ game: WatchSyncGame, other: WatchSyncGame?, busy: Bool) {
        guard !vmuWaitingForWatch, let url = cardURL(game.id) else { return }
        if !game.biosHash.isEmpty, let bios = VMUCards.bios, other?.biosHash != game.biosHash,
           !WCSession.default.outstandingFileTransfers.contains(where: {
               $0.file.metadata?[WatchSyncMeta.kind] as? String == WatchSyncKind.bios.rawValue &&
               $0.file.metadata?[WatchSyncMeta.sha256] as? String == game.biosHash
           }) {
            enqueue(bios, game: game, kind: .bios, fileName: VMUImage.firmwareName, hash: game.biosHash, rom: false)
        }
        guard dcSession == nil, !game.playing, !busy, other?.playing != true, !game.saveHash.isEmpty,
              !fileExists(pendingURL(game.id)) else { return }
        let theirs = other?.saveHash ?? ""
        if theirs == game.saveHash {
            defaults.set(theirs, forKey: syncedKey(game.id))
            if defaults.object(forKey: rejectedKey(game.id)) != nil {
                defaults.removeObject(forKey: rejectedKey(game.id))
                publishCatalog()
            }
            guard cardsDueAfterPlay.contains(game.id) else { return }
        } else if !theirs.isEmpty, theirs != game.rejectedSaveHash,
                  game.saveHash == defaults.string(forKey: syncedKey(game.id)) {
            // A newer Watch save must come back before the phone can send a snapshot.
            return
        }
        guard outstandingHash(gameId: game.id, kind: .save) != game.saveHash,
              let image = try? VMUCards.read(url), WatchSyncHash.sha256(of: image.bytes) == game.saveHash else { return }
        cardsDueAfterPlay.remove(game.id)
        enqueueData(image.bytes, game: game, kind: .save, fileName: "game.bin", hash: game.saveHash)
    }

    private func receiveVMU(id: String, hash: String, base: String, file: URL) {
        defer { try? FileManager.default.removeItem(at: file) }
        guard subscriptions.values.contains(id), !hash.isEmpty, hash != defaults.string(forKey: rejectedKey(id)),
              let image = try? VMUCards.read(file), WatchSyncHash.sha256(of: image.bytes) == hash else { return }
        do {
            let pending = pendingURL(id)
            if fileExists(pending) {
                let prior = try Data(contentsOf: pending)
                if prior == image.bytes {
                    presentPendingSave()
                    return
                }
                try backup(prior, source: "Watch", id: id)
            }
            try image.bytes.write(to: pending, options: .atomic)
            defaults.set(base, forKey: "watch.vmuBase." + id)
            publishCatalog()
            presentPendingSave()
        } catch { WatchSyncLog.iOS("Cannot stage VMU: \(error)") }
    }

    private func backup(_ data: Data, source: String, id: String) throws {
        let name = subscriptions.first { $0.value == id }?.key.components(separatedBy: "/").last ?? id
        let folder = URL(fileURLWithPath: R.Path.Flycast).appendingPathComponent("VMU Backups", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(source + "-" + WatchSyncHash.sha256(of: data) + ".bin")
        if !fileExists(file) { try data.write(to: file, options: .atomic) }
        guard try Data(contentsOf: file) == data else { throw VMUImage.Failure.changed }
    }

    private func presentPendingVMU() -> Bool {
        guard dcSession == nil else { return false }
        for id in subscriptions.values where !deferredVMUs.contains(id) && fileExists(pendingURL(id)) {
            guard let url = cardURL(id), let incoming = try? VMUCards.read(pendingURL(id)),
                  let current = try? VMUCards.read(url) else { continue }
            handleVMU(id: id, url: url, incoming: incoming, current: current)
            return true
        }
        return false
    }

    private func handleVMU(id: String, url: URL, incoming: VMUImage, current: VMUImage) {
        let hash = WatchSyncHash.sha256(of: incoming.bytes)
        let local = WatchSyncHash.sha256(of: current.bytes)
        let base = defaults.string(forKey: "watch.vmuBase." + id)
        let conflict = local != hash && local != base
        func resolve(_ accept: Bool) {
            pendingPrompt = false
            guard dcSession == nil, cardURL(id) == url, WatchSyncHash.sha256(of: url) == local,
                  WatchSyncHash.sha256(of: pendingURL(id)) == hash else {
                presentPendingSave()
                return
            }
            do {
                if conflict {
                    try backup(current.bytes, source: "iPhone", id: id)
                    try backup(incoming.bytes, source: "Watch", id: id)
                }
                if accept && local != hash { try incoming.bytes.write(to: url, options: .atomic) }
            } catch {
                UIView.makeToast(message: R.string.localizable.vmuError())
                return
            }
            if accept {
                defaults.set(hash, forKey: syncedKey(id))
                defaults.removeObject(forKey: rejectedKey(id))
            } else {
                defaults.set(hash, forKey: rejectedKey(id))
            }
            do { try FileManager.default.removeItem(at: pendingURL(id)) }
            catch { WatchSyncLog.iOS("Cannot clear VMU pending file: \(error)"); return }
            defaults.removeObject(forKey: "watch.vmuBase." + id)
            VMUCards.notify()
            DispatchQueue.main.async { self.presentPendingSave() }
        }
        guard conflict else { resolve(true); return }
        pendingPrompt = true
        let strings = R.string.localizable.self
        ChevronSheetView.show(icon: .symbol(.memorychip), title: strings.vmuConflictTitle(),
                              detail: strings.vmuConflictDetail(VMUCards.title(url)),
                              stringOptions: [strings.vmuKeepPhone(), strings.vmuKeepWatch(), strings.vmuDecideLater()]) { [weak self] choice in
            guard let self else { return }
            switch choice {
            case 0: resolve(false)
            case 1: resolve(true)
            default:
                self.pendingPrompt = false
                self.deferredVMUs.insert(id)
                self.presentPendingSave()
            }
        }
    }

    // A live LCD is independent of the card subscription and never accepts input.
    private var dcSession: UUID?
    private var dcTitle = ""
    private var displayTimer: Timer? {
        didSet {
            #if DEBUG
            if (displayTimer == nil) != (oldValue == nil) {
                Log.debug("VMU mirror \(displayTimer == nil ? "stopped" : "started"), active=\(watchDisplayActive), reachable=\(watchReachable), sequence=\(sequence)")
            }
            #endif
        }
    }
    private var watchDisplayActive = false
    private var statusTimer: Timer?
    private var viewingSession: UUID?

    private var watchReachable: Bool {
        watchAvailable && WCSession.default.isReachable
    }

    private var pixels = Data(count: 192)
    private var sentPixels = Data()
    private var lastFrame = 0.0
    private var sequence: Int64 = 0
    private var receivedLCD = false

    func beginDC(title: String) -> UUID {
        let id = UUID()
        displayTimer?.invalidate()
        displayTimer = nil
        statusTimer?.invalidate()
        statusTimer = nil
        viewingSession = nil
        dcSession = id
        dcTitle = title
        pixels = Data(count: 192)
        updateDisplayConnection(query: true)
        publishCatalog()
        return id
    }

    func endDC(_ id: UUID) {
        guard dcSession == id else { return }
        displayTimer?.invalidate()
        displayTimer = nil
        statusTimer?.invalidate()
        statusTimer = nil
        viewingSession = nil
        dcTitle = ""
        sendDisplay(statusOnly: true)
        dcSession = nil
        cardsDueAfterPlay.formUnion(subscriptions.values)
        presentPendingSave()
        refresh()
    }

    private func observeLCD() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, object, _ in
                guard let observer, let object else { return }
                let frame = Unmanaged<NSData>.fromOpaque(object).takeUnretainedValue() as Data
                let service = Unmanaged<WatchSyncService>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async {
                    guard service.displayTimer != nil, service.watchDisplayActive, frame.count == 192 else { return }
                    if !service.receivedLCD {
                        service.receivedLCD = true
                        Log.debug("Flycast A1 LCD active, 48×32")
                    }
                    service.pixels = frame
                    service.sendDisplay()
                }
            }, "com.aoshuang.manicemu.vmu.lcd" as CFString, nil, .deliverImmediately)
    }

    private func updateDisplayConnection(query: Bool = false) {
        let reachable = watchReachable
        if !reachable { watchDisplayActive = false }
        guard let dcSession, reachable, watchDisplayActive else {
            displayTimer?.invalidate()
            displayTimer = nil
            statusTimer?.invalidate()
            statusTimer = nil
            viewingSession = nil
            if query, self.dcSession != nil, reachable {
                WCSession.default.sendMessage(["vmuQuery": true], replyHandler: nil)
            }
            return
        }
        if statusTimer == nil {
            sendDisplay(statusOnly: true)
            statusTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                self?.sendDisplay(statusOnly: true)
            }
        }
        guard viewingSession == dcSession else {
            displayTimer?.invalidate()
            displayTimer = nil
            return
        }
        guard displayTimer == nil else { return }
        sentPixels.removeAll()
        receivedLCD = false
        displayTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.requestDisplayFrame()
        }
        requestDisplayFrame(force: true)
    }

    private func requestDisplayFrame(force: Bool = false) {
        guard watchDisplayActive, watchReachable, dcSession != nil else {
            updateDisplayConnection()
            return
        }
        // A non-nil sender asks for a fresh snapshot even on an unchanged screen.
        CFNotificationCenterPostNotification(CFNotificationCenterGetLocalCenter(),
            CFNotificationName("com.aoshuang.manicemu.vmu.request" as CFString),
            force ? Unmanaged.passUnretained(self).toOpaque() : nil, nil, false)
        if !force { sendDisplay() }
    }

    private func sendDisplay(statusOnly: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard watchDisplayActive, watchReachable, let id = dcSession,
              statusOnly || (viewingSession == id && receivedLCD && (pixels != sentPixels || now - lastFrame > 2)) else { return }
        sequence = max(sequence + 1, Int64(Date().timeIntervalSince1970 * 1000))
        var message: [String: Any] = ["vmuSession": id.uuidString, "title": dcTitle, "sequence": sequence,
                                      "streaming": viewingSession == id]
        if !statusOnly {
            lastFrame = now
            sentPixels = pixels
            message["lcd"] = pixels
        }
        WCSession.default.sendMessage(message, replyHandler: nil)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
#if !targetEnvironment(simulator)
        if WalkerLink.shared.message(message) { return }
#endif
        guard let active = message["vmuRequest"] as? Bool else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let session = message["vmuFrames"] as? String {
                if !session.isEmpty && session != self.dcSession?.uuidString { return }
                self.viewingSession = active ? UUID(uuidString: session) : nil
            }
            self.watchDisplayActive = active
            self.updateDisplayConnection()
            // A newly installed Watch may lack a context previously queued on the phone.
            if active, message["vmuQuery"] == nil, !self.subscriptions.isEmpty {
                self.watchCatalogRefreshID = UUID().uuidString
                self.refresh()
            }
        }
    }

    // MARK: - Catalog

    private func enabledIDs() -> Set<String> {
        Set(defaults.stringArray(forKey: Keys.enabled) ?? [])
    }

    /// The switch lives on the game. Rebuild the transfer set from that flag so a reinstall of preferences still syncs.
    private func restoreEnabledFromRealm() {
        var ids = enabledIDs()
        let before = ids
        for game in Database.realm.objects(Game.self) where !game.isDeleted {
            if game.getExtraBool(key: ExtraKey.playOnWatch.rawValue) == true,
               Self.systemIdentifier(game.effectiveGameType) != nil {
                ids.insert(game.id)
            }
        }
        if ids != before { storeEnabledIDs(ids) }
    }

    private func storeEnabledIDs(_ ids: Set<String>) {
        defaults.set(Array(ids), forKey: Keys.enabled)
    }

    private func syncedKey(_ id: String) -> String { "watch.synced.\(id)" }
    private func rejectedKey(_ id: String) -> String { "watch.rejected.\(id)" }
    private func pendingURL(_ id: String) -> URL {
        let fm = FileManager.default
        let old = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("WatchSyncPending")
        let directory = id.hasPrefix("card-")
            ? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WatchSyncPending")
            : old
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(id)
        if old != directory, !fileExists(url), fileExists(old.appendingPathComponent(id)) {
            try? fm.moveItem(at: old.appendingPathComponent(id), to: url)
        }
        return url
    }

    private func publishCatalog() {
        scheduleCatalog(publish: true, reconcile: false)
    }

    private struct CatalogRequest {
        var publish = false
        var reconcile = false
    }

    /// Bytes copied off the Realm object before hashing. Realm objects stay on the main queue.
    private struct CatalogInput {
        var id: String
        var title: String
        var system: String
        var romURL: URL
        var saveURL: URL
        var romExtension: String
        var storedCover: Data?
        var cachedCoverJPEG: Data?
        var biosURL: URL?
        var rejectedSaveHash: String
        var playing: Bool
    }

    /// Coalesces publish and reconcile that arrive in the same turn, then hashes off the main queue.
    private func scheduleCatalog(publish: Bool, reconcile: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.scheduleCatalog(publish: publish, reconcile: reconcile)
            }
            return
        }
        catalogPending.publish = catalogPending.publish || publish
        catalogPending.reconcile = catalogPending.reconcile || reconcile
        guard !catalogScheduled else { return }
        catalogScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.catalogScheduled = false
            guard self.catalogPending.publish || self.catalogPending.reconcile, !self.catalogBusy else { return }
            self.startCatalogJob()
        }
    }

    private func startCatalogJob() {
        // Pairing and installation changes trigger a fresh catalog. Background
        // transfers still work when the installed Watch app is not in front.
        guard watchAvailable else {
            catalogPending = CatalogRequest()
            catalogBusy = false
            return
        }
        catalogBusy = true
        let request = catalogPending
        catalogPending = CatalogRequest()
        let accent = ThemeManager.shared.mainColor.hexString
        let playing = playingGameId
        let inputs = catalogInputs()
        // A failed cover decode still needs a color, so the placeholder is ready even when every game has bytes.
        let placeholder = placeholderColorHex()
        catalogQueue.async { [weak self] in
            let catalog = Self.makeCatalog(accent: accent, playingGameId: playing, inputs: inputs, placeholderHex: placeholder)
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.watchAvailable else {
                    self.catalogBusy = false
                    self.catalogPending = CatalogRequest()
                    return
                }
                if self.catalogPending.publish {
                    // Discard a stale snapshot if a card was disabled or a player just opened.
                    self.catalogPending.reconcile = self.catalogPending.reconcile || request.reconcile
                    self.catalogBusy = false
                    self.startCatalogJob()
                    return
                }
                if request.publish { self.sendCatalog(catalog) }
                if request.reconcile { self.pushCatalog(catalog) }
                self.catalogBusy = false
                if self.catalogPending.publish || self.catalogPending.reconcile {
                    self.startCatalogJob()
                }
            }
        }
    }

    private func sendCatalog(_ snapshot: WatchSyncCatalog) {
        var catalog = snapshot
        catalog.removedVMUs = removedVMUs.sorted()
        catalog.removeVMUBIOS = VMUCards.firmwareRemoved
        var pending = [String: String]()
        for id in subscriptions.values where fileExists(pendingURL(id)) {
            pending[id] = WatchSyncHash.sha256(of: pendingURL(id))
        }
        catalog.pendingVMUs = pending
        let session = WCSession.default
        guard activated, session.activationState == .activated else {
            WatchSyncLog.iOS("publish skipped activated=\(activated) state=\(session.activationState.rawValue)")
            return
        }
        do {
            var context = [WatchSyncContext.iosCatalog: WatchSyncCodec.encode(catalog)]
            if !watchCatalogRefreshID.isEmpty { context["vmuRefresh"] = watchCatalogRefreshID }
            try session.updateApplicationContext(context)
            WatchSyncLog.iOS("publish \(catalog.debugSummary)")
        } catch {
            WatchSyncLog.iOS("publish failed \(error.localizedDescription)")
            Log.debug("Watch catalog update failed: \(error.localizedDescription)")
        }
    }

    private func pushCatalog(_ catalog: WatchSyncCatalog) {
        guard activated else {
            WatchSyncLog.iOS("reconcile skipped: session is not activated")
            return
        }
        let remoteGames = Dictionary(uniqueKeysWithValues: remote.games.map { ($0.id, $0) })
        WatchSyncLog.iOS("reconcile local=\(catalog.debugSummary) remote=\(remote.debugSummary)")
        for game in catalog.games {
            pushFiles(for: game, remote: remoteGames[game.id], remotePlaying: remote.playingGameId == game.id)
        }
        for other in remote.games where other.system != "vmu" && !catalog.games.contains(where: { $0.id == other.id }) {
            sendDelete(other.id)
        }
    }

    private func catalogInputs() -> [CatalogInput] {
        var inputs: [CatalogInput] = []
        let realm = Database.realm
        for id in enabledIDs() {
            guard let game = realm.object(ofType: Game.self, forPrimaryKey: id),
                  !game.isDeleted,
                  game.getExtraBool(key: ExtraKey.playOnWatch.rawValue) == true,
                  let system = Self.systemIdentifier(game.effectiveGameType) else { continue }
            let stored = game.gameCover?.storedData()
            let cached = fetchedCovers[game.id]
            if (stored == nil || stored?.isEmpty == true) && cached == nil {
                startCoverFetch(for: game)
            }
            inputs.append(CatalogInput(id: game.id,
                                       title: game.name,
                                       system: system,
                                       romURL: game.romUrl,
                                       saveURL: game.gameSaveUrl,
                                       romExtension: game.fileExtension,
                                       storedCover: (stored?.isEmpty == false) ? stored : nil,
                                       cachedCoverJPEG: cached,
                                       biosURL: biosURL(for: system),
                                       rejectedSaveHash: defaults.string(forKey: rejectedKey(game.id)) ?? "",
                                       playing: playingGameId == game.id))
        }
        let ids = subscriptions
        if !ids.isEmpty {
            let bios = VMUCards.bios
            for (key, id) in ids.sorted(by: { $0.key < $1.key }) {
                guard let url = VMUCards.card(for: key) else { continue }
                inputs.append(CatalogInput(id: id, title: VMUCards.title(url), system: "vmu",
                                           romURL: url, saveURL: url, romExtension: "", storedCover: nil,
                                           cachedCoverJPEG: nil, biosURL: bios,
                                           rejectedSaveHash: defaults.string(forKey: rejectedKey(id)) ?? "",
                                           playing: dcSession != nil))
            }
        }
        return inputs
    }

    private func placeholderColorHex() -> String {
        if !placeholderHex.isEmpty { return placeholderHex }
        let hex = UIImage.placeHolder(preferenceSize: CGSize(width: 106, height: 106))
            .dominantBackground
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
            .hexString
        placeholderHex = hex
        return hex
    }

    private static func makeCatalog(accent: String, playingGameId: String, inputs: [CatalogInput], placeholderHex: String) -> WatchSyncCatalog {
        let games = inputs.map { input -> WatchSyncGame in
            let romHash = input.system == "vmu" ? "" : WatchSyncHash.sha256(of: input.romURL)
            let saveHash = nonempty(input.saveURL) ? WatchSyncHash.sha256(of: input.saveURL) : ""
            let cover = jpegData(stored: input.storedCover, cached: input.cachedCoverJPEG)
            let coverHash = cover.map { WatchSyncHash.sha256(of: $0) } ?? ""
            let biosHash = input.biosURL.map { WatchSyncHash.sha256(of: $0) } ?? ""
            let colorImage = cover.flatMap { UIImage(data: $0) }
            let color = colorImage?.dominantBackground
                .resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
                .hexString ?? placeholderHex
            return WatchSyncGame(id: input.id,
                                 title: input.title,
                                 system: input.system,
                                 romHash: romHash,
                                 coverHash: coverHash,
                                 saveHash: saveHash,
                                 biosHash: biosHash,
                                 dominantHex: color,
                                 romExtension: input.romExtension,
                                 saveExtension: WatchSyncSystems.saveExtension(for: input.system),
                                 rejectedSaveHash: input.rejectedSaveHash,
                                 playing: input.playing)
        }
        return WatchSyncCatalog(accentHex: accent, playingGameId: playingGameId, games: games)
    }

    /// Stored images are encoded to JPEG. A cached JPEG is already encoded. A failed decode falls through to the cache.
    private static func jpegData(stored: Data?, cached: Data?) -> Data? {
        if let stored, let image = UIImage(data: stored) {
            return image.jpegData(compressionQuality: 0.85) ?? stored
        }
        return cached
    }

    private static func nonempty(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }

    private func fileExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }

    private func coverJPEG(for game: Game) -> Data? {
        let stored = game.gameCover?.storedData()
        let cached = fetchedCovers[game.id]
        if (stored == nil || stored?.isEmpty == true) && cached == nil {
            startCoverFetch(for: game)
        }
        return Self.jpegData(stored: (stored?.isEmpty == false) ? stored : nil, cached: cached)
    }

    /// The library can show a cover from a URL without storing a local image.
    private func startCoverFetch(for game: Game) {
        guard let urlString = game.onlineCoverUrl, let url = URL(string: urlString) else { return }
        let id = game.id
        guard coverFetches.insert(id).inserted else { return }
        let title = game.name
        WatchSyncLog.iOS("cover fetch \(title)")
        KingfisherManager.shared.retrieveImage(with: url) { [weak self] result in
            let jpeg: Data?
            if case .success(let value) = result {
                jpeg = value.image.jpegData(compressionQuality: 0.85)
            } else {
                jpeg = nil
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let jpeg {
                    self.fetchedCovers[id] = jpeg
                    WatchSyncLog.iOS("cover fetched \(title) bytes=\(jpeg.count)")
                } else {
                    self.coverFetches.remove(id)
                    WatchSyncLog.iOS("cover fetch failed \(title)")
                }
                self.reconcile()
            }
        }
    }

    /// NGP, NGPC, and FDS stay off until their BIOS is imported. GB, GBC, and GBA BIOS files are optional.
    func firmwareAvailable(for gameType: GameType) -> Bool {
        guard let system = Self.systemIdentifier(gameType),
              WatchSyncSystems.requiresBIOS(system) else { return true }
        return biosURL(for: system) != nil
    }

    /// Imported copies live in Documents/BIOS and are mirrored into the libretro system folder.
    private func biosURL(for system: String) -> URL? {
        guard let name = WatchSyncSystems.biosFileName(for: system) else { return nil }
        let candidates = [
            URL(fileURLWithPath: R.Path.BIOS.appendingPathComponent(name)),
            URL(fileURLWithPath: R.Path.System.appendingPathComponent(name))
        ]
        return candidates.first(where: fileExists)
    }

    static func systemIdentifier(_ type: GameType) -> String? {
        let pairs: [(GameType, String)] = [
            (.gb, "gb"), (.gbc, "gbc"), (.gba, "gba"),
            (.snes, "snes"), (.nes, "nes"), (.fds, "fds"), (.sg1000, "sg1000"), (.ms, "ms"),
            (.md, "md"), (.gg, "gg"), (.ngp, "ngp"), (.ngpc, "ngpc")
        ]
        return pairs.first { $0.0 == type }?.1
    }

    // MARK: - Reconcile

    private func reconcile() {
        guard activated else {
            WatchSyncLog.iOS("reconcile skipped: session is not activated")
            return
        }
        recoverStuckROMTransfer()
        scheduleCatalog(publish: false, reconcile: true)
    }

    private func pushFiles(for game: WatchSyncGame, remote: WatchSyncGame?, remotePlaying: Bool) {
        if game.system == "vmu" {
            pushVMU(game, other: remote, busy: remotePlaying)
            return
        }
        let realm = Database.realm
        guard let model = realm.object(ofType: Game.self, forPrimaryKey: game.id) else {
            WatchSyncLog.iOS("push \(game.title) skipped: game is gone from the library")
            return
        }
        var notes: [String] = []
        if remote?.romHash != game.romHash, fileExists(model.romUrl) {
            notes.append("rom")
            enqueue(model.romUrl, game: game, kind: .rom, fileName: "game.\(game.romExtension)", hash: game.romHash, rom: true)
        } else {
            notes.append("rom-skip")
        }
        if remote?.coverHash != game.coverHash, let cover = coverJPEG(for: model), !game.coverHash.isEmpty {
            notes.append("cover")
            enqueueData(cover, game: game, kind: .cover, fileName: "cover.jpg", hash: game.coverHash)
        } else {
            notes.append("cover-skip")
        }
        if let bios = biosURL(for: game.system), remote?.biosHash != game.biosHash, !game.biosHash.isEmpty {
            notes.append("bios")
            enqueue(bios, game: game, kind: .bios, fileName: bios.lastPathComponent, hash: game.biosHash, rom: false)
        } else if WatchSyncSystems.biosFileName(for: game.system) != nil {
            notes.append("bios-skip")
        }
        notes.append(pushSave(game: game, model: model, remote: remote, remotePlaying: remotePlaying))
        WatchSyncLog.iOS("push \(game.title) \(notes.joined(separator: " "))")
    }

    private func pushSave(game: WatchSyncGame, model: Game, remote: WatchSyncGame?, remotePlaying: Bool) -> String {
        let localHash = game.saveHash
        let remoteHash = remote?.saveHash ?? ""
        if localHash == remoteHash {
            if !localHash.isEmpty { defaults.set(localHash, forKey: syncedKey(game.id)) }
            return "save-same"
        }
        if localHash.isEmpty { return "save-empty" }
        if playingGameId == game.id || remotePlaying || remote?.playing == true { return "save-held" }
        if localHash == remote?.rejectedSaveHash { return "save-rejected" }
        if FileManager.default.fileExists(atPath: pendingURL(game.id).path) { return "save-pending" }
        // Our copy is still the last one both sides agreed on, so the watch is the side that changed.
        let agreed = defaults.string(forKey: syncedKey(game.id)) ?? ""
        if !agreed.isEmpty, agreed == localHash, !remoteHash.isEmpty, remoteHash != localHash {
            return "save-theirs"
        }
        guard fileExists(model.gameSaveUrl) else { return "save-missing" }
        enqueue(model.gameSaveUrl, game: game, kind: .save, fileName: "game.\(game.saveExtension)", hash: localHash, rom: false)
        return "save"
    }

    private func sendDelete(_ id: String) {
        guard activated, WCSession.default.activationState == .activated else {
            WatchSyncLog.iOS("delete \(String(id.prefix(8))) skipped: session is not activated")
            return
        }
        WatchSyncLog.iOS("delete \(String(id.prefix(8)))")
        WCSession.default.transferUserInfo([
            WatchSyncUserInfo.op: WatchSyncUserInfo.delete,
            WatchSyncUserInfo.gameId: id
        ])
    }

    private func enqueue(_ url: URL, game: WatchSyncGame, kind: WatchSyncKind, fileName: String, hash: String, rom: Bool) {
        let metadata = WatchSyncMeta.dictionary(game: game, kind: kind, fileName: fileName, hash: hash)
        let bytes = WatchSyncLog.byteCount(of: url)
        if rom, outstandingHash(gameId: game.id, kind: kind) == hash {
            // A later catalog still has an empty ROM hash until the file arrives. Do not cancel the transfer.
            WatchSyncLog.iOS("skip rom \(game.title) already transferring hash=\(WatchSyncLog.shortHash(hash))")
            return
        }
        if rom && queuedROMs.contains(where: {
            ($0.1[WatchSyncMeta.gameId] as? String) == game.id && ($0.1[WatchSyncMeta.sha256] as? String) == hash
        }) {
            WatchSyncLog.iOS("skip rom \(game.title) already queued hash=\(WatchSyncLog.shortHash(hash))")
            return
        }
        if rom && romInFlight {
            queuedROMs.removeAll { ($0.1[WatchSyncMeta.gameId] as? String) == game.id }
            queuedROMs.append((url, metadata))
            WatchSyncLog.iOS("queue \(kind.rawValue) \(game.title) \(fileName) bytes=\(bytes) waiting=\(queuedROMs.count)")
            return
        }
        cancelOutstanding(gameId: game.id, kind: kind)
        if rom { romInFlight = true }
        WatchSyncLog.iOS("send \(kind.rawValue) \(game.title) \(fileName) bytes=\(bytes) hash=\(WatchSyncLog.shortHash(hash))")
        WCSession.default.transferFile(url, metadata: metadata)
    }

    private func outstandingHash(gameId: String, kind: WatchSyncKind) -> String? {
        WCSession.default.outstandingFileTransfers.first { transfer in
            let meta = transfer.file.metadata
            return meta?[WatchSyncMeta.gameId] as? String == gameId
                && meta?[WatchSyncMeta.kind] as? String == kind.rawValue
        }?.file.metadata?[WatchSyncMeta.sha256] as? String
    }

    /// A transfer cancelled before it starts can drop `didFinish` and leave the queue stuck.
    private func recoverStuckROMTransfer() {
        guard romInFlight else { return }
        let live = WCSession.default.outstandingFileTransfers.contains {
            $0.file.metadata?[WatchSyncMeta.kind] as? String == WatchSyncKind.rom.rawValue
        }
        guard !live else { return }
        WatchSyncLog.iOS("rom transfer disappeared, continuing queue")
        pumpROMQueue()
    }

    private func enqueueData(_ data: Data, game: WatchSyncGame, kind: WatchSyncKind, fileName: String, hash: String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WatchSyncOut", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let revision = game.system == "vmu" ? "-" + hash : ""
        let url = directory.appendingPathComponent("\(game.id)-\(kind.rawValue)\(revision)-\(fileName)")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            WatchSyncLog.iOS("send \(kind.rawValue) \(game.title) failed to stage \(error.localizedDescription)")
            return
        }
        enqueue(url, game: game, kind: kind, fileName: fileName, hash: hash, rom: false)
    }

    private func cancelOutstanding(gameId: String, kind: WatchSyncKind) {
        for transfer in WCSession.default.outstandingFileTransfers {
            let meta = transfer.file.metadata
            if meta?[WatchSyncMeta.gameId] as? String == gameId,
               meta?[WatchSyncMeta.kind] as? String == kind.rawValue {
                transfer.cancel()
            }
        }
    }

    private func pumpROMQueue() {
        romInFlight = false
        guard let next = queuedROMs.first else { return }
        queuedROMs.removeFirst()
        romInFlight = true
        let name = next.1[WatchSyncMeta.fileName] as? String ?? ""
        WatchSyncLog.iOS("send queued rom \(name) bytes=\(WatchSyncLog.byteCount(of: next.0)) left=\(queuedROMs.count)")
        WCSession.default.transferFile(next.0, metadata: next.1)
    }

    // MARK: - Incoming

    /// Moves the inbox file before the session delegate returns. The system deletes it after that.
    private func moveInbox(_ file: WCSessionFile) -> (URL, [String: Any])? {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: file.fileURL, to: destination)
            return (destination, file.metadata ?? [:])
        } catch {
            WatchSyncLog.iOS("inbox move failed \(error.localizedDescription)")
            return nil
        }
    }

    private func receive(url: URL, metadata: [String: Any]) {
        guard let kind = metadata[WatchSyncMeta.kind] as? String else {
            WatchSyncLog.iOS("receive missing kind bytes=\(WatchSyncLog.byteCount(of: url))")
            return
        }
        WatchSyncLog.iOS("receive \(kind) bytes=\(WatchSyncLog.byteCount(of: url)) game=\(String((metadata[WatchSyncMeta.gameId] as? String ?? "").prefix(8))) hash=\(WatchSyncLog.shortHash(metadata[WatchSyncMeta.sha256] as? String ?? ""))")
        if kind == WatchSyncKind.screenshot.rawValue {
            savePhoto(url)
            return
        }
        guard kind == WatchSyncKind.save.rawValue,
              let gameId = metadata[WatchSyncMeta.gameId] as? String,
              let hash = metadata[WatchSyncMeta.sha256] as? String else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if metadata[WatchSyncMeta.system] as? String == "vmu" || gameId.hasPrefix("card-") {
            let base = metadata["vmuBase"] as? String ?? ""
            receiveVMU(id: gameId, hash: hash, base: base, file: url)
            return
        }
        receiveSave(gameId: gameId, hash: hash, file: url)
    }

    private func receiveSave(gameId: String, hash: String, file: URL) {
        let realm = Database.realm
        guard let game = realm.object(ofType: Game.self, forPrimaryKey: gameId),
              game.getExtraBool(key: ExtraKey.playOnWatch.rawValue) == true else {
            WatchSyncLog.iOS("save \(String(gameId.prefix(8))) dropped: game is not enabled")
            try? FileManager.default.removeItem(at: file)
            return
        }
        let actual = fileExists(file) ? WatchSyncHash.sha256(of: file) : ""
        guard !hash.isEmpty, actual == hash else {
            WatchSyncLog.iOS("save \(game.name) dropped: content hash \(WatchSyncLog.shortHash(actual)) does not match \(WatchSyncLog.shortHash(hash))")
            try? FileManager.default.removeItem(at: file)
            return
        }
        if hash == defaults.string(forKey: rejectedKey(gameId)) {
            WatchSyncLog.iOS("save \(game.name) dropped: this hash was rejected")
            try? FileManager.default.removeItem(at: file)
            return
        }
        let current = fileExists(game.gameSaveUrl) ? WatchSyncHash.sha256(of: game.gameSaveUrl) : ""
        if current == hash {
            WatchSyncLog.iOS("save \(game.name) unchanged")
            defaults.set(hash, forKey: syncedKey(gameId))
            try? FileManager.default.removeItem(at: file)
            publishCatalog()
            return
        }
        if current.isEmpty {
            WatchSyncLog.iOS("save \(game.name) write empty slot")
            applySave(file, game: game, hash: hash)
            return
        }
        let pending = pendingURL(gameId)
        try? FileManager.default.removeItem(at: pending)
        do {
            try FileManager.default.moveItem(at: file, to: pending)
        } catch {
            return
        }
        defaults.set(hash, forKey: "watch.pending.\(gameId)")
        WatchSyncLog.iOS("save \(game.name) pending playing=\(playingGameId == gameId)")
        if playingGameId != gameId {
            presentPendingSave()
        }
    }

    private func presentPendingSave() {
        guard UIApplication.shared.applicationState == .active else { return }
        guard !pendingPrompt, !presentPendingVMU() else { return }
        let realm = Database.realm
        guard let gameId = enabledIDs().first(where: { FileManager.default.fileExists(atPath: pendingURL($0).path) }),
              playingGameId != gameId,
              let game = realm.object(ofType: Game.self, forPrimaryKey: gameId) else { return }
        let hash = defaults.string(forKey: "watch.pending.\(gameId)") ?? ""
        let file = pendingURL(gameId)
        pendingPrompt = true
        let rejected = rejectedKey(gameId)
        UIView.makeAlert(title: R.string.localizable.watchSaveReplaceTitle(),
                         detail: R.string.localizable.watchSaveReplaceDetail(game.name),
                         confirmTitle: R.string.localizable.confirmTitle(),
                         cancelAction: { [weak self] in
            self?.defaults.set(hash, forKey: rejected)
            try? FileManager.default.removeItem(at: file)
            self?.pendingPrompt = false
            self?.publishCatalog()
            self?.presentPendingSave()
        }, confirmAction: { [weak self] in
            self?.applySave(file, game: game, hash: hash)
            self?.pendingPrompt = false
            self?.presentPendingSave()
        })
    }

    private func applySave(_ file: URL, game: Game, hash: String) {
        let destination = game.gameSaveUrl
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: file, to: destination)
            try? FileManager.default.removeItem(at: file)
            let written = WatchSyncHash.sha256(of: destination)
            guard written == hash else {
                WatchSyncLog.iOS("save \(game.name) apply mismatch after copy")
                return
            }
            WatchSyncLog.iOS("save \(game.name) applied bytes=\(WatchSyncLog.byteCount(of: destination))")
            defaults.set(written, forKey: syncedKey(game.id))
            defaults.removeObject(forKey: rejectedKey(game.id))
            SyncManager.upload(localFilePath: destination.path)
            publishCatalog()
        } catch {
            WatchSyncLog.iOS("save \(game.name) apply failed \(error.localizedDescription)")
            Log.debug("Watch save apply failed: \(error.localizedDescription)")
        }
    }

    private func savePhoto(_ file: URL) {
        // The inbox file is renamed to a bare UUID, so path-based image loading misses the JPEG.
        defer { try? FileManager.default.removeItem(at: file) }
        guard let data = try? Data(contentsOf: file), UIImage(data: data) != nil else { return }
        PhotoSaver.save(datas: [data])
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            self.activated = activationState == .activated
#if !targetEnvironment(simulator)
            if self.activated { WalkerStore.shared.wake() }
#endif
            WatchSyncLog.iOS("activated state=\(activationState.rawValue) paired=\(session.isPaired) watchApp=\(session.isWatchAppInstalled) reachable=\(session.isReachable) error=\(error?.localizedDescription ?? "-")")
            self.updateDisplayConnection(query: true)
            if self.activated {
                self.publishCatalog()
                self.reconcile()
            }
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
#if !targetEnvironment(simulator)
        if session.isReachable { DispatchQueue.main.async { WalkerLink.shared.retry() } }
#endif
        DispatchQueue.main.async { [weak self] in self?.updateDisplayConnection(query: true) }
        WatchSyncLog.iOS("reachable=\(session.isReachable)")
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        DispatchQueue.main.async { [weak self] in
            self?.updateDisplayConnection(query: true)
            self?.refresh()
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {
        DispatchQueue.main.async { [weak self] in
            self?.activated = false
            self?.updateDisplayConnection()
        }
        WatchSyncLog.iOS("session inactive")
    }

    func sessionDidDeactivate(_ session: WCSession) {
        WatchSyncLog.iOS("session deactivated, activating again")
        session.activate()
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let raw = applicationContext[WatchSyncContext.watchCatalog] as? String,
              let catalog = WatchSyncCodec.decode(raw) else {
            WatchSyncLog.iOS("context ignored keys=\(applicationContext.keys.sorted())")
            return
        }
        WatchSyncLog.iOS("context \(catalog.debugSummary)")
        DispatchQueue.main.async {
            self.remote = catalog
            self.removedVMUs.subtract(catalog.removedVMUs ?? [])
            self.reconcile()
        }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
#if !targetEnvironment(simulator)
        if WalkerLink.shared.receive(file) { return }
#endif
        guard let moved = moveInbox(file) else { return }
        DispatchQueue.main.async {
            self.receive(url: moved.0, metadata: moved.1)
        }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
#if !targetEnvironment(simulator)
        if WalkerLink.shared.finished(fileTransfer, error: error) { return }
#endif
        let kind = fileTransfer.file.metadata?[WatchSyncMeta.kind] as? String ?? "?"
        let title = fileTransfer.file.metadata?[WatchSyncMeta.title] as? String ?? ""
        WatchSyncLog.iOS("finished \(kind) \(title) error=\(error?.localizedDescription ?? "-")")
        if fileTransfer.file.metadata?[WatchSyncMeta.system] as? String == "vmu", kind == "save",
           fileTransfer.file.fileURL.deletingLastPathComponent().lastPathComponent == "WatchSyncOut" {
            try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if kind == WatchSyncKind.rom.rawValue {
                self.pumpROMQueue()
            }
            guard let meta = fileTransfer.file.metadata, meta[WatchSyncMeta.system] as? String == "vmu",
                  let id = meta[WatchSyncMeta.gameId] as? String,
                  let hash = meta[WatchSyncMeta.sha256] as? String else { return }
            self.vmuRetries.schedule(id: id, kind: kind, hash: hash, acknowledged: { [weak self] in
                guard let self, self.subscriptions.values.contains(id) else { return true }
                let other = self.remote.games.first { $0.id == id }
                return (kind == "bios" ? other?.biosHash : other?.saveHash) == hash
            }, retry: { [weak self] in self?.refresh() })
        }
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
#if !targetEnvironment(simulator)
        _ = WalkerLink.shared.message(userInfo)
#endif
    }
}

private enum Keys {
    static let enabled = "watch.enabledGameIDs"
}
