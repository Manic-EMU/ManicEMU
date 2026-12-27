//
//  FilesSyncManager.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/9/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import CloudKit
import Network
import RealmSwift
import IceCream

struct FilesSyncProgress {
    enum Phase: String {
        case idle
        case scanning
        case syncing
        case paused
        case unavailable
    }
    
    /// Why transfers are on hold, shown in settings.
    enum BlockedReason: String {
        case quotaExceeded
        case network
        case account
        case zoneDeleted
    }
    
    var phase: Phase = .idle
    var completedCount: Int = 0
    var totalCount: Int = 0
    var bytesTransferred: Int64 = 0
    var bytesTotal: Int64 = 0
    var currentFileName: String?
    var blockedReason: BlockedReason?
    /// Some records use a newer format than this build understands.
    var needsAppUpdate = false
    
    var fraction: Float {
        if totalCount <= 0 {
            return phase == .idle ? 1 : 0
        }
        return min(1, Float(completedCount) / Float(totalCount))
    }
    
    var isBusy: Bool {
        phase == .scanning || phase == .syncing
    }
}

struct FilesSyncRepairStats {
    var uploads: Int = 0
    var downloads: Int = 0
    var deletes: Int = 0
    
    var queued: Int { uploads + downloads + deletes }
}

enum FilesSyncROMAvailability {
    case local
    case syncing
    case excluded
    case missing
}

enum FilesSyncRepairEvent {
    case alreadyRunning
    case notStarted
    case scanFinished(FilesSyncRepairStats)
    case completed(uploaded: Int, downloaded: Int, remaining: Int)
}

final class FilesSyncManager {
    static let shared = FilesSyncManager()
    
    private let engine = FilesSyncEngine()
    private let watchers = FilesSyncWatchers()
    private var startPlayToken: Any?
    private var stopPlayToken: Any?
    private var accountToken: Any?
    private var pushToken: Any?
    private var pathMonitor: NWPathMonitor?
    private var networkSatisfied: Bool?
    private var intentToken: NotificationToken?
    private var vitaToken: NotificationToken?
    private let intentQueue = DispatchQueue(label: "com.aoshuang.manicemu.files-sync-intent", qos: .utility)
    
    private(set) var progress = FilesSyncProgress()

    // An idle queue only describes local work, not the availability of iCloud.
    var displayProgress: FilesSyncProgress {
        var value = progress
        guard value.phase != .unavailable, case nil = value.blockedReason else { return value }
        if networkSatisfied == false {
            value.phase = .paused
            value.blockedReason = .network
        } else if value.phase == .idle, hasDownloadTask {
            value.phase = .syncing
        }
        return value
    }
    
    var hasDownloadTask: Bool { engine.hasDownloadTask }
    
    var syncState: SyncManager.SyncState {
        switch progress.phase {
        case .idle, .paused:
            return .idle
        case .scanning, .syncing:
            return .syncing
        case .unavailable:
            return .undefine
        }
    }
    
    private init() {
        // `progress` feeds `syncState`, which the UI reads on the main thread, so keep the
        // assignment there instead of writing it from the engine's worker threads.
        engine.onProgress = { [weak self] progress in
            DispatchQueue.main.async { self?.progress = progress }
        }
        watchers.onCloudInventory = { [weak self] inventory in
            self?.engine.applyLegacyInventory(inventory)
        }
        engine.onZoneDeleted = { [weak self] in
            self?.presentZoneDeletedPrompt()
        }
    }
    
    func start() {
#if SIDE_LOAD
        return
#else
        guard Settings.iCloudSyncEnableValue else {
            Log.debug("[iCloud Sync] Manager.start skipped (disabled) main=\(Thread.isMainThread)")
            return
        }
        Log.debug("[iCloud Sync] Manager.start main=\(Thread.isMainThread) legacyDrive=\(FilesSyncLegacyDrive.isActive)")
        observeLifecycleIfNeeded()
        engine.start()
        observeVitaTitles()
        startPathMonitor()
        // Read-only bridge for data older versions still keep in iCloud Drive (iOS only).
        if FilesSyncLegacyDrive.isActive {
            watchers.start()
            observeIntentRecords()
        }
#endif
    }
    
    func stop() {
        Log.debug("[iCloud Sync] Manager.stop main=\(Thread.isMainThread)")
        stopPathMonitor()
        watchers.stop()
        engine.stop()
        intentToken = nil
        vitaToken = nil
        progress = FilesSyncProgress()
        NotificationCenter.default.post(name: R.NotificationName.iCloudDriveSyncChange, object: progress)
    }
    
    func noteLocalChange(at url: URL) {
#if SIDE_LOAD
        return
#else
        guard Settings.iCloudSyncEnableValue else {
            Log.debug("[iCloud Sync] noteLocalChange skipped (disabled): \(url.path)")
            return
        }
        Log.debug("[iCloud Sync] Manager.noteLocalChange \(url.path)")
        engine.noteLocalChange(at: url)
#endif
    }
    
    func noteLocalChange(path: String) {
        noteLocalChange(at: URL(fileURLWithPath: path))
    }
    
    func noteLocalRemoval(at url: URL) {
#if SIDE_LOAD
        return
#else
        guard Settings.iCloudSyncEnableValue else { return }
        engine.noteLocalRemoval(at: url)
#endif
    }
    
    func noteLocalRemoval(path: String) {
        noteLocalRemoval(at: URL(fileURLWithPath: path))
    }
    
    /// Drop cloud copies when the user deletes a game, even if ROM sync is off
    /// and the cloud file was kept.
    func noteGameROMRemoval(for game: Game) {
#if SIDE_LOAD
        return
#else
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        let urls = game.iCloudROMFileURLs
        Log.debug("[iCloud Sync] noteGameROMRemoval game=\(game.name) count=\(urls.count)")
        for url in urls {
            noteLocalRemoval(at: url)
        }
#endif
    }

    func noteFolderRemoval(_ roots: [URL]) {
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        engine.abortUploads(at: roots)
        engine.noteROMExclusionChanged()
        for root in roots { noteLocalRemoval(at: root) }
    }
    
    func romAvailability(for game: Game) -> FilesSyncROMAvailability {
        if game.isRomExtsts {
            return .local
        }
#if SIDE_LOAD
        return .missing
#else
        if !Settings.iCloudSyncEnableValue {
            return .missing
        }
        // The per-game switch only stops background transfer. A kept CloudKit copy is still pullable.
        for url in game.iCloudROMFileURLs {
            guard let relative = FilesSyncPolicy.documentsRelativePath(from: url) else { continue }
            if game.gameType != .psv && !game.isFolderROM && FileManager.default.fileExists(atPath: url.path) { continue }
            if engine.hasCloudCopy(relativePath: relative, isDirectory: true) {
                return .syncing
            }
        }
        return .missing
#endif
    }
    
    func ensureROM(for game: Game, completion: ((Error?) -> Void)? = nil) {
        if let title = PSVTitle(game: game) {
            let gameID = game.id
            let allowCloud = FilesSyncPolicy.isDriveSyncAvailable
            Task.detached(priority: .userInitiated) {
                do {
                    var fetched = false
                    defer { if fetched { FilesSyncIndex.save() } }
                    if allowCloud {
                        // Fill missing firmware and saves separately. Never replace local progress on launch.
                        let roots = PSVTitle.firmware + [title.save] + (title.hash == nil ? title.content : [])
                        for root in roots where self.engine.hasCloudCopy(relativePath: root, isDirectory: true) {
                            if let error = await self.engine.ensureLocal(at: PSVTitle.directory(root), ignoringROMSyncSwitch: true) {
                                throw error
                            }
                        }
                    }
                    try await title.prepare { url, hash in
                        guard allowCloud else { throw FolderROM.Failure.invalid }
                        try await self.engine.fetchFolderFile(url, sha256: hash) { path in
                            guard let current = Database.realm.object(ofType: Game.self, forPrimaryKey: gameID),
                                  title.matches(current) else { return false }
                            return title.roots.contains { path.hasPrefix($0 + "/") }
                        }
                        fetched = true
                    }
                    await MainActor.run { completion?(nil) }
                } catch {
                    await MainActor.run { completion?(error) }
                }
            }
            return
        }
        if let folder = game.folderROM {
#if os(tvOS)
            let allowCloud = TVStorage.shared.currentMode?.isTransfer != true && FilesSyncPolicy.isDriveSyncAvailable
#else
            let allowCloud = FilesSyncPolicy.isDriveSyncAvailable
#endif
            Task.detached(priority: .userInitiated) {
                var fetched = false
                defer { if fetched { FilesSyncIndex.save() } }
                do {
                    try await folder.prepare { url, hash in
                        guard allowCloud else { throw FolderROM.Failure.invalid }
                        try await self.engine.fetchFolderFile(url, sha256: hash) {
                            FilesSyncPolicy.ownsFolderFile($0, folder: folder)
                        }
                        fetched = true
                    }
                    await MainActor.run { completion?(nil) }
                } catch {
                    await MainActor.run { completion?(error) }
                }
            }
            return
        }
#if SIDE_LOAD
        completion?(NSError(domain: "FilesSync", code: 1, userInfo: [NSLocalizedDescriptionKey: "ROM sync disabled"]))
        return
#else
        let urls = game.iCloudROMFileURLs
        Log.debug("[iCloud Sync] ensureROM game=\(game.name) urls=\(urls.map(\.lastPathComponent).joined(separator: ","))")
        Task.detached {
            var lastError: Error?
            for url in urls {
                if FileManager.default.fileExists(atPath: url.path) {
                    Log.debug("[iCloud Sync] ensureROM already local: \(url.lastPathComponent)")
                    continue
                }
                if let error = await self.engine.ensureLocal(at: url, ignoringROMSyncSwitch: true) {
                    lastError = error
                }
            }
            let errorToReport = lastError
            await MainActor.run {
                completion?(errorToReport)
            }
        }
#endif
    }
    
    func ensureLocal(at url: URL, completion: ((Error?) -> Void)? = nil) {
#if SIDE_LOAD
        completion?(nil)
        return
#else
        Task.detached {
            let error = await self.engine.ensureLocal(at: url)
            await MainActor.run {
                completion?(error)
            }
        }
#endif
    }
    
    func cloudFileExists(localFilePath: String, completion: ((Bool) -> Void)? = nil) {
#if !SIDE_LOAD
        guard let relative = FilesSyncPolicy.documentsRelativePath(from: localFilePath) else {
            completion?(false)
            return
        }
        Task.detached {
            let exists = await self.engine.cloudFileExists(relativePath: relative)
            await MainActor.run {
                completion?(exists)
            }
        }
#else
        completion?(false)
#endif
    }
    
    func reconcile() {
#if SIDE_LOAD
        return
#else
        guard Settings.iCloudSyncEnableValue else { return }
        Log.debug("[iCloud Sync] Manager.reconcile requested")
        engine.requestReconcile(full: false)
#endif
    }
    
    func repair(_ handler: @escaping (FilesSyncRepairEvent) -> Void) -> Bool {
#if SIDE_LOAD
        DispatchQueue.main.async { handler(.notStarted) }
        return false
#else
        guard Settings.iCloudSyncEnableValue else {
            Log.debug("[iCloud Sync] Manager.repair skipped (disabled)")
            DispatchQueue.main.async { handler(.notStarted) }
            return false
        }
        Log.debug("[iCloud Sync] Manager.repair requested")
        return engine.requestRepair(handler)
#endif
    }
    
    /// ROM sync was just turned off. In-flight uploads of those ROMs stop now; the keep-or-remove
    /// prompt only applies to copies that had already finished uploading.
    func noteROMSyncTurnedOff(for games: [Game]) {
#if SIDE_LOAD
        return
#else
        guard FilesSyncPolicy.isDriveSyncAvailable, !games.isEmpty else { return }
        engine.abortUploads(at: games.flatMap(\.iCloudROMFileURLs))
        engine.noteROMExclusionChanged()
#endif
    }
    
    func excludeCloudROMs(for games: [Game]) {
#if SIDE_LOAD
        return
#else
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        var urls: [URL] = []
        for game in games {
            urls.append(contentsOf: game.iCloudROMFileURLs)
        }
        if games.contains(where: { $0.gameType == .psv }) {
            let retained = Database.realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == .psv }
                .filter { FilesSyncPolicy.shouldSyncROM($0) }.flatMap { $0.iCloudROMFileURLs }
            let keep = Set(retained.map(\.path))
            urls.removeAll { keep.contains($0.path) }
        }
        engine.excludeCloudCopies(urls: urls)
#endif
    }
    
    /// The user changed the Wi-Fi-only switch or the ROM size ceiling.
    func handleROMTransferLimitsChange() {
#if SIDE_LOAD
        return
#else
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        engine.handleROMLimitsChange()
#endif
    }
    
    /// Upload or evict cloud copies after the user assigns or changes GameType.
    func applyROMSyncAfterGameTypeChange(for games: [Game]) {
#if SIDE_LOAD
        return
#else
        guard FilesSyncPolicy.isDriveSyncAvailable, !games.isEmpty else { return }
        var evict: [Game] = []
        for game in games {
            if FilesSyncPolicy.shouldSyncROM(game) {
                uploadROMFiles(for: game)
            } else {
                evict.append(game)
            }
        }
        if !evict.isEmpty {
            excludeCloudROMs(for: evict)
        }
#endif
    }
    
    func psvInstalled(_ title: PSVTitle, removed: [URL]) {
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        engine.abortUploads(at: title.urls)
        engine.noteROMExclusionChanged()
        for url in removed { noteLocalRemoval(at: url) }
        engine.noteVitaInstall(title)
    }

    /// The file zone and the game record can arrive in either order.
    private func observeVitaTitles() {
        guard vitaToken == nil else { return }
        var previous = [String: PSVTitle]()
        var enabled = Set<String>()
        vitaToken = Database.realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == .psv }
            .observe(on: intentQueue) { [weak self] change in
                guard let self else { return }
                switch change {
                case .initial(let games), .update(let games, _, _, _):
                    var current = [String: PSVTitle]()
                    var active = Set<String>()
                    for game in games {
                        current[game.id] = PSVTitle(game: game)
                        if FilesSyncPolicy.shouldSyncROM(game) { active.insert(game.id) }
                    }
                    guard previous != current || enabled != active else { return }
                    previous = current
                    enabled = active
                    self.engine.noteROMExclusionChanged()
                    self.engine.requestVitaReconcile()
                case .error(let error):
                    Log.error("PSV sync observer failed: \(error)")
                }
            }
    }

    func folderROMChanged(_ game: Game, previous: FolderROM?, roles: [FolderROM.Role]) {
        guard FilesSyncPolicy.isDriveSyncAvailable, let folder = game.folderROM else { return }
        let limits = FilesSyncPolicy.romTransferLimits()
        let wasBlocked = previous.map { limits.exceedsSize($0.size) } ?? false
        let blocked = limits.exceedsSize(folder.size)
        engine.abortUploads(at: blocked ? [folder.root] : roles.map { folder.directory($0) })
        engine.noteROMExclusionChanged()
        guard FilesSyncPolicy.shouldSyncROM(game) else { return }
        if wasBlocked && !blocked {
            uploadROMFiles(for: game)
        } else {
            for role in roles where folder.part(role) != nil { noteLocalChange(at: folder.directory(role)) }
        }
    }

    func uploadROMFiles(for game: Game, extraFiles: [URL] = []) {
#if SIDE_LOAD
        return
#else
        guard FilesSyncPolicy.isDriveSyncAvailable else {
            Log.debug("[iCloud Sync] uploadROMFiles skipped (iCloud unavailable): \(game.name)")
            return
        }
        guard FilesSyncPolicy.shouldSyncROM(game) else {
            Log.debug("[iCloud Sync] uploadROMFiles skipped (ROM sync disabled): \(game.name)")
            return
        }
        var urls = game.iCloudROMFileURLs
        urls.append(contentsOf: extraFiles)
        Log.debug("[iCloud Sync] uploadROMFiles game=\(game.name) count=\(Set(urls).count) files=\(Set(urls).map(\.lastPathComponent).joined(separator: ","))")
        for url in Set(urls) {
            noteLocalChange(at: url)
        }
#endif
    }
    
    func handleDidBecomeActive() {
#if !SIDE_LOAD
        Log.debug("[iCloud Sync] Manager.handleDidBecomeActive main=\(Thread.isMainThread)")
        engine.handleDidBecomeActive()
#endif
    }
    
    func handleAccountChange() {
#if !SIDE_LOAD
        Log.debug("[iCloud Sync] Manager.handleAccountChange enabled=\(Settings.iCloudSyncEnableValue)")
        engine.resetForAccountChange()
        stop()
        if Settings.iCloudSyncEnableValue {
            start()
        }
#endif
    }
    
    // MARK: - Legacy iCloud Drive
    
    /// Legacy Drive files that have not been imported into CloudKit yet.
    var legacyPendingCount: Int { engine.legacyPendingCount }
    
    /// Deletes the iCloud Drive `Documents` copy left by versions before 2.1.0 and turns the
    /// read-only bridge off on this device. Completion runs on the main thread.
    func deleteLegacyDrive(completion: @escaping (Error?) -> Void) {
#if !SIDE_LOAD
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FilesSyncLegacyDrive.deleteDocuments()
                DispatchQueue.main.async {
                    self.watchers.stop()
                    self.intentToken = nil
                    self.engine.retireLegacyDrive()
                    // The freed space may be what CloudKit uploads were waiting for.
                    self.engine.releaseQuotaHold()
                    completion(nil)
                }
            } catch {
                Log.debug("[iCloud Sync] legacy Drive delete failed: \(error)")
                DispatchQueue.main.async { completion(error) }
            }
        }
#else
        DispatchQueue.main.async { completion(nil) }
#endif
    }
    
    // MARK: - Zone deleted
    
    /// The user removed the app's iCloud data. Ask instead of silently uploading everything again.
    func presentZoneDeletedPrompt() {
        UIView.makeAlert(title: R.string.localizable.iCloudSyncZoneDeletedTitle(),
                         detail: R.string.localizable.iCloudSyncZoneDeletedDetail(),
                         cancelTitle: R.string.localizable.iCloudSyncZoneDeletedTurnOff(),
                         confirmTitle: R.string.localizable.iCloudSyncZoneDeletedReupload(),
                         cancelAction: {
            Settings.defalut.iCloudSyncEnable = false
        }, confirmAction: { [weak self] in
            self?.restoreAfterZoneDeletion()
        })
    }
    
    /// Starts over against a fresh zone: this device's files become the new cloud copy.
    private func restoreAfterZoneDeletion() {
        Log.debug("[iCloud Sync] re-uploading into a recreated zone")
        stop()
        engine.resetForAccountChange()
        start()
    }
    
    private func observeLifecycleIfNeeded() {
        if startPlayToken == nil {
            startPlayToken = NotificationCenter.default.addObserver(forName: R.NotificationName.StartPlayGame, object: nil, queue: .main) { [weak self] _ in
                self?.engine.setPausedForGameplay(true)
            }
        }
        if stopPlayToken == nil {
            stopPlayToken = NotificationCenter.default.addObserver(forName: R.NotificationName.StopPlayGame, object: nil, queue: .main) { [weak self] _ in
                self?.engine.setPausedForGameplay(false)
            }
        }
        if accountToken == nil {
            accountToken = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
                self?.handleAccountChange()
            }
        }
        if pushToken == nil {
            // IceCream's database subscription fires for every zone, including ManicFilesZone.
            pushToken = NotificationCenter.default.addObserver(forName: Notifications.cloudKitDataDidChangeRemotely.name, object: nil, queue: nil) { [weak self] _ in
                self?.engine.requestCloudFetch(reason: "push")
            }
        }
    }
    
    private func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor, self.pathMonitor === monitor else { return }
            let satisfied = path.status == .satisfied
            let changed = self.networkSatisfied != satisfied
            self.networkSatisfied = satisfied
            if changed {
                NotificationCenter.default.post(name: R.NotificationName.iCloudDriveSyncChange, object: self.displayProgress)
            }
            // Hotspots report as Wi-Fi but bill like cellular, so trust the system's own
            // expensive/constrained flags rather than the interface type.
            self.engine.updateNetworkMetering(unmetered: satisfied && !path.isExpensive && !path.isConstrained)
            if satisfied && changed {
                Log.debug("[iCloud Sync] network became satisfied expensive=\(path.isExpensive) constrained=\(path.isConstrained)")
                self.engine.handleNetworkSatisfied()
            } else if !satisfied {
                Log.debug("[iCloud Sync] network unsatisfied")
            }
        }
        monitor.start(queue: .main)
        Log.debug("[iCloud Sync] network path monitor started")
    }
    
    private func stopPathMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
        networkSatisfied = nil
        Log.debug("[iCloud Sync] network path monitor stopped")
    }
    
    /// Delete intents older versions keep writing; the bridge applies them locally.
    private func observeIntentRecords() {
#if SIDE_LOAD
        return
#else
        intentToken = Database.realm.objects(FilesSyncRecord.self).where { !$0.isDeleted }.observe(on: intentQueue) { [weak self] changes in
            guard let self else { return }
            switch changes {
            case .initial:
                break
            case .update(let collection, _, let insertions, let modifications):
                var paths: [String] = []
                paths.reserveCapacity(insertions.count + modifications.count)
                for index in insertions + modifications where index < collection.count {
                    paths.append(collection[index].path)
                }
                self.engine.handleLegacyIntentPaths(paths)
            case .error(let error):
                Log.debug("[iCloud Sync] intent observe error: \(error)")
            }
        }
#endif
    }
}
