//
//  FilesSyncEngine.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/9/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import CloudKit
#if canImport(UIKit)
import UIKit
#endif

enum FilesSyncOpKind: String, Codable {
    case upload
    case download
    case deleteCloud
    case deleteLocal
    /// Copies a legacy iCloud Drive file into Documents; a normal upload follows (iOS only).
    case legacyImport
}

struct FilesSyncOp: Codable {
    enum CodingKeys: String, CodingKey {
        case relativePath, kind, tombstoneReason, isDirectory, isConflict, retries, token
    }
    
    var relativePath: String
    var kind: FilesSyncOpKind
    var tombstoneReason: FilesSyncTombstone.Reason?
    var isDirectory: Bool
    var isConflict: Bool
    var retries: Int
    /// Unique id so drain completion cannot drop a newer op for the same path.
    var token: Int
    /// Payload size known at enqueue time, used for the ROM size limit. Not persisted:
    /// a restored op re-reads the size instead.
    var payloadBytes: Int64
    
    init(relativePath: String,
         kind: FilesSyncOpKind,
         tombstoneReason: FilesSyncTombstone.Reason?,
         isDirectory: Bool = false,
         isConflict: Bool = false,
         retries: Int = 0,
         token: Int = 0,
         payloadBytes: Int64 = 0) {
        self.relativePath = relativePath
        self.kind = kind
        self.tombstoneReason = tombstoneReason
        self.isDirectory = isDirectory
        self.isConflict = isConflict
        self.retries = retries
        self.token = token
        self.payloadBytes = payloadBytes
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        kind = try container.decode(FilesSyncOpKind.self, forKey: .kind)
        tombstoneReason = try container.decodeIfPresent(FilesSyncTombstone.Reason.self, forKey: .tombstoneReason)
        isDirectory = try container.decodeIfPresent(Bool.self, forKey: .isDirectory) ?? false
        isConflict = try container.decodeIfPresent(Bool.self, forKey: .isConflict) ?? false
        retries = try container.decodeIfPresent(Int.self, forKey: .retries) ?? 0
        token = try container.decodeIfPresent(Int.self, forKey: .token) ?? 0
        payloadBytes = 0
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(relativePath, forKey: .relativePath)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(tombstoneReason, forKey: .tombstoneReason)
        try container.encode(isDirectory, forKey: .isDirectory)
        try container.encode(isConflict, forKey: .isConflict)
        try container.encode(retries, forKey: .retries)
        try container.encode(token, forKey: .token)
    }
}

private enum FilesSyncDecideAction {
    case skip
    case upload
    case download
    case deleteCloud
    case deleteLocal
}

/// One unit of drain work. Small uploads and tombstones share a CloudKit operation.
private enum FilesSyncDrainUnit {
    case single(FilesSyncOp)
    case uploads([FilesSyncOp])
    case tombstones([FilesSyncOp])
    
    var ops: [FilesSyncOp] {
        switch self {
        case .single(let op): return [op]
        case .uploads(let ops), .tombstones(let ops): return ops
        }
    }
    
    func replacing(_ ops: [FilesSyncOp]) -> FilesSyncDrainUnit {
        switch self {
        case .single: return .single(ops[0])
        case .uploads: return .uploads(ops)
        case .tombstones: return .tombstones(ops)
        }
    }
}

private enum FilesSyncUploadPreparation {
    case ready(FilesSyncCloudTransfer.UploadRequest, previous: FilesSyncCloudEntry?)
    /// Nothing to send: the file vanished or the cloud already has this content.
    case done
    case failed(Error)
}

private enum FilesSyncLegacyVerdict {
    /// This device or CloudKit already has the Drive content, or something newer.
    case imported
    case queued
    /// Needs importing but ROM sync is off for it.
    case held
}

#if canImport(UIKit)
/// Keeps a drain alive for a short while after the app leaves the foreground.
private final class FilesSyncBackgroundTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    
    func begin() {
        DispatchQueue.main.async {
            guard self.identifier == .invalid else { return }
            self.identifier = UIApplication.shared.beginBackgroundTask(withName: "FilesSync") { [weak self] in
                self?.endNow()
            }
        }
    }
    
    func end() {
        DispatchQueue.main.async { self.endNow() }
    }
    
    /// Main thread only.
    private func endNow() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
#endif

/// Documents sync against the `ManicFile` CloudKit zone. Decisions compare three replicas:
/// the local file, the cloud mirror and this device's ledger of what it last synced.
final class FilesSyncEngine {
    private let io = FilesSyncIO()
    private let cloudStore: FilesSyncCloudStore
    private let transfer: FilesSyncCloudTransfer
    private let lock = NSLock()
    private var pending: [String: FilesSyncOp] = [:]
    private var deferred: [String: FilesSyncOp] = [:]
    private var inFlight: [String: FilesSyncOp] = [:]
    private var drainTask: Task<Void, Never>?
    private var workTail = Task<Void, Never> {}
    private var drainGeneration = 0
    private var workGeneration = 0
    private var nextOpToken = 0
    private let maxConcurrent = 3
    private let maxRetries = 5
    private var pausedForGameplay = false
    private var started = false
    /// The mirror reflects the server at least once this session (or a stale mirror is accepted offline).
    private var cloudReady = false
    /// No upload may run before this: the first zone fetch lets hash dedupe see what other
    /// upgraded devices already sent.
    private var bootstrapped = false
    /// The user deleted the app's iCloud data. Everything stops until they choose what to do.
    private var zoneDeleted = false
    private var uploadsHeldForQuota = false
    private var fetchScheduled = false
    /// Guarded by `lock`: mutated from the work chain and from `ensureLocal`, which runs
    /// outside it.
    private var romExclusion = FilesSyncROMExclusion()
    /// Bumped when ROM sync is turned off, before the snapshot is rebuilt. Uploads cancelled
    /// in that window stay cancelled until `refreshROMExclusion` catches up.
    private var exclusionRevision = 0
    private var exclusionRevisionApplied = 0
    /// Default matches Settings: 1 GB, not unlimited. A 0 here would let a huge ROM
    /// slip into the queue before the first Realm snapshot.
    private var romLimits = FilesSyncROMTransferLimits(wifiOnly: false, sizeLimit: FilesSyncPolicy.defaultROMSizeLimit)
    /// Cellular and hotspot count as metered. Only ROM transfers care.
    private var networkUnmetered = true
    private var pendingLocalNotes: [URL] = []
    private var pendingLocalRemovals: [URL] = []
    /// Latest legacy Drive listing (iOS bridge). Nil until the first inventory arrives.
    private var legacyInventory: [String: FilesSyncFingerprint]?
    private var pendingLegacyInventory: FilesSyncCloudInventory?
    /// Drive files not yet imported into CloudKit.
    private var legacyPending = Set<String>()
    private var repairInFlight = false
    private var lastProgressPostedAt: TimeInterval = 0
    private var persistWorkItem: DispatchWorkItem?
    private let persistQueue = DispatchQueue(label: "com.aoshuang.manicemu.files-sync-persist", qos: .utility)
    #if canImport(UIKit)
    private let backgroundTask = FilesSyncBackgroundTask()
    #endif
    
    private static let tombstoneBatchSize = 200
    private static let uploadBatchCount = 50
    private static let uploadBatchBytes: Int64 = 32 * 1024 * 1024
    /// Larger files go alone so one slow asset does not hold up a whole batch.
    private static let uploadBatchFileLimit: Int64 = 8 * 1024 * 1024
    /// Ready ops looked at per drain round; enough to fill every concurrent unit.
    private static let unitScanLimit = 400
    private static let tombstoneRetention: TimeInterval = 90 * 24 * 60 * 60
    /// Leaves room for another device that is still sending parts before its main record.
    private static let orphanPartAge: TimeInterval = 24 * 60 * 60
    private static let ensureLocalCloudWait: TimeInterval = 15
    
    var onProgress: ((FilesSyncProgress) -> Void)?
    /// Called on the main thread once the zone turns out to be deleted by the user.
    var onZoneDeleted: (() -> Void)?
    
    private var _progress = FilesSyncProgress()
    
    init() {
        let store = FilesSyncCloudStore()
        cloudStore = store
        transfer = FilesSyncCloudTransfer(store: store)
    }
    
    var progress: FilesSyncProgress {
        withLock { _progress }
    }
    
    var hasDownloadTask: Bool {
        withLock {
            pending.values.contains(where: { $0.kind == .download })
                || inFlight.values.contains(where: { $0.kind == .download })
        }
    }
    
    /// Legacy Drive files that have not reached CloudKit yet.
    var legacyPendingCount: Int {
        withLock { legacyPending.count }
    }
    
    private var isStarted: Bool {
        withLock { started }
    }
    
    private var isBootstrapped: Bool {
        withLock { started && bootstrapped }
    }
    
    func start() {
#if SIDE_LOAD
        return
#else
        let alreadyStarted = withLock { () -> Bool in
            if started { return true }
            started = true
            return false
        }
        if alreadyStarted {
            Log.debug("[iCloud Sync] start ignored (already started) main=\(Thread.isMainThread)")
            return
        }
        Log.debug("[iCloud Sync] start queued main=\(Thread.isMainThread)")
        enqueueWork("bootstrap") { [weak self] in
            await self?.bootstrap()
        }
#endif
    }
    
    func stop() {
        Log.debug("[iCloud Sync] stop main=\(Thread.isMainThread) \(queueSummary())")
        // A debounced write must not land after the snapshot below and blank it out.
        cancelScheduledPersist()
        let snapshot: [String: FilesSyncOp] = withLock {
            started = false
            cloudReady = false
            bootstrapped = false
            zoneDeleted = false
            fetchScheduled = false
            drainGeneration += 1
            workGeneration += 1
            workTail = Task {}
            drainTask = nil
            var all = deferred
            for (path, op) in pending {
                all[path] = op
            }
            pending.removeAll()
            deferred.removeAll()
            inFlight.removeAll()
            pendingLocalNotes.removeAll()
            pendingLocalRemovals.removeAll()
            legacyInventory = nil
            pendingLegacyInventory = nil
            legacyPending.removeAll()
            repairInFlight = false
            return all
        }
        FilesSyncIndex.savePending(snapshot)
        FilesSyncCloudMirror.save()
        #if canImport(UIKit)
        backgroundTask.end()
        #endif
        publish {
            $0 = FilesSyncProgress()
            $0.phase = .idle
        }
    }
    
    /// Drops the ledger, the cloud mirror and in-memory queues. Used after an iCloud account
    /// switch and before re-uploading into a recreated zone.
    func resetForAccountChange() {
        Log.debug("[iCloud Sync] reset ledger and cloud mirror")
        io.resetSession()
        FilesSyncIndex.reset()
        FilesSyncCloudMirror.reset()
        FilesSyncCloudStore.forgetZone()
        withLock {
            pending.removeAll()
            deferred.removeAll()
            inFlight.removeAll()
            pendingLocalNotes.removeAll()
            pendingLocalRemovals.removeAll()
            legacyInventory = nil
            pendingLegacyInventory = nil
            legacyPending.removeAll()
            cloudReady = false
            bootstrapped = false
            uploadsHeldForQuota = false
            nextOpToken = 0
            repairInFlight = false
        }
    }
    
    func setPausedForGameplay(_ paused: Bool) {
        Log.debug("[iCloud Sync] gameplay pause=\(paused) \(queueSummary())")
        withLock { pausedForGameplay = paused }
        if paused {
            publish { $0.phase = .paused }
        } else {
            enqueueWork("resumeAfterGameplay") { [weak self] in
                self?.flushDeferredOps(reason: "resumeAfterGameplay")
                await self?.reconcile(full: false, saveRootsOnly: true)
            }
        }
    }
    
    func handleDidBecomeActive() {
        guard isStarted else {
            Log.debug("[iCloud Sync] didBecomeActive ignored (not started)")
            return
        }
        if withLock({ pausedForGameplay }) {
            Log.debug("[iCloud Sync] didBecomeActive ignored (gameplay paused)")
            return
        }
        Log.debug("[iCloud Sync] didBecomeActive queued \(queueSummary())")
        enqueueWork("didBecomeActive") { [weak self] in
            guard let self else { return }
            // Space may have been freed while we were away; the next upload re-checks.
            self.clearQuotaHold()
            self.flushDeferredOps(reason: "foreground")
            // Pushes can be missed, so the foreground is the fetch backstop.
            await self.bringCloudOnline(reason: "foreground")
            await self.reconcile(full: false, saveRootsOnly: true)
        }
    }
    
    func handleNetworkSatisfied() {
        guard isStarted else {
            Log.debug("[iCloud Sync] network satisfied ignored (not started)")
            return
        }
        if withLock({ pausedForGameplay }) {
            Log.debug("[iCloud Sync] network satisfied ignored (gameplay paused)")
            return
        }
        Log.debug("[iCloud Sync] network satisfied queued \(queueSummary())")
        enqueueWork("networkSatisfied") { [weak self] in
            guard let self else { return }
            self.clearBlocked([.network])
            self.flushDeferredOps(reason: "network")
            await self.bringCloudOnline(reason: "network")
            self.pump()
        }
    }
    
    /// Zone changed remotely (push) or a transfer found the mirror stale. Coalesced so a
    /// burst of pushes costs one fetch.
    func requestCloudFetch(reason: String) {
        let schedule = withLock { () -> Bool in
            guard started, !zoneDeleted, !fetchScheduled else { return false }
            fetchScheduled = true
            return true
        }
        guard schedule else { return }
        Log.debug("[iCloud Sync] cloud fetch queued (\(reason))")
        enqueueWork("cloudFetch \(reason)") { [weak self] in
            guard let self else { return }
            self.withLock { self.fetchScheduled = false }
            await self.bringCloudOnline(reason: reason)
        }
    }
    
    /// Called after the legacy Drive copy is gone or the user freed iCloud space.
    func releaseQuotaHold() {
        guard isStarted else { return }
        enqueueWork("releaseQuota") { [weak self] in
            guard let self else { return }
            self.clearQuotaHold()
            self.flushDeferredOps(reason: "quota")
            self.pump()
        }
    }
    
    @discardableResult
    func requestRepair(_ handler: @escaping (FilesSyncRepairEvent) -> Void) -> Bool {
        guard isStarted else {
            Log.debug("[iCloud Sync] repair ignored (not started)")
            DispatchQueue.main.async { handler(.notStarted) }
            return false
        }
        let accepted = withLock { () -> Bool in
            if repairInFlight { return false }
            repairInFlight = true
            return true
        }
        guard accepted else {
            Log.debug("[iCloud Sync] repair ignored (already running)")
            DispatchQueue.main.async { handler(.alreadyRunning) }
            return false
        }
        Log.debug("[iCloud Sync] repair queued \(queueSummary())")
        enqueueWork("repair") { [weak self] in
            guard let self else { return }
            defer { self.withLock { self.repairInFlight = false } }
            guard self.isStarted else {
                DispatchQueue.main.async { handler(.notStarted) }
                return
            }
            self.clearQuotaHold()
            self.flushDeferredOps(reason: "repair")
            // Rebuild the mirror from scratch so a corrupted local copy cannot hide records.
            await self.bringCloudOnline(reason: "repair", fromScratch: true)
            guard self.isBootstrapped else {
                DispatchQueue.main.async { handler(.notStarted) }
                return
            }
            let stats = await self.reconcile(full: true)
            Log.debug("[iCloud Sync] repair scan uploads=\(stats.uploads) downloads=\(stats.downloads) deletes=\(stats.deletes)")
            DispatchQueue.main.async { handler(.scanFinished(stats)) }
            if stats.queued > 0 {
                await self.waitUntilIdle()
            }
            let remaining = self.withLock { self.deferred.count }
            Log.debug("[iCloud Sync] repair completed remaining=\(remaining)")
            DispatchQueue.main.async {
                handler(.completed(uploaded: stats.uploads, downloaded: stats.downloads, remaining: remaining))
            }
        }
        return true
    }
    
    func requestReconcile(full: Bool) {
        guard isStarted else {
            Log.debug("[iCloud Sync] reconcile ignored (not started)")
            return
        }
        enqueueWork("reconcile full=\(full)") { [weak self] in
            await self?.reconcile(full: full)
        }
    }
    
    /// Explicit imports may replace an older cloud version even with identical timestamps.
    func noteVitaInstall(_ title: PSVTitle) {
        enqueueWork("vitaInstall") { [weak self] in
            guard let self, self.isBootstrapped else { return }
            self.refreshROMExclusion()
            let paths = self.withLock { self.romExclusion.vitaHashes }
            guard paths[title.manifest] == title.hash else { return }
            for (path, hash) in paths where title.roots.contains(where: { path.hasPrefix($0 + "/") }) {
                if FilesSyncCloudMirror.entry(for: path)?.sha256 != hash { self.enqueueChange(relativePath: path) }
            }
        }
    }

    func requestVitaReconcile() {
        enqueueWork("vitaReconcile") { [weak self] in
            guard let self, self.isBootstrapped else { return }
            let paths = Set(FilesSyncCloudMirror.entries.keys.filter { PSVTitle.root(of: $0) != nil })
            self.decideCloudChanges(paths)
        }
    }

    func noteLocalChange(at url: URL) {
        if !isStarted {
            withLock { pendingLocalNotes.append(url) }
            Log.debug("[iCloud Sync] noteLocalChange queued (not started): \(url.path)")
            return
        }
        Log.debug("[iCloud Sync] noteLocalChange \(url.path) main=\(Thread.isMainThread)")
        enqueueWork("noteLocal \(url.lastPathComponent)") { [weak self] in
            await self?.processLocalChange(url)
        }
    }
    
    func noteLocalRemoval(at url: URL) {
        if !isStarted {
            withLock { pendingLocalRemovals.append(url) }
            Log.debug("[iCloud Sync] noteLocalRemoval queued (not started): \(url.path)")
            return
        }
        Log.debug("[iCloud Sync] noteLocalRemoval \(url.path)")
        enqueueWork("noteRemoval \(url.lastPathComponent)") { [weak self] in
            await self?.processLocalRemoval(url)
        }
    }
    
    func excludeCloudCopies(urls: [URL]) {
        guard isStarted else { return }
        Log.debug("[iCloud Sync] excludeCloudCopies count=\(urls.count)")
        abortUploads(at: urls)
        enqueueWork("excludeCloudCopies") { [weak self] in
            await self?.processExcludeCloudCopies(urls)
        }
    }
    
    func ensureLocal(at url: URL, ignoringROMSyncSwitch: Bool = false) async -> Error? {
        Log.debug("[iCloud Sync] ensureLocal requested \(url.path) ignoreSwitch=\(ignoringROMSyncSwitch) main=\(Thread.isMainThread)")
        return await performEnsureLocal(url, ignoringROMSyncSwitch: ignoringROMSyncSwitch)
    }
    
    func cloudFileExists(relativePath: String) async -> Bool {
        if hasCloudCopy(relativePath: relativePath, isDirectory: true) { return true }
        if FilesSyncLegacyDrive.isActive {
            return await io.fileExists(relativePath: relativePath)
        }
        return false
    }
    
    /// Mirror lookup only, safe on the main thread.
    func hasCloudCopy(relativePath: String, isDirectory: Bool) -> Bool {
        if let entry = FilesSyncCloudMirror.entry(for: relativePath) {
            return entry.state == .present
        }
        guard isDirectory else { return false }
        return !FilesSyncCloudMirror.presentPaths(matchingPrefix: relativePath).isEmpty
    }
    
    // MARK: - Legacy Drive bridge (iOS)
    
    func applyLegacyInventory(_ inventory: FilesSyncCloudInventory) {
        guard FilesSyncLegacyDrive.isActive else { return }
        Log.debug("[iCloud Sync] legacy Drive inventory files=\(inventory.files.count) notDownloaded=\(inventory.notDownloaded.count)")
        withLock { pendingLegacyInventory = inventory }
        enqueueWork("legacyInventory") { [weak self] in
            await self?.flushLegacyInventory()
        }
    }
    
    func handleLegacyIntentPaths(_ paths: [String]) {
        guard isStarted, !paths.isEmpty, FilesSyncLegacyDrive.isActive else { return }
        Log.debug("[iCloud Sync] legacy intent records changed count=\(paths.count)")
        enqueueWork("legacyIntents") { [weak self] in
            guard let self, self.isBootstrapped else { return }
            // Without a Drive listing the inventory flush covers every intent later.
            guard let drive = self.withLock({ self.legacyInventory }) else { return }
            self.applyLegacyDeleteIntents(paths: paths, drive: drive)
            FilesSyncIndex.save()
            self.schedulePersistQueuedOps()
            self.pump()
        }
    }
    
    /// The user deleted the Drive copy: drop the bridge state and any queued imports.
    func retireLegacyDrive() {
        withLock {
            legacyInventory = nil
            pendingLegacyInventory = nil
            legacyPending.removeAll()
            pending = pending.filter { $0.value.kind != .legacyImport }
            deferred = deferred.filter { $0.value.kind != .legacyImport }
        }
        FilesSyncIndex.clearLegacyState()
        schedulePersistQueuedOps()
        Log.debug("[iCloud Sync] legacy Drive bridge retired")
    }
    
    // MARK: - Bootstrap and cloud fetch
    
    private func bootstrap() async {
#if SIDE_LOAD
        return
#else
        guard isStarted else { return }
        Log.debug("[iCloud Sync] bootstrap begin main=\(Thread.isMainThread)")
        FilesSyncIndex.load()
        FilesSyncCloudMirror.load()
        FilesSyncStaging.clear()
        loadDeferredFromDisk()
        Log.debug("[iCloud Sync] ledger files=\(FilesSyncIndex.store.files.count) mirror=\(FilesSyncCloudMirror.entries.count)")
        await bringCloudOnline(reason: "bootstrap")
#endif
    }
    
    /// Fetches zone changes. The first success of a session also finishes bootstrap; later
    /// ones decide only the paths whose record changed.
    private func bringCloudOnline(reason: String, fromScratch: Bool = false) async {
        guard isStarted, !withLock({ zoneDeleted }) else { return }
        do {
            try await cloudStore.ensureZone()
            let touched = try await fetchCloudChanges(fromScratch: fromScratch)
            withLock { cloudReady = true }
            noteCloudSuccess()
            if !isBootstrapped {
                await finishBootstrap()
            } else {
                decideCloudChanges(touched)
            }
        } catch {
            await handleCloudFailure(error, context: reason)
        }
    }
    
    private func fetchCloudChanges(fromScratch: Bool) async throws -> Set<String> {
        let token = fromScratch ? nil : FilesSyncCloudMirror.changeToken
        let startedAt = Date()
        do {
            let changes = try await cloudStore.fetchChanges(since: token)
            let touched = FilesSyncCloudMirror.apply(changes, replacing: token == nil)
            FilesSyncCloudMirror.save()
            Log.debug("[iCloud Sync] zone fetch changed=\(changes.changed.count) deleted=\(changes.deleted.count) touched=\(touched.count) fromScratch=\(token == nil) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
            return touched
        } catch {
            if token != nil, case .changeTokenExpired = FilesSyncCloudFailure.classify(error) {
                Log.debug("[iCloud Sync] change token expired, refetching zone")
                return try await fetchCloudChanges(fromScratch: true)
            }
            throw error
        }
    }
    
    private func finishBootstrap() async {
        let startedAt = Date()
        withLock { bootstrapped = true }
        flushDeferredOps(reason: "bootstrap")
        FilesSyncIndex.seedLegacyBaselineIfNeeded()
        await pruneExpiredTombstones()
        await reconcile(full: true)
        let notes = withLock { () -> [URL] in
            let queued = pendingLocalNotes
            pendingLocalNotes.removeAll()
            return queued
        }
        if !notes.isEmpty {
            Log.debug("[iCloud Sync] flushing \(notes.count) local changes queued before bootstrap")
            for url in notes {
                guard isStarted else { return }
                await processLocalChange(url)
            }
        }
        let removals = withLock { () -> [URL] in
            let queued = pendingLocalRemovals
            pendingLocalRemovals.removeAll()
            return queued
        }
        if !removals.isEmpty {
            Log.debug("[iCloud Sync] flushing \(removals.count) local removals queued before bootstrap")
            for url in removals {
                guard isStarted else { return }
                await processLocalRemoval(url)
            }
        }
        await flushLegacyInventory()
        await collectOrphanParts()
        Log.debug("[iCloud Sync] bootstrap end elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s \(queueSummary())")
    }
    
    private func handleCloudFailure(_ error: Error, context: String) async {
        let failure = FilesSyncCloudFailure.classify(error)
        Log.debug("[iCloud Sync] cloud fetch failed (\(context)): \(error)")
        switch failure {
        case .network:
            setBlocked(.network)
            // A mirror fetched in an earlier session is good enough to queue local work;
            // change tags still guard every save.
            if !isBootstrapped, FilesSyncCloudMirror.changeToken != nil {
                withLock { cloudReady = true }
                await finishBootstrap()
            } else {
                publishIdleIfQuiet()
            }
        case .notAuthenticated:
            setBlocked(.account)
            publish { $0.phase = .unavailable }
        case .zoneMissing:
            await handleZoneMissing(context: context)
        case .quotaExceeded:
            holdUploadsForQuota()
            publishIdleIfQuiet()
        case .retry(let after):
            cloudStore.backoff.push(after)
            scheduleFetchRetry(after: after)
            publishIdleIfQuiet()
        default:
            publishIdleIfQuiet()
        }
    }
    
    private func scheduleFetchRetry(after seconds: TimeInterval) {
        let delay = min(max(seconds, 1), 600)
        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            self?.requestCloudFetch(reason: "retry")
        }
    }
    
    /// A missing zone that this device had data in means the user deleted the app's iCloud
    /// data (or the encrypted data was reset). Never re-upload on our own: ask first.
    private func handleZoneMissing(context: String) async {
        let hadData = !FilesSyncCloudMirror.isEmpty || !FilesSyncIndex.store.files.isEmpty
        if FilesSyncCloudStore.zoneWasCreated, hadData {
            let first = withLock { () -> Bool in
                if zoneDeleted { return false }
                zoneDeleted = true
                drainGeneration += 1
                drainTask = nil
                pending.removeAll()
                deferred.removeAll()
                inFlight.removeAll()
                return true
            }
            guard first else { return }
            Log.debug("[iCloud Sync] CloudKit zone deleted by the user, sync halted")
            FilesSyncIndex.savePending([:])
            publish {
                $0.phase = .unavailable
                $0.blockedReason = .zoneDeleted
            }
            DispatchQueue.main.async { [weak self] in
                self?.onZoneDeleted?()
            }
            return
        }
        Log.debug("[iCloud Sync] zone missing without local data, recreating (\(context))")
        FilesSyncCloudStore.forgetZone()
        FilesSyncCloudMirror.reset()
        guard context != "zoneRetry" else { return }
        await bringCloudOnline(reason: "zoneRetry", fromScratch: true)
    }
    
    /// Deleted records whose delete this device applied long ago. Same 90-day rule as the
    /// iCloud Drive era intents.
    private func pruneExpiredTombstones() async {
        let cutoff = Date().timeIntervalSince1970 - Self.tombstoneRetention
        let expired = FilesSyncCloudMirror.entries.values.filter {
            $0.state == .deleted
                && $0.modifiedAt < cutoff
                && FilesSyncIndex.appliedGeneration(for: $0.path) >= $0.generation
        }
        guard !expired.isEmpty else { return }
        await transfer.deleteRecords(expired.map { FilesSyncCloudSchema.fileRecordID(path: $0.path) })
        for entry in expired {
            FilesSyncCloudMirror.remove(relativePath: entry.path)
        }
        Log.debug("[iCloud Sync] pruned \(expired.count) expired tombstones")
    }
    
    private func collectOrphanParts() async {
        let orphans = FilesSyncCloudMirror.orphanPartIDs(olderThan: Self.orphanPartAge)
        guard !orphans.isEmpty else { return }
        await transfer.deleteRecords(orphans)
        FilesSyncCloudMirror.removeParts(orphans)
        Log.debug("[iCloud Sync] collected \(orphans.count) orphan parts")
    }
    
    // MARK: - Reconcile
    
    @discardableResult
    func reconcile(full: Bool, saveRootsOnly: Bool = false) async -> FilesSyncRepairStats {
#if SIDE_LOAD
        return FilesSyncRepairStats()
#else
        guard isBootstrapped, withLock({ cloudReady && !zoneDeleted }) else { return FilesSyncRepairStats() }
        if withLock({ pausedForGameplay }) {
            Log.debug("[iCloud Sync] reconcile skipped (gameplay paused) full=\(full) saveRootsOnly=\(saveRootsOnly)")
            publish { $0.phase = .paused }
            return FilesSyncRepairStats()
        }
        let startedAt = Date()
        Log.debug("[iCloud Sync] reconcile begin full=\(full) saveRootsOnly=\(saveRootsOnly) main=\(Thread.isMainThread)")
        publish { $0.phase = .scanning }
        refreshROMExclusion()
        let scopedToSaves = saveRootsOnly && !full
        let local = FilesSyncIO.enumerateLocalFiles(mode: scopedToSaves ? .saveRoots : .all)
        var cloud = FilesSyncCloudMirror.entries
        if scopedToSaves {
            cloud = cloud.filter { !FilesSyncPolicy.shouldSkipOnSaveScan(relativePath: $0.key) }
        }
        let keys = Set(local.keys).union(cloud.keys)
        Log.debug("[iCloud Sync] reconcile compare local=\(local.count) cloud=\(cloud.count) keys=\(keys.count)")
        
        var stats = FilesSyncRepairStats()
        var skipCount = 0
        for relative in keys.sorted() {
            if FilesSyncPolicy.shouldNeverSync(relativePath: relative) {
                skipCount += 1
                continue
            }
            if scopedToSaves, FilesSyncPolicy.shouldSkipOnSaveScan(relativePath: relative) {
                skipCount += 1
                continue
            }
            switch decide(relativePath: relative, local: local[relative], cloud: cloud[relative]) {
            case .upload: stats.uploads += 1
            case .download: stats.downloads += 1
            case .skip: skipCount += 1
            case .deleteCloud, .deleteLocal: stats.deletes += 1
            }
        }
        
        if full {
            FilesSyncIndex.markFullScan()
        }
        FilesSyncIndex.save()
        persistQueuedOps()
        pump()
        let idle = withLock { pending.isEmpty && inFlight.isEmpty }
        if idle {
            publishIdle()
        }
        Log.debug("[iCloud Sync] reconcile end full=\(full) saveRootsOnly=\(saveRootsOnly) upload=\(stats.uploads) download=\(stats.downloads) delete=\(stats.deletes) skip=\(skipCount) idle=\(idle) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s \(queueSummary())")
        return stats
#endif
    }
    
    private func decideCloudChanges(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        refreshROMExclusion()
        var decided = 0
        for relative in paths {
            if FilesSyncPolicy.shouldNeverSync(relativePath: relative) { continue }
            let localURL = FilesSyncPolicy.localURL(relativePath: relative)
            let local = FileManager.default.fileExists(atPath: localURL.path) ? FilesSyncIndex.fingerprint(for: localURL) : nil
            decide(relativePath: relative, local: local, cloud: FilesSyncCloudMirror.entry(for: relative))
            decided += 1
        }
        Log.debug("[iCloud Sync] cloud delta decided=\(decided) \(queueSummary())")
        FilesSyncIndex.save()
        schedulePersistQueuedOps()
        pump()
    }
    
    private func redecide(_ relativePath: String) {
        let localURL = FilesSyncPolicy.localURL(relativePath: relativePath)
        let local = FileManager.default.fileExists(atPath: localURL.path) ? FilesSyncIndex.fingerprint(for: localURL) : nil
        decide(relativePath: relativePath, local: local, cloud: FilesSyncCloudMirror.entry(for: relativePath))
    }
    
    @discardableResult
    private func decide(relativePath: String, local: FilesSyncFingerprint?, cloud: FilesSyncCloudEntry?) -> FilesSyncDecideAction {
        let applied = FilesSyncIndex.appliedGeneration(for: relativePath)
        let ledgerEntry = FilesSyncIndex.store.files[relativePath]
        
        // A newer record format: neither read nor overwrite it.
        if let cloud, !cloud.isSupported {
            markNeedsAppUpdate()
            Log.debug("[iCloud Sync] decide \(relativePath) -> skip (record format v\(cloud.formatVersion))")
            return .skip
        }
        
        // Excluded wins over everything: the user asked to keep this off iCloud.
        if let cloud, cloud.state == .excluded {
            if applied < cloud.generation {
                FilesSyncIndex.setAppliedGeneration(relativePath, cloud.generation)
            }
            Log.debug("[iCloud Sync] decide \(relativePath) -> skip (excluded gen=\(cloud.generation))")
            return .skip
        }
        
        // Deletes win over "ROM sync off": deleting a game must remove it on every device.
        if let cloud, cloud.state == .deleted {
            if applied < cloud.generation {
                guard let local else {
                    FilesSyncIndex.setAppliedGeneration(relativePath, cloud.generation)
                    FilesSyncIndex.removeFile(relativePath)
                    Log.debug("[iCloud Sync] decide \(relativePath) -> skip (deleted gen=\(cloud.generation), nothing local)")
                    return .skip
                }
                // An edit made after the delete keeps the file instead of losing it.
                if local.mtime > cloud.modifiedAt + 2, !isROMExcluded(relativePath) {
                    FilesSyncIndex.setAppliedGeneration(relativePath, cloud.generation)
                    Log.debug("[iCloud Sync] decide \(relativePath) -> upload (edited after delete) \(describe(local))")
                    enqueue(FilesSyncOp(relativePath: relativePath, kind: .upload, tombstoneReason: nil, payloadBytes: local.size))
                    return .upload
                }
                Log.debug("[iCloud Sync] decide \(relativePath) -> deleteLocal (deleted gen=\(cloud.generation) applied=\(applied))")
                enqueue(FilesSyncOp(relativePath: relativePath, kind: .deleteLocal, tombstoneReason: .deleted))
                return .deleteLocal
            }
            // The delete was applied here, so a file at this path now is a new one.
            if let local, ledgerEntry == nil, !isROMExcluded(relativePath) {
                Log.debug("[iCloud Sync] decide \(relativePath) -> upload (recreated after delete) \(describe(local))")
                enqueue(FilesSyncOp(relativePath: relativePath, kind: .upload, tombstoneReason: nil, payloadBytes: local.size))
                return .upload
            }
            return .skip
        }
        
        // Policy off only stops upload/download. Cloud copies stay until the user
        // confirms excludeCloudCopies or deletes the game.
        if isROMExcluded(relativePath) {
            Log.debug("[iCloud Sync] decide \(relativePath) -> skip (ROM sync off)")
            return .skip
        }
        
        // A merged patch can retain the original timestamp. The installed inventory
        // is authoritative even while CloudKit delivers the records out of order.
        if let expected = withLock({ romExclusion.vitaHashes[relativePath] }) {
            let matches = local.map { _ in
                TransferHashCache.shared.hash(ofFile: FilesSyncPolicy.localURL(relativePath: relativePath).path)?.sha256 == expected
            } ?? false
            if matches {
                // Wait for the corresponding Realm descriptor instead of uploading a stale local build.
                if let cloud {
                    if cloud.sha256 == expected { return .skip }
                    guard cloud.sha256 == ledgerEntry?.fingerprint.hash else { return .skip }
                }
                enqueue(FilesSyncOp(relativePath: relativePath, kind: .upload, tombstoneReason: nil, payloadBytes: local?.size ?? 0))
                return .upload
            }
            guard let cloud, cloud.hasPayload, cloud.sha256 == expected else { return .skip }
            enqueue(FilesSyncOp(relativePath: relativePath, kind: .download, tombstoneReason: nil, payloadBytes: cloud.size))
            return .download
        }
        if let cloud {
            if let local {
                return compareReplicas(relativePath: relativePath, local: local, cloud: cloud, ledger: ledgerEntry?.fingerprint)
            }
            guard cloud.hasPayload, FilesSyncPolicy.pullScopeAllows(relativePath: relativePath) else { return .skip }
            Log.debug("[iCloud Sync] decide \(relativePath) -> download (gen=\(cloud.generation) applied=\(applied))")
            enqueue(FilesSyncOp(relativePath: relativePath, kind: .download, tombstoneReason: nil, payloadBytes: cloud.size))
            return .download
        }
        
        if let local {
            // No record: never uploaded, or the zone was reset. The upload dedupes by hash.
            Log.debug("[iCloud Sync] decide \(relativePath) -> upload (no cloud record) \(describe(local))")
            enqueue(FilesSyncOp(relativePath: relativePath, kind: .upload, tombstoneReason: nil, payloadBytes: local.size))
            return .upload
        }
        return .skip
    }
    
    /// Both replicas exist. The ledger says which side moved; when both did (or there is no
    /// history) the content hash decides, and only a real difference becomes a conflict.
    @discardableResult
    private func compareReplicas(relativePath: String,
                                 local: FilesSyncFingerprint,
                                 cloud: FilesSyncCloudEntry,
                                 ledger: FilesSyncFingerprint?) -> FilesSyncDecideAction {
        guard let cloudHash = cloud.sha256 else {
            enqueue(FilesSyncOp(relativePath: relativePath, kind: .upload, tombstoneReason: nil, payloadBytes: local.size))
            return .upload
        }
        let localUnchanged = ledger.map { local.size == $0.size && abs(local.mtime - $0.mtime) < 2 } ?? false
        let cloudUnchanged = ledger?.hash == cloudHash
        if localUnchanged, cloudUnchanged {
            if FilesSyncIndex.appliedGeneration(for: relativePath) < cloud.generation {
                FilesSyncIndex.setAppliedGeneration(relativePath, cloud.generation)
            }
            return .skip
        }
        if localUnchanged {
            Log.debug("[iCloud Sync] decide \(relativePath) -> download (cloud changed) local=\(describe(local)) cloud=\(describe(cloud.fingerprint))")
            enqueue(FilesSyncOp(relativePath: relativePath, kind: .download, tombstoneReason: nil, payloadBytes: cloud.size))
            return .download
        }
        if cloudUnchanged {
            Log.debug("[iCloud Sync] decide \(relativePath) -> upload (local changed) local=\(describe(local)) cloud=\(describe(cloud.fingerprint))")
            enqueue(FilesSyncOp(relativePath: relativePath, kind: .upload, tombstoneReason: nil, payloadBytes: local.size))
            return .upload
        }
        let localURL = FilesSyncPolicy.localURL(relativePath: relativePath)
        guard let localHash = FilesSyncIndex.hash(relativePath: relativePath, local: local, url: localURL) else {
            return .skip
        }
        if localHash == cloudHash {
            var synced = local
            synced.hash = localHash
            FilesSyncIndex.recordSynced(relativePath: relativePath, fingerprint: synced, generation: cloud.generation)
            return .skip
        }
        let localWins = local.mtime >= cloud.mtime
        Log.debug("[iCloud Sync] decide \(relativePath) -> \(localWins ? "upload" : "download") (conflict) local=\(describe(local)) cloud=\(describe(cloud.fingerprint))")
        enqueue(FilesSyncOp(relativePath: relativePath,
                            kind: localWins ? .upload : .download,
                            tombstoneReason: nil,
                            isConflict: true,
                            payloadBytes: localWins ? local.size : cloud.size))
        return localWins ? .upload : .download
    }
    
    // MARK: - Local events
    
    private func processLocalChange(_ url: URL) async {
        guard isStarted else { return }
        guard isBootstrapped else {
            withLock { pendingLocalNotes.append(url) }
            return
        }
        refreshROMExclusion()
        if url.hasDirectoryPath || isDirectory(url) {
            let files = FilesSyncIO.enumerateLocalFiles(root: url)
            Log.debug("[iCloud Sync] local directory change \(url.path) files=\(files.count)")
            for (relative, _) in files {
                enqueueChange(relativePath: relative)
            }
        } else if let relative = FilesSyncPolicy.documentsRelativePath(from: url) {
            Log.debug("[iCloud Sync] local file change \(relative) exists=\(FileManager.default.fileExists(atPath: url.path))")
            enqueueChange(relativePath: relative)
        } else {
            Log.debug("[iCloud Sync] local change skipped (not under Documents): \(url.path)")
        }
    }
    
    private func processLocalRemoval(_ url: URL) async {
        guard isStarted else { return }
        guard isBootstrapped else {
            withLock { pendingLocalRemovals.append(url) }
            return
        }
        guard let relative = FilesSyncPolicy.documentsRelativePath(from: url) else { return }
        // The local file may already be gone; children come from the ledger and the mirror.
        let ledgerHits = FilesSyncIndex.store.files.keys.filter { $0 == relative || $0.hasPrefix(relative + "/") }
        let cloudHits = FilesSyncCloudMirror.presentPaths(matchingPrefix: relative)
        var paths = Set(ledgerHits).union(cloudHits)
        if PSVTitle.root(of: relative) != nil {
            // Exclusion removed the payload, but other devices may still have local copies.
            for (path, entry) in FilesSyncCloudMirror.entries where entry.state == .excluded && (path == relative || path.hasPrefix(relative + "/")) {
                paths.insert(path)
            }
        }
        #if os(tvOS)
        // A missing ROM of a game that is still in the library was evicted with the cache, not deleted.
        // Only a real game deletion may write a tombstone that removes it on every device.
        let live = FilesSyncPolicy.romExclusionSnapshot()
        paths = paths.filter { !live.belongsToLiveGame($0) }
        #endif
        // Delete-then-write saves land here with the file already back.
        paths = paths.filter { !FileManager.default.fileExists(atPath: FilesSyncPolicy.localURL(relativePath: $0).path) }
        guard !paths.isEmpty else {
            Log.debug("[iCloud Sync] local removal \(relative) ignored (nothing synced or file is back)")
            return
        }
        Log.debug("[iCloud Sync] local removal \(relative) matching=\(paths.count)")
        for path in paths {
            enqueue(FilesSyncOp(relativePath: path, kind: .deleteCloud, tombstoneReason: .deleted))
        }
        schedulePersistQueuedOps()
        pump()
    }
    
    private func processExcludeCloudCopies(_ urls: [URL]) async {
        guard isBootstrapped else { return }
        // An upload still in progress has no finished record for the tombstone pass to find.
        abortUploads(at: urls)
        var paths = Set<String>()
        for url in urls {
            guard let relative = FilesSyncPolicy.documentsRelativePath(from: url) else { continue }
            paths.formUnion(FilesSyncCloudMirror.presentPaths(matchingPrefix: relative))
        }
        guard !paths.isEmpty else { return }
        Log.debug("[iCloud Sync] exclude cloud copies count=\(paths.count)")
        for path in paths {
            enqueue(FilesSyncOp(relativePath: path, kind: .deleteCloud, tombstoneReason: .excluded))
        }
        schedulePersistQueuedOps()
        pump()
    }
    
    private func enqueueChange(relativePath: String) {
        if FilesSyncPolicy.shouldNeverSync(relativePath: relativePath) {
            Log.debug("[iCloud Sync] skip local change (never sync): \(relativePath)")
            return
        }
        if isROMExcluded(relativePath) {
            Log.debug("[iCloud Sync] skip local change (ROM sync off, leave cloud): \(relativePath)")
            return
        }
        Log.debug("[iCloud Sync] enqueue upload \(relativePath)")
        enqueue(FilesSyncOp(relativePath: relativePath, kind: .upload, tombstoneReason: nil))
        schedulePersistQueuedOps()
        pump()
    }
    
    // MARK: - On-demand download
    
    /// Repair a partial directory even when the file exists but belongs to an older package.
    func fetchFolderFile(_ url: URL, sha256: String, owns: (String) -> Bool) async throws {
        guard isStarted, let relative = FilesSyncPolicy.documentsRelativePath(from: url),
              !FilesSyncPolicy.shouldNeverSync(relativePath: relative) else { throw Self.syncDisabledError }
        await waitForCloudReady(timeout: Self.ensureLocalCloudWait)
        guard let entry = FilesSyncCloudMirror.entry(for: relative), entry.hasPayload,
              entry.sha256 == sha256 else { throw FolderROM.Failure.invalid }
        guard entry.isSupported else { throw Self.needsAppUpdateError }
        let staging = FilesSyncStaging.makeURL(suffix: "-folder")
        defer { try? FileManager.default.removeItem(at: staging) }
        var options = FilesSyncTransferOptions()
        options.userInitiated = true
        try await transfer.download(entry, to: staging, options: options)
        guard isStarted, FilesSyncCloudMirror.entry(for: relative)?.sha256 == sha256,
              owns(relative) else {
            throw FolderROM.Failure.busy
        }
        try FolderROM.checkPath(url, under: URL(fileURLWithPath: R.Path.Document))
        try install(staging, entry: entry, at: url, isConflict: false)
    }

    private func performEnsureLocal(_ url: URL, ignoringROMSyncSwitch: Bool = false) async -> Error? {
        guard let relative = FilesSyncPolicy.documentsRelativePath(from: url) else { return nil }
        refreshROMExclusion()
        // Launching a game pulls a kept CloudKit copy even when ROM sync is off.
        // Background reconcile still skips these paths, so turning sync off does not resume uploads.
        if !ignoringROMSyncSwitch, isROMExcluded(relative) {
            Log.debug("[iCloud Sync] ensureLocal skipped (ROM excluded): \(relative)")
            return Self.syncDisabledError
        }
        let vitaTree = PSVTitle.root(of: relative) != nil || PSVTitle.firmware.contains(relative) || relative.hasPrefix(PSVTitle.saves + "/")
        if FileManager.default.fileExists(atPath: url.path), !vitaTree {
            Log.debug("[iCloud Sync] ensureLocal already local: \(relative)")
            return nil
        }
        guard !FilesSyncPolicy.shouldNeverSync(relativePath: relative) else { return Self.syncDisabledError }
        await waitForCloudReady(timeout: Self.ensureLocalCloudWait)
        var targets: [FilesSyncCloudEntry] = []
        if let entry = FilesSyncCloudMirror.entry(for: relative) {
            guard entry.state == .present else {
                Log.debug("[iCloud Sync] ensureLocal skipped (\(entry.state.debugLabel)): \(relative)")
                return Self.syncDisabledError
            }
            targets = [entry]
        } else {
            // A directory ROM (installed titles, multi-file games) is one record per file.
            targets = FilesSyncCloudMirror.presentPaths(matchingPrefix: relative)
                .filter { !FilesSyncPolicy.shouldNeverSync(relativePath: $0) }
                .compactMap { FilesSyncCloudMirror.entry(for: $0) }
                .filter { !FileManager.default.fileExists(atPath: FilesSyncPolicy.localURL(relativePath: $0.path).path) }
        }
        if !targets.isEmpty {
            var options = FilesSyncTransferOptions()
            options.userInitiated = true
            for entry in targets {
                guard entry.isSupported else {
                    markNeedsAppUpdate()
                    return Self.needsAppUpdateError
                }
                Log.debug("[iCloud Sync] ensureLocal download \(entry.path)")
                let localURL = FilesSyncPolicy.localURL(relativePath: entry.path)
                let staging = FilesSyncStaging.makeURL(suffix: "-" + localURL.lastPathComponent)
                defer { try? FileManager.default.removeItem(at: staging) }
                do {
                    try await transfer.download(entry, to: staging, options: options) { [weak self] received in
                        self?.publish {
                            $0.currentFileName = entry.path
                            $0.bytesTransferred = received
                            $0.bytesTotal = entry.size
                        }
                    }
                    if vitaTree {
                        if !PSVTitle.firmware.contains(relative),
                           !PSVTitle.live(in: Database.realm).contains(where: { $0.roots.contains(relative) || $0.save == relative }) {
                            return FolderROM.Failure.busy
                        }
                        guard entry.path.hasPrefix(relative + "/") else { return FolderROM.Failure.invalid }
                        try FolderROM.checkPath(localURL, under: URL(fileURLWithPath: R.Path.Document))
                        if FileManager.default.fileExists(atPath: localURL.path) { continue }
                    }
                    try install(staging, entry: entry, at: localURL, isConflict: false)
                } catch {
                    Log.debug("[iCloud Sync] ensureLocal failed \(entry.path): \(error)")
                    if case .staleRecord = FilesSyncCloudFailure.classify(error) {
                        requestCloudFetch(reason: "ensureLocal stale")
                    }
                    return error
                }
            }
            FilesSyncIndex.save()
            return nil
        }
        if vitaTree && FileManager.default.fileExists(atPath: url.path) { return nil }
        // Files only older versions have uploaded still live in iCloud Drive.
        if FilesSyncLegacyDrive.isActive, await io.fileExists(relativePath: relative) {
            do {
                try await io.download(relativePath: relative, localURL: url)
                let drive = withLock { legacyInventory?[relative] } ?? FilesSyncIndex.fingerprint(for: url)
                if let drive {
                    FilesSyncIndex.markLegacyImported(relative, drive: drive)
                    FilesSyncIndex.save()
                }
                withLock { _ = legacyPending.remove(relative) }
                enqueueWork("ensureLocal upload \(url.lastPathComponent)") { [weak self] in
                    self?.enqueueChange(relativePath: relative)
                }
                Log.debug("[iCloud Sync] ensureLocal imported from legacy Drive \(relative)")
                return nil
            } catch {
                Log.debug("[iCloud Sync] ensureLocal legacy Drive failed \(relative): \(error)")
                return error
            }
        }
        Log.debug("[iCloud Sync] ensureLocal not found in iCloud: \(relative)")
        return NSError(domain: "FilesSync", code: 2, userInfo: [NSLocalizedDescriptionKey: "File not found in iCloud"])
    }
    
    private static var syncDisabledError: Error {
        NSError(domain: "FilesSync", code: 1, userInfo: [NSLocalizedDescriptionKey: "ROM sync disabled"])
    }
    
    private static var needsAppUpdateError: Error {
        NSError(domain: "FilesSync", code: 3, userInfo: [NSLocalizedDescriptionKey: "Record needs a newer app version"])
    }
    
    private func waitForCloudReady(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while isStarted, !withLock({ cloudReady }), Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
    
    // MARK: - Legacy Drive bridge internals
    
    private func flushLegacyInventory() async {
        guard FilesSyncLegacyDrive.isActive, isBootstrapped else { return }
        let inventory: FilesSyncCloudInventory? = withLock {
            let value = pendingLegacyInventory
            pendingLegacyInventory = nil
            if let value { legacyInventory = value.files }
            return value
        }
        guard let inventory else { return }
        refreshROMExclusion()
        let imported = FilesSyncIndex.store.legacyImported
        var stillPending = Set<String>()
        var queued = 0
        var marked = 0
        for (relative, drive) in inventory.files {
            if let done = imported[relative], done.size == drive.size, abs(done.mtime - drive.mtime) < 2 { continue }
            switch evaluateLegacy(relativePath: relative, drive: drive) {
            case .imported:
                FilesSyncIndex.markLegacyImported(relative, drive: drive)
                marked += 1
            case .queued:
                stillPending.insert(relative)
                queued += 1
            case .held:
                stillPending.insert(relative)
            }
        }
        withLock { legacyPending = stillPending }
        applyLegacyDeleteIntents(paths: nil, drive: inventory.files)
        FilesSyncIndex.save()
        schedulePersistQueuedOps()
        pump()
        Log.debug("[iCloud Sync] legacy inventory evaluated files=\(inventory.files.count) marked=\(marked) queued=\(queued) pending=\(stillPending.count)")
    }
    
    /// Decides whether a Drive file still needs importing. Anything this device or CloudKit
    /// already has, or has newer, is only marked; the rest is copied into Documents.
    private func evaluateLegacy(relativePath: String, drive: FilesSyncFingerprint) -> FilesSyncLegacyVerdict {
        if !FilesSyncPolicy.isAcceptableCloudPath(relativePath) { return .imported }
        let localURL = FilesSyncPolicy.localURL(relativePath: relativePath)
        let local = FileManager.default.fileExists(atPath: localURL.path) ? FilesSyncIndex.fingerprint(for: localURL) : nil
        let cloud = FilesSyncCloudMirror.entry(for: relativePath)
        func same(_ a: FilesSyncFingerprint, _ b: FilesSyncFingerprint) -> Bool {
            a.size == b.size && abs(a.mtime - b.mtime) < 2
        }
        if let local, same(local, drive) { return .imported }
        // This device synced exactly this Drive version before the upgrade and kept it since.
        if let baseline = FilesSyncIndex.store.legacyBaseline[relativePath], let local,
           same(local, baseline.fingerprint),
           drive.size == baseline.fingerprint.size,
           drive.mtime <= baseline.lastSyncedAt + 2 {
            return .imported
        }
        if let cloud {
            if cloud.state != .present, cloud.modifiedAt >= drive.mtime - 2 { return .imported }
            if cloud.state == .present, cloud.size == drive.size, abs(cloud.mtime - drive.mtime) < 2 { return .imported }
            if cloud.state == .present, cloud.mtime > drive.mtime + 2 { return .imported }
        }
        if let local, local.mtime > drive.mtime + 2 { return .imported }
        if isROMExcluded(relativePath) { return .held }
        let busy = withLock { pending[relativePath] != nil || inFlight[relativePath] != nil || deferred[relativePath] != nil }
        if !busy {
            Log.debug("[iCloud Sync] legacy import queued \(relativePath) drive=\(describe(drive)) local=\(describe(local))")
            enqueue(FilesSyncOp(relativePath: relativePath, kind: .legacyImport, tombstoneReason: nil, payloadBytes: drive.size))
        }
        return .queued
    }
    
    /// Applies delete intents older versions wrote after this device upgraded. Only when the
    /// Drive copy is gone too, and only if nothing here or in CloudKit is newer than the delete.
    private func applyLegacyDeleteIntents(paths: [String]?, drive: [String: FilesSyncFingerprint]) {
        let intents: [FilesSyncIntentSnapshot]
        if let paths {
            intents = Set(paths).compactMap { FilesSyncIntentStore.snapshot(relativePath: $0) }
        } else {
            intents = Array(FilesSyncIntentStore.allActive().values)
        }
        let applied = FilesSyncIndex.store.legacyApplied
        var removed = 0
        var tombstoned = 0
        for intent in intents {
            guard intent.generation > applied[intent.path] ?? 0 else { continue }
            guard intent.intent == .deleted, FilesSyncPolicy.isAcceptableCloudPath(intent.path) else {
                FilesSyncIndex.setLegacyApplied(intent.path, intent.generation)
                continue
            }
            // Old versions remove the Drive copy right after writing the intent.
            guard drive[intent.path] == nil else { continue }
            let deletedAt = intent.updatedAt.timeIntervalSince1970
            let localURL = FilesSyncPolicy.localURL(relativePath: intent.path)
            let local = FileManager.default.fileExists(atPath: localURL.path) ? FilesSyncIndex.fingerprint(for: localURL) : nil
            let cloud = FilesSyncCloudMirror.entry(for: intent.path)
            let localNewer = local.map { $0.mtime > deletedAt + 2 } ?? false
            let cloudNewer = cloud.map { $0.state == .present && $0.modifiedAt > deletedAt + 2 } ?? false
            if !localNewer, !cloudNewer {
                if local != nil {
                    try? FileManager.safeRemoveItem(at: localURL)
                    FilesSyncIndex.removeFile(intent.path)
                    removed += 1
                }
                if cloud?.state == .present {
                    enqueue(FilesSyncOp(relativePath: intent.path, kind: .deleteCloud, tombstoneReason: .deleted))
                    tombstoned += 1
                }
            }
            FilesSyncIndex.setLegacyApplied(intent.path, intent.generation)
        }
        if removed > 0 || tombstoned > 0 {
            Log.debug("[iCloud Sync] legacy delete intents applied removedLocal=\(removed) tombstoned=\(tombstoned)")
        }
    }
    
    // MARK: - Queue
    
    @discardableResult
    private func enqueue(_ op: FilesSyncOp) -> Bool {
        if withLock({ zoneDeleted }) { return false }
        // Deferred operations can predate the current exclusion rules.
        guard !FilesSyncPolicy.shouldNeverSync(relativePath: op.relativePath) else { return false }
        if op.kind == .upload, withLock({ uploadsHeldForQuota }) {
            deferForLater(op)
            Log.debug("[iCloud Sync] hold upload \(op.relativePath) (iCloud full)")
            schedulePersistQueuedOps()
            return false
        }
        if isTransfer(op), let block = romTransferBlockReason(for: op) {
            // Park both cases: dropping size-blocked ops made "No Limit" and Repair
            // unable to find them again, and Repair reported them as uploaded.
            deferForLater(op)
            Log.debug("[iCloud Sync] hold \(op.kind) \(op.relativePath) (\(block.label))")
            schedulePersistQueuedOps()
            return false
        }
        withLock {
            nextOpToken += 1
            var stamped = op
            stamped.token = nextOpToken
            pending[op.relativePath] = stamped
        }
        if op.kind == .upload {
            let exclusionPending = withLock { exclusionRevision != exclusionRevisionApplied }
            // A decision made before the exclusion snapshot refreshed must not resume an upload
            // the user just turned off. Once the snapshot is current, a real queue clears the abort.
            if transfer.isUploadCancelled(op.relativePath), exclusionPending || shouldAbortUpload(op) {
                withLock {
                    if pending[op.relativePath]?.kind == .upload {
                        pending[op.relativePath] = nil
                    }
                }
                Log.debug("[iCloud Sync] refused upload \(op.relativePath) (aborted)")
                schedulePersistQueuedOps()
                return false
            }
            transfer.allowUpload(op.relativePath)
        }
        Log.debug("[iCloud Sync] queue \(op.kind) \(op.relativePath) \(queueSummary())")
        return true
    }
    
    private func isTransfer(_ op: FilesSyncOp) -> Bool {
        op.kind == .upload || op.kind == .download || op.kind == .legacyImport
    }
    
    /// Parks an op without consuming a retry. A queued delete for the same path wins, since
    /// transferring a file that is about to disappear is pointless.
    private func deferForLater(_ op: FilesSyncOp) {
        let parked = withLock { () -> Bool in
            if let current = pending[op.relativePath] {
                if current.kind == .deleteCloud || current.kind == .deleteLocal { return false }
                // A running op must not displace a newer one queued behind it.
                if op.token != 0, current.token != op.token { return false }
            }
            nextOpToken += 1
            var stored = op
            stored.token = nextOpToken
            stored.retries = 0
            pending[op.relativePath] = nil
            deferred[op.relativePath] = stored
            return true
        }
        guard parked else { return }
        Log.debug("[iCloud Sync] defer \(op.kind) \(op.relativePath)")
    }
    
    private func pump() {
        withLock {
            if drainTask != nil {
                Log.debug("[iCloud Sync] pump: drain already running pending=\(pending.count) inFlight=\(inFlight.count)")
                return
            }
            if pending.isEmpty, inFlight.isEmpty {
                Log.debug("[iCloud Sync] pump: nothing to drain")
                return
            }
            Log.debug("[iCloud Sync] pump: start drain pending=\(pending.count)")
            drainTask = Task.detached { [weak self] in
                await self?.drain()
            }
        }
    }
    
    private func drain() async {
        let generation = withLock { drainGeneration }
        Log.debug("[iCloud Sync] drain begin gen=\(generation) \(queueSummary()) main=\(Thread.isMainThread)")
        #if canImport(UIKit)
        backgroundTask.begin()
        defer { backgroundTask.end() }
        #endif
        while true {
            let state = withLock { (pausedForGameplay, started, drainGeneration) }
            if state.2 != generation {
                Log.debug("[iCloud Sync] drain superseded gen=\(generation)")
                break
            }
            if state.0 {
                withLock { if drainGeneration == generation { drainTask = nil } }
                Log.debug("[iCloud Sync] drain paused for gameplay")
                publish { $0.phase = .paused }
                break
            }
            if !state.1 {
                withLock { if drainGeneration == generation { drainTask = nil } }
                Log.debug("[iCloud Sync] drain stopped")
                break
            }
            let ready: [FilesSyncOp] = withLock {
                guard drainGeneration == generation else { return [] }
                return pending.values.filter { inFlight[$0.relativePath] == nil }
            }
            let candidates = buildUnits(from: ready)
            let (units, remaining) = withLock { () -> ([FilesSyncDrainUnit], Int) in
                guard drainGeneration == generation else { return ([], pending.count) }
                var accepted: [FilesSyncDrainUnit] = []
                for unit in candidates {
                    // Skip ops replaced while the units were being built.
                    let ops = unit.ops.filter { pending[$0.relativePath]?.token == $0.token && inFlight[$0.relativePath] == nil }
                    guard !ops.isEmpty else { continue }
                    for op in ops { inFlight[op.relativePath] = op }
                    accepted.append(unit.replacing(ops))
                }
                return (accepted, pending.count)
            }
            
            if units.isEmpty {
                let idle = withLock { () -> Bool in
                    guard drainGeneration == generation else { return true }
                    let idle = inFlight.isEmpty && pending.isEmpty
                    if idle { drainTask = nil }
                    return idle
                }
                if idle {
                    Log.debug("[iCloud Sync] drain idle")
                    if withLock({ drainGeneration == generation }) {
                        FilesSyncIndex.save()
                        persistQueuedOps()
                        publishIdle()
                    }
                    break
                }
                Log.debug("[iCloud Sync] drain waiting for in-flight \(queueSummary())")
                try? await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            
            let opCount = units.reduce(0) { $0 + $1.ops.count }
            Log.debug("[iCloud Sync] drain round units=\(units.count) ops=\(opCount) remaining=\(remaining)")
            publish { progress in
                progress.phase = .syncing
                progress.totalCount = max(progress.totalCount, remaining + progress.completedCount)
                progress.currentFileName = units.first?.ops.first?.relativePath
            }
            
            var completed: [String: (token: Int, ok: Bool)] = [:]
            await withTaskGroup(of: [(String, Int, Bool)].self) { group in
                for unit in units {
                    group.addTask { [weak self] in
                        guard let self else { return unit.ops.map { ($0.relativePath, $0.token, true) } }
                        let results = await self.run(unit, drainGeneration: generation)
                        return unit.ops.map { ($0.relativePath, $0.token, results[$0.relativePath] ?? true) }
                    }
                }
                for await results in group {
                    for (path, token, ok) in results {
                        completed[path] = (token, ok)
                    }
                }
            }
            
            let finished = withLock { () -> Int in
                guard drainGeneration == generation else { return 0 }
                var count = 0
                for (path, result) in completed {
                    if inFlight[path]?.token == result.token {
                        inFlight[path] = nil
                    }
                    if result.ok, pending[path]?.token == result.token {
                        pending[path] = nil
                        count += 1
                    }
                }
                return count
            }
            Log.debug("[iCloud Sync] drain round finished=\(finished)/\(opCount) \(queueSummary())")
            publish { $0.completedCount += finished }
        }
        if withLock({ drainGeneration == generation }) {
            FilesSyncIndex.save()
            persistQueuedOps()
        }
        Log.debug("[iCloud Sync] drain end gen=\(generation) \(queueSummary())")
    }
    
    /// Groups ready ops: tombstones in batches, small first-try uploads in batches, the rest alone.
    private func buildUnits(from ready: [FilesSyncOp]) -> [FilesSyncDrainUnit] {
        func priority(_ kind: FilesSyncOpKind) -> Int {
            switch kind {
            case .deleteLocal: return 0
            case .deleteCloud: return 1
            case .download: return 2
            case .upload: return 3
            case .legacyImport: return 4
            }
        }
        let sorted = ready.sorted {
            let lhs = priority($0.kind), rhs = priority($1.kind)
            return lhs != rhs ? lhs < rhs : $0.relativePath < $1.relativePath
        }.prefix(Self.unitScanLimit)
        let exclusion = withLock { romExclusion }
        var units: [FilesSyncDrainUnit] = []
        var tombstones: [FilesSyncOp] = []
        var uploads: [FilesSyncOp] = []
        var uploadBytes: Int64 = 0
        for op in sorted {
            if units.count >= maxConcurrent { break }
            switch op.kind {
            case .deleteCloud:
                tombstones.append(op)
                if tombstones.count >= Self.tombstoneBatchSize {
                    units.append(.tombstones(tombstones))
                    tombstones = []
                }
            case .upload where op.retries == 0 && !op.isConflict && !exclusion.isROM(op.relativePath):
                let size = localSize(op.relativePath)
                guard size <= Self.uploadBatchFileLimit else {
                    units.append(.single(op))
                    continue
                }
                if uploads.count >= Self.uploadBatchCount || uploadBytes + size > Self.uploadBatchBytes {
                    units.append(.uploads(uploads))
                    uploads = []
                    uploadBytes = 0
                }
                uploads.append(op)
                uploadBytes += size
            default:
                units.append(.single(op))
            }
        }
        if !tombstones.isEmpty { units.append(.tombstones(tombstones)) }
        if !uploads.isEmpty { units.append(.uploads(uploads)) }
        return Array(units.prefix(maxConcurrent))
    }
    
    /// Results keyed by path: true when the op is done, false to keep it queued.
    private func run(_ unit: FilesSyncDrainUnit, drainGeneration session: Int) async -> [String: Bool] {
        switch unit {
        case .uploads(let ops):
            return await runUploads(ops, session: session)
        case .tombstones(let ops):
            return await runTombstones(ops, session: session)
        case .single(let op):
            switch op.kind {
            case .upload:
                return await runUploads([op], session: session)
            case .deleteCloud:
                return await runTombstones([op], session: session)
            case .download:
                return [op.relativePath: await runDownload(op, session: session)]
            case .deleteLocal:
                return [op.relativePath: runDeleteLocal(op)]
            case .legacyImport:
                return [op.relativePath: await runLegacyImport(op, session: session)]
            }
        }
    }
    
    /// Nil to proceed; otherwise the op's result without running it.
    private func precheck(_ op: FilesSyncOp) -> Bool? {
        guard isTransfer(op) else { return nil }
        if PSVTitle.root(of: op.relativePath) != nil && isROMExcluded(op.relativePath) { return true }
        if withLock({ pausedForGameplay }) {
            Log.debug("[iCloud Sync] run deferred (gameplay) \(op.kind) \(op.relativePath)")
            return false
        }
        // The network or the user's limits can change mid-drain, so re-check before transferring.
        if let block = romTransferBlockReason(for: op) {
            Log.debug("[iCloud Sync] run held \(op.kind) \(op.relativePath) (\(block.label))")
            deferForLater(op)
            return true
        }
        if op.kind == .upload, withLock({ uploadsHeldForQuota }) {
            deferForLater(op)
            return true
        }
        return nil
    }
    
    private func runUploads(_ ops: [FilesSyncOp], session: Int) async -> [String: Bool] {
        var results: [String: Bool] = [:]
        var small: [(op: FilesSyncOp, request: FilesSyncCloudTransfer.UploadRequest, previous: FilesSyncCloudEntry?)] = []
        var snapshots: [URL] = []
        defer { snapshots.forEach { try? FileManager.default.removeItem(at: $0) } }
        for op in ops {
            if let early = precheck(op) {
                results[op.relativePath] = early
                continue
            }
            switch prepareUpload(op) {
            case .done:
                results[op.relativePath] = true
            case .failed(let error):
                results[op.relativePath] = await handleFailure(op, error, session: session)
            case .ready(let request, let previous):
                snapshots.append(request.snapshot)
                if op.isConflict, let previous {
                    await preserveCloudLoser(previous, localSHA256: request.sha256, options: transferOptions(for: [op]))
                }
                if FilesSyncCloudSchema.partCount(for: request.fingerprint.size) > 0 {
                    results[op.relativePath] = await runLargeUpload(op, request: request, previous: previous, session: session)
                } else {
                    small.append((op, request, previous))
                }
            }
        }
        guard !small.isEmpty else { return results }
        publish { $0.currentFileName = small.first?.op.relativePath }
        do {
            let byPath = try await transfer.uploadSmall(small.map { $0.request }, options: transferOptions(for: small.map { $0.op }))
            for item in small {
                switch byPath[item.op.relativePath] {
                case .success(let record)?:
                    await finishUpload(item.request, record: record, previous: item.previous)
                    results[item.op.relativePath] = true
                case .failure(let error)?:
                    results[item.op.relativePath] = await handleFailure(item.op, error, session: session)
                case nil:
                    results[item.op.relativePath] = await handleFailure(item.op, FilesSyncCloudError.missingResult, session: session)
                }
            }
            Log.debug("[iCloud Sync] upload batch count=\(small.count)")
        } catch let aborted as FilesSyncUploadAborted {
            if small.count == 1, let item = small.first {
                await resolveAbortedUpload(item.request, previous: item.previous, saved: aborted.savedRecord)
                results[item.op.relativePath] = true
            } else {
                for item in small {
                    results[item.op.relativePath] = true
                }
            }
        } catch {
            if FilesSyncCloudFailure.isCancellation(error) {
                for item in small {
                    Log.debug("[iCloud Sync] upload aborted \(item.op.relativePath)")
                    results[item.op.relativePath] = true
                }
            } else {
                for item in small {
                    results[item.op.relativePath] = await handleFailure(item.op, error, session: session)
                }
            }
        }
        return results
    }
    
    private func prepareUpload(_ op: FilesSyncOp) -> FilesSyncUploadPreparation {
        let localURL = FilesSyncPolicy.localURL(relativePath: op.relativePath)
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            Log.debug("[iCloud Sync] upload skipped, local file gone \(op.relativePath)")
            return .done
        }
        let snapshot: (url: URL, fingerprint: FilesSyncFingerprint)
        do {
            snapshot = try FilesSyncStaging.snapshot(of: localURL)
        } catch {
            return .failed(error)
        }
        // Package updates can replace a file with another of the same size and source timestamp.
        let digest = FolderROM.rootPath(containing: op.relativePath) == nil && PSVTitle.root(of: op.relativePath) == nil
            ? FilesSyncIndex.hash(relativePath: op.relativePath, local: snapshot.fingerprint, url: snapshot.url)
            : (try? FilesSyncHasher.sha256(of: snapshot.url))
        guard let sha256 = digest else {
            try? FileManager.default.removeItem(at: snapshot.url)
            return .failed(CocoaError(.fileReadUnknown))
        }
        if let expected = withLock({ romExclusion.vitaHashes[op.relativePath] }), expected != sha256 {
            try? FileManager.default.removeItem(at: snapshot.url)
            return .done
        }
        let current = FilesSyncCloudMirror.entry(for: op.relativePath)
        if let current, !current.isSupported {
            try? FileManager.default.removeItem(at: snapshot.url)
            markNeedsAppUpdate()
            return .done
        }
        if let current, current.state == .present, current.sha256 == sha256 {
            // Another device (or an earlier attempt) already sent these bytes.
            try? FileManager.default.removeItem(at: snapshot.url)
            var synced = snapshot.fingerprint
            synced.hash = sha256
            FilesSyncIndex.recordSynced(relativePath: op.relativePath, fingerprint: synced, generation: current.generation)
            Log.debug("[iCloud Sync] upload deduped \(op.relativePath)")
            return .done
        }
        let request = FilesSyncCloudTransfer.UploadRequest(path: op.relativePath,
                                                           snapshot: snapshot.url,
                                                           sha256: sha256,
                                                           fingerprint: snapshot.fingerprint,
                                                           generation: (current?.generation ?? 0) + 1,
                                                           base: FilesSyncCloudRecord.record(fromSystemFields: current?.systemFields))
        return .ready(request, previous: current)
    }
    
    private func runLargeUpload(_ op: FilesSyncOp,
                                request: FilesSyncCloudTransfer.UploadRequest,
                                previous: FilesSyncCloudEntry?,
                                session: Int) async -> Bool {
        let total = request.fingerprint.size
        publish {
            $0.currentFileName = op.relativePath
            $0.bytesTransferred = 0
            $0.bytesTotal = total
        }
        do {
            let record = try await transfer.uploadLarge(request, options: transferOptions(for: [op])) { [weak self] sent in
                self?.publish { $0.bytesTransferred = sent }
            }
            await finishUpload(request, record: record, previous: previous)
            Log.debug("[iCloud Sync] Uploaded large \(op.relativePath) bytes=\(total)")
            return true
        } catch let aborted as FilesSyncUploadAborted {
            await resolveAbortedUpload(request, previous: previous, saved: aborted.savedRecord)
            return true
        } catch {
            if FilesSyncCloudFailure.isCancellation(error) {
                Log.debug("[iCloud Sync] upload aborted \(op.relativePath)")
                return true
            }
            return await handleFailure(op, error, session: session)
        }
    }
    
    /// Drops an upload that was cancelled before it became the cloud copy.
    /// A save that finished anyway replaces a previous copy, so that one is kept and published.
    private func resolveAbortedUpload(_ request: FilesSyncCloudTransfer.UploadRequest,
                                      previous: FilesSyncCloudEntry?,
                                      saved: CKRecord?) async {
        if let saved, previous?.state == .present {
            await finishUpload(request, record: saved, previous: previous)
            Log.debug("[iCloud Sync] aborted upload already finished, kept \(request.path)")
            return
        }
        var ids = saved.map { [$0.recordID] } ?? []
        let partCount = FilesSyncCloudSchema.partCount(for: request.fingerprint.size)
        if partCount > 0 {
            ids.append(contentsOf: (0..<partCount).map {
                FilesSyncCloudSchema.partRecordID(path: request.path, sha256: request.sha256, index: $0)
            })
        }
        if !ids.isEmpty {
            await transfer.deleteRecords(ids)
        }
        Log.debug("[iCloud Sync] discarded aborted upload \(request.path)")
    }
    
    private func finishUpload(_ request: FilesSyncCloudTransfer.UploadRequest, record: CKRecord, previous: FilesSyncCloudEntry?) async {
        FilesSyncCloudMirror.upsert(record)
        var synced = request.fingerprint
        synced.hash = request.sha256
        FilesSyncIndex.recordSynced(relativePath: request.path, fingerprint: synced, generation: request.generation)
        noteCloudSuccess()
        // Parts of the replaced version are unreachable now.
        if let previous, previous.sha256 != request.sha256 {
            let stale = FilesSyncCloudSchema.partRecordIDs(for: previous)
            if !stale.isEmpty {
                await transfer.deleteRecords(stale)
                FilesSyncCloudMirror.removeParts(stale)
            }
        }
    }
    
    private func runTombstones(_ ops: [FilesSyncOp], session: Int) async -> [String: Bool] {
        var results: [String: Bool] = [:]
        var items: [(op: FilesSyncOp, state: FilesSyncCloudState, generation: Int, base: CKRecord?, previous: FilesSyncCloudEntry)] = []
        for op in ops {
            let state: FilesSyncCloudState = op.tombstoneReason == .excluded ? .excluded : .deleted
            guard let current = FilesSyncCloudMirror.entry(for: op.relativePath) else {
                // Never reached the cloud, so there is nothing to tombstone.
                finishTombstoneLocally(op.relativePath, state: state, generation: nil)
                results[op.relativePath] = true
                continue
            }
            if !current.isSupported {
                markNeedsAppUpdate()
                results[op.relativePath] = true
                continue
            }
            if current.state == state {
                finishTombstoneLocally(op.relativePath, state: state, generation: current.generation)
                results[op.relativePath] = true
                continue
            }
            items.append((op, state, current.generation + 1, FilesSyncCloudRecord.record(fromSystemFields: current.systemFields), current))
        }
        guard !items.isEmpty else { return results }
        do {
            let byPath = try await transfer.writeTombstones(items.map {
                (path: $0.op.relativePath, state: $0.state, generation: $0.generation, base: $0.base)
            }, options: FilesSyncTransferOptions())
            var staleParts: [CKRecord.ID] = []
            for item in items {
                switch byPath[item.op.relativePath] {
                case .success(let record)?:
                    FilesSyncCloudMirror.upsert(record)
                    finishTombstoneLocally(item.op.relativePath, state: item.state, generation: item.generation)
                    staleParts.append(contentsOf: FilesSyncCloudSchema.partRecordIDs(for: item.previous))
                    results[item.op.relativePath] = true
                    Log.debug("[iCloud Sync] Tombstoned \(item.state.debugLabel) gen=\(item.generation) \(item.op.relativePath)")
                case .failure(let error)?:
                    results[item.op.relativePath] = await handleFailure(item.op, error, session: session)
                case nil:
                    results[item.op.relativePath] = await handleFailure(item.op, FilesSyncCloudError.missingResult, session: session)
                }
            }
            noteCloudSuccess()
            if !staleParts.isEmpty {
                await transfer.deleteRecords(staleParts)
                FilesSyncCloudMirror.removeParts(staleParts)
            }
        } catch {
            for item in items {
                results[item.op.relativePath] = await handleFailure(item.op, error, session: session)
            }
        }
        return results
    }
    
    private func finishTombstoneLocally(_ relativePath: String, state: FilesSyncCloudState, generation: Int?) {
        if let generation {
            FilesSyncIndex.setAppliedGeneration(relativePath, generation)
        }
        if state == .deleted {
            FilesSyncIndex.removeFile(relativePath)
        }
    }
    
    private func runDownload(_ op: FilesSyncOp, session: Int) async -> Bool {
        if let early = precheck(op) { return early }
        guard let entry = FilesSyncCloudMirror.entry(for: op.relativePath), entry.hasPayload else { return true }
        guard entry.isSupported else {
            markNeedsAppUpdate()
            return true
        }
        let localURL = FilesSyncPolicy.localURL(relativePath: op.relativePath)
        publish {
            $0.currentFileName = op.relativePath
            $0.bytesTransferred = 0
            $0.bytesTotal = entry.size
        }
        let staging = FilesSyncStaging.makeURL(suffix: "-" + localURL.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            try await transfer.download(entry, to: staging, options: transferOptions(for: [op])) { [weak self] received in
                self?.publish { $0.bytesTransferred = received }
            }
            if FolderROM.rootPath(containing: op.relativePath) != nil || PSVTitle.root(of: op.relativePath) != nil {
                guard isStarted, !isROMExcluded(op.relativePath),
                      FilesSyncCloudMirror.entry(for: op.relativePath)?.sha256 == entry.sha256 else { return true }
                try FolderROM.checkPath(localURL, under: URL(fileURLWithPath: R.Path.Document))
            }
            if let root = PSVTitle.root(of: op.relativePath) {
                guard PSVTitle.live(in: Database.realm).contains(where: { $0.roots.contains(root) }) else { return true }
                if let expected = withLock({ romExclusion.vitaHashes[op.relativePath] }), expected != entry.sha256 { return true }
            }
            try install(staging, entry: entry, at: localURL, isConflict: op.isConflict)
            if op.relativePath.hasPrefix(PSVTitle.core + "/ManicTitles/") ||
                (op.relativePath.hasPrefix(PSVTitle.ux + "/app/") && op.relativePath.hasSuffix("/sce_sys/param.sfo")
                    && withLock({ romExclusion.vitaHashes[op.relativePath] == nil })) {
                requestVitaReconcile()
            }
            noteCloudSuccess()
            Log.debug("[iCloud Sync] Downloaded \(op.relativePath) gen=\(entry.generation)")
            return true
        } catch {
            return await handleFailure(op, error, session: session)
        }
    }
    
    /// Swaps verified bytes into Documents. A local copy that differs from what this device
    /// last synced is kept as the conflict loser first.
    private func install(_ staging: URL, entry: FilesSyncCloudEntry, at localURL: URL, isConflict: Bool) throws {
        if FileManager.default.fileExists(atPath: localURL.path),
           localDiffersFromSynced(localURL, relativePath: entry.path, expected: entry.sha256, isConflict: isConflict) {
            preserveLocalLoser(localURL: localURL, relativePath: entry.path)
        }
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: entry.mtime)], ofItemAtPath: staging.path)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FilesSyncIO.coordinateLocalReplace(from: staging, to: localURL)
        if var fingerprint = FilesSyncIndex.fingerprint(for: localURL) {
            fingerprint.hash = entry.sha256
            FilesSyncIndex.recordSynced(relativePath: entry.path, fingerprint: fingerprint, generation: entry.generation)
        }
    }
    
    private func localDiffersFromSynced(_ localURL: URL, relativePath: String, expected: String?, isConflict: Bool) -> Bool {
        guard let local = FilesSyncIndex.fingerprint(for: localURL) else { return false }
        if !isConflict, let ledger = FilesSyncIndex.store.files[relativePath]?.fingerprint,
           ledger.size == local.size, abs(ledger.mtime - local.mtime) < 2 {
            // Unchanged since the last sync: the cloud simply moved ahead.
            return false
        }
        return FilesSyncIndex.hash(relativePath: relativePath, local: local, url: localURL) != expected
    }
    
    private func runDeleteLocal(_ op: FilesSyncOp) -> Bool {
        let entry = FilesSyncCloudMirror.entry(for: op.relativePath)
        // The record may have come back since the decision; never delete a live file.
        if let entry, entry.state != .deleted { return true }
        let localURL = FilesSyncPolicy.localURL(relativePath: op.relativePath)
        if FolderROM.rootPath(containing: op.relativePath) != nil || PSVTitle.root(of: op.relativePath) != nil {
            do { try FolderROM.checkPath(localURL, under: URL(fileURLWithPath: R.Path.Document)) }
            catch { return false }
        }
        try? FileManager.safeRemoveItem(at: localURL)
        if let root = PSVTitle.root(of: op.relativePath) {
            PSVTitle.pruneEmptyParents(of: localURL, root: root)
        }
        FilesSyncIndex.removeFile(op.relativePath)
        if let entry {
            FilesSyncIndex.setAppliedGeneration(op.relativePath, entry.generation)
        }
        Log.debug("[iCloud Sync] Deleted local \(op.relativePath)")
        return true
    }
    
    private func runLegacyImport(_ op: FilesSyncOp, session: Int) async -> Bool {
        if let early = precheck(op) { return early }
        guard FilesSyncLegacyDrive.isActive,
              let drive = withLock({ legacyInventory?[op.relativePath] }) else { return true }
        let localURL = FilesSyncPolicy.localURL(relativePath: op.relativePath)
        if FileManager.default.fileExists(atPath: localURL.path), let local = FilesSyncIndex.fingerprint(for: localURL) {
            let store = FilesSyncIndex.store
            let baseline = store.legacyBaseline[op.relativePath]?.fingerprint ?? store.files[op.relativePath]?.fingerprint
            let localChanged = baseline.map { !(local.size == $0.size && abs(local.mtime - $0.mtime) < 2) } ?? true
            if localChanged {
                preserveLocalLoser(localURL: localURL, relativePath: op.relativePath)
            }
        }
        publish { $0.currentFileName = op.relativePath }
        do {
            try await io.download(relativePath: op.relativePath, localURL: localURL)
            FilesSyncIndex.markLegacyImported(op.relativePath, drive: drive)
            withLock { _ = legacyPending.remove(op.relativePath) }
            Log.debug("[iCloud Sync] Imported from legacy Drive \(op.relativePath)")
            enqueueChange(relativePath: op.relativePath)
            return true
        } catch {
            Log.debug("[iCloud Sync] legacy Drive import failed \(op.relativePath) retry=\(op.retries): \(error)")
            try? await Task.sleep(nanoseconds: 400_000_000)
            return retryOrDrop(op, drainGeneration: session)
        }
    }
    
    /// Maps a CloudKit failure onto the queue. Returns true when the op is finished.
    private func handleFailure(_ op: FilesSyncOp, _ error: Error, session: Int) async -> Bool {
        if FilesSyncCloudFailure.isCancellation(error) || error is FilesSyncUploadAborted {
            Log.debug("[iCloud Sync] upload aborted \(op.relativePath)")
            return true
        }
        if let local = error as? FilesSyncCloudError, local == .fileBusy {
            // A core is still writing this file; try again shortly from a fresh snapshot.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            return retryOrDrop(op, drainGeneration: session)
        }
        let failure = FilesSyncCloudFailure.classify(error)
        Log.debug("[iCloud Sync] \(op.kind) failed \(op.relativePath) retry=\(op.retries): \(error)")
        switch failure {
        case .serverRecordChanged(let server):
            guard let server else {
                requestCloudFetch(reason: "conflict")
                return retryOrDrop(op, drainGeneration: session)
            }
            FilesSyncCloudMirror.upsert(server)
            if op.kind == .upload {
                // Equal hashes adopt the server copy; a real difference becomes a conflict.
                redecide(op.relativePath)
                return true
            }
            return retryOrDrop(op, drainGeneration: session)
        case .unknownItem:
            if op.kind == .upload || op.kind == .deleteCloud {
                // The record is gone (pruned or reset); the next attempt creates it fresh.
                FilesSyncCloudMirror.remove(relativePath: op.relativePath)
                return retryOrDrop(op, drainGeneration: session)
            }
            requestCloudFetch(reason: "missing record")
            return true
        case .staleRecord:
            requestCloudFetch(reason: "stale record")
            return true
        case .quotaExceeded:
            holdUploadsForQuota()
            parkAfterFailure(op)
            return true
        case .network:
            setBlocked(.network)
            parkAfterFailure(op)
            return true
        case .notAuthenticated:
            setBlocked(.account)
            parkAfterFailure(op)
            return true
        case .zoneMissing:
            await handleZoneMissing(context: "transfer")
            return true
        case .retry(let after):
            cloudStore.backoff.push(after)
            return retryOrDrop(op, drainGeneration: session)
        case .limitExceeded, .changeTokenExpired, .other:
            // A retried upload goes out alone, which also splits an oversized batch.
            try? await Task.sleep(nanoseconds: 400_000_000)
            return retryOrDrop(op, drainGeneration: session)
        }
    }
    
    /// Parks the op until the network, account or quota recovers, unless a newer op replaced it.
    private func parkAfterFailure(_ op: FilesSyncOp) {
        guard withLock({ pending[op.relativePath]?.token == op.token }) else { return }
        deferForLater(op)
        schedulePersistQueuedOps()
    }
    
    private func retryOrDrop(_ op: FilesSyncOp, drainGeneration session: Int) -> Bool {
        let keepQueued = withLock { () -> Bool in
            guard drainGeneration == session else { return false }
            if let current = pending[op.relativePath], current.token != op.token {
                return true
            }
            if op.retries < maxRetries {
                var retry = op
                retry.retries += 1
                pending[op.relativePath] = retry
                return true
            }
            var stored = op
            stored.retries = 0
            if pending[op.relativePath]?.token == op.token {
                pending[op.relativePath] = nil
            }
            deferred[op.relativePath] = stored
            return false
        }
        if keepQueued {
            if withLock({ pending[op.relativePath]?.token == op.token }) {
                Log.debug("[iCloud Sync] will retry \(op.kind) \(op.relativePath) (\(op.retries + 1)/\(maxRetries))")
            }
            return false
        }
        if withLock({ drainGeneration == session && deferred[op.relativePath] != nil }) {
            schedulePersistQueuedOps()
            Log.debug("[iCloud Sync] deferred \(op.kind) \(op.relativePath) after \(op.retries) retries")
        }
        return true
    }
    
    private func loadDeferredFromDisk() {
        var ops = FilesSyncIndex.loadPending()
        if !FilesSyncLegacyDrive.isActive {
            ops = ops.filter { $0.value.kind != .legacyImport }
        }
        guard !ops.isEmpty else { return }
        withLock {
            for (path, op) in ops {
                if pending[path] == nil {
                    deferred[path] = op
                }
            }
        }
        Log.debug("[iCloud Sync] loaded deferred from disk count=\(ops.count) \(queueSummary())")
    }
    
    private func flushDeferredOps(reason: String) {
        guard isBootstrapped else { return }
        let ops: [FilesSyncOp] = withLock {
            let values = Array(deferred.values)
            deferred.removeAll()
            return values
        }
        guard !ops.isEmpty else {
            Log.debug("[iCloud Sync] flush deferred skipped (\(reason)): empty")
            return
        }
        Log.debug("[iCloud Sync] flush deferred (\(reason)) count=\(ops.count)")
        for var op in ops {
            op.retries = 0
            op.token = 0
            enqueue(op)
        }
        schedulePersistQueuedOps()
    }
    
    private func persistQueuedOps() {
        cancelScheduledPersist()
        let snapshot: [String: FilesSyncOp] = withLock {
            var all = deferred
            for (path, op) in pending {
                all[path] = op
            }
            return all
        }
        FilesSyncIndex.savePending(snapshot)
    }
    
    /// The queue is re-encoded in full on every save, so writing once per enqueue is O(N²)
    /// across a large import. Coalesce into one write per second instead.
    private func schedulePersistQueuedOps() {
        let work: DispatchWorkItem? = withLock {
            if persistWorkItem != nil { return nil }
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.withLock { self.persistWorkItem = nil }
                self.persistQueuedOps()
            }
            persistWorkItem = item
            return item
        }
        guard let work else { return }
        persistQueue.asyncAfter(deadline: .now() + 1, execute: work)
    }
    
    private func cancelScheduledPersist() {
        let item = withLock { () -> DispatchWorkItem? in
            let value = persistWorkItem
            persistWorkItem = nil
            return value
        }
        item?.cancel()
    }
    
    private func waitUntilIdle() async {
        while isStarted {
            if withLock({ pausedForGameplay }) {
                Log.debug("[iCloud Sync] waitUntilIdle stopped (gameplay paused)")
                return
            }
            let busy = withLock { drainTask != nil || !pending.isEmpty || !inFlight.isEmpty }
            if !busy { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }
    
    private func preserveLocalLoser(localURL: URL, relativePath: String) {
        if FilesSyncPolicy.isImmutableResource(relativePath: relativePath) {
            let sibling = FilesSyncIndex.conflictSiblingURL(for: localURL)
            try? FileManager.safeCopyItem(at: localURL, to: sibling, shouldReplace: true)
            Log.debug("[iCloud Sync] Kept local conflict copy: \(sibling.lastPathComponent)")
        } else {
            FilesSyncIndex.backupLoser(localURL: localURL, relativePath: relativePath)
        }
    }
    
    /// Saves the cloud copy that a conflicting local upload is about to replace.
    private func preserveCloudLoser(_ entry: FilesSyncCloudEntry, localSHA256: String, options: FilesSyncTransferOptions) async {
        guard entry.hasPayload, entry.isSupported, entry.sha256 != localSHA256 else { return }
        let localURL = FilesSyncPolicy.localURL(relativePath: entry.path)
        let destination: URL
        if FilesSyncPolicy.isImmutableResource(relativePath: entry.path) {
            destination = FilesSyncIndex.conflictSiblingURL(for: localURL)
        } else {
            try? FileManager.default.createDirectory(atPath: R.Path.FilesSyncConflicts, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970)
            destination = URL(fileURLWithPath: R.Path.FilesSyncConflicts)
                .appendingPathComponent("cloud_\(stamp)_\(entry.path.replacingOccurrences(of: "/", with: "_"))")
        }
        let staging = FilesSyncStaging.makeURL(suffix: "-" + localURL.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            try await transfer.download(entry, to: staging, options: options)
            try FileManager.safeMoveItem(at: staging, to: destination, shouldReplace: true)
            Log.debug("[iCloud Sync] Kept cloud conflict copy: \(destination.lastPathComponent)")
        } catch {
            Log.debug("[iCloud Sync] cloud conflict copy failed \(entry.path): \(error)")
        }
    }
    
    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
    
    private func localSize(_ relativePath: String) -> Int64 {
        let url = FilesSyncPolicy.localURL(relativePath: relativePath)
        return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
    }
    
    /// Rebuilds the ROM snapshot and limits from Realm. Callers must be off the main thread.
    private func refreshROMExclusion() {
        let revision = withLock { exclusionRevision }
        let snapshot = FilesSyncPolicy.romExclusionSnapshot()
        let limits = FilesSyncPolicy.romTransferLimits()
        withLock {
            romExclusion = snapshot
            romLimits = limits
            // A newer disable happened while Realm was being read; leave the revision open
            // so the upload abort stays in force until the next snapshot.
            if exclusionRevision == revision {
                exclusionRevisionApplied = revision
            }
        }
        Log.debug("[iCloud Sync] ROM exclusion files=\(snapshot.files.count) prefixes=\(snapshot.prefixes.count) wifiOnly=\(limits.wifiOnly) sizeLimit=\(limits.sizeLimit)")
        if !snapshot.files.isEmpty {
            Log.debug("[iCloud Sync] ROM excluded files: \(snapshot.files.sorted().prefix(10).joined(separator: ", "))")
        }
    }
    
    private func isROMExcluded(_ relativePath: String) -> Bool {
        withLock { romExclusion.contains(relativePath) }
    }
    
    /// ROM transfers follow the Wi-Fi-only switch at the CloudKit level too.
    private func transferOptions(for ops: [FilesSyncOp]) -> FilesSyncTransferOptions {
        let (exclusion, limits) = withLock { (romExclusion, romLimits) }
        var options = FilesSyncTransferOptions()
        if limits.wifiOnly, ops.contains(where: { exclusion.isROM($0.relativePath) }) {
            options.allowsCellular = false
        }
        return options
    }
    
    // MARK: - Blocked state
    
    private func setBlocked(_ reason: FilesSyncProgress.BlockedReason) {
        publish {
            // A deleted zone outranks everything until the user decides.
            if $0.blockedReason == .zoneDeleted { return }
            $0.blockedReason = reason
        }
    }
    
    private func clearBlocked(_ reasons: Set<FilesSyncProgress.BlockedReason>) {
        let current = withLock { _progress.blockedReason }
        guard let current, reasons.contains(current) else { return }
        publish {
            $0.blockedReason = nil
            if $0.phase == .unavailable { $0.phase = .idle }
        }
    }
    
    private func noteCloudSuccess() {
        clearBlocked([.network, .account])
    }
    
    private func holdUploadsForQuota() {
        withLock { uploadsHeldForQuota = true }
        setBlocked(.quotaExceeded)
    }
    
    private func clearQuotaHold() {
        let wasHeld = withLock { () -> Bool in
            let value = uploadsHeldForQuota
            uploadsHeldForQuota = false
            return value
        }
        if wasHeld {
            clearBlocked([.quotaExceeded])
        }
    }
    
    private func markNeedsAppUpdate() {
        guard !withLock({ _progress.needsAppUpdate }) else { return }
        publish { $0.needsAppUpdate = true }
    }
    
    // MARK: - ROM Transfer Limits
    
    private enum ROMTransferBlock {
        case metered
        case sizeLimit
        
        var label: String {
            switch self {
            case .metered: return "ROM sync limited to Wi-Fi"
            case .sizeLimit: return "ROM over size limit"
            }
        }
    }
    
    /// ROM-only gate. Saves, skins and settings are never held back, and an explicit
    /// `ensureLocal` bypasses this because it does not go through the queue.
    private func romTransferBlockReason(for op: FilesSyncOp) -> ROMTransferBlock? {
        let (exclusion, limits, unmetered) = withLock { (romExclusion, romLimits, networkUnmetered) }
        guard exclusion.isROM(op.relativePath) else { return nil }
        if limits.wifiOnly, !unmetered { return .metered }
        guard limits.sizeLimit > 0 else { return nil }
        return limits.exceedsSize(exclusion.transferSize(op.relativePath, fallback: payloadBytes(for: op))) ? .sizeLimit : nil
    }
    
    private func payloadBytes(for op: FilesSyncOp) -> Int64 {
        if op.payloadBytes > 0 { return op.payloadBytes }
        if op.kind == .download, let cloud = FilesSyncCloudMirror.entry(for: op.relativePath) {
            return cloud.size
        }
        if op.kind == .legacyImport, let drive = withLock({ legacyInventory?[op.relativePath] }) {
            return drive.size
        }
        return localSize(op.relativePath)
    }
    
    /// Metered state from the path monitor. Only ROM transfers react to it.
    func updateNetworkMetering(unmetered: Bool) {
        let becameUnmetered = withLock { () -> Bool in
            let changed = networkUnmetered != unmetered
            networkUnmetered = unmetered
            return changed && unmetered
        }
        guard becameUnmetered, isStarted else { return }
        Log.debug("[iCloud Sync] network became unmetered, releasing held ROM transfers")
        enqueueWork("unmetered") { [weak self] in
            self?.flushDeferredOps(reason: "unmetered")
            self?.pump()
        }
    }
    
    /// The user changed the Wi-Fi-only switch or the size ceiling. Held ROM transfers
    /// must be re-evaluated with the new snapshot. A ROM that the new ceiling excludes
    /// stops immediately, including one that is already uploading.
    func handleROMLimitsChange() {
        guard isStarted else { return }
        Log.debug("[iCloud Sync] ROM transfer limits changed")
        let limits = FilesSyncPolicy.romTransferLimits()
        withLock { romLimits = limits }
        abortBlockedUploads()
        enqueueWork("romLimits") { [weak self] in
            guard let self else { return }
            self.refreshROMExclusion()
            self.abortBlockedUploads()
            self.flushDeferredOps(reason: "romLimits")
            await self.reconcile(full: true)
        }
    }
    
    /// ROM sync was turned off for one or more games. Refreshes the snapshot so later
    /// decisions skip those files, and aborts any upload the URL pass did not name.
    func noteROMExclusionChanged() {
        guard isStarted else { return }
        enqueueWork("romExclusion") { [weak self] in
            guard let self else { return }
            self.refreshROMExclusion()
            self.abortBlockedUploads()
            self.schedulePersistQueuedOps()
        }
    }
    
    /// Stops uploads of these Documents paths, including files inside a directory ROM.
    /// Partial CloudKit parts are deleted by the upload that was in flight.
    func abortUploads(at urls: [URL]) {
        guard isStarted else { return }
        // Close the window before the snapshot refresh: a reconcile already in decide
        // must not clear the abort and start the upload again.
        withLock { exclusionRevision += 1 }
        let roots = urls.compactMap { FilesSyncPolicy.documentsRelativePath(from: $0) }
        guard !roots.isEmpty else { return }
        let paths = Set(uploadOps().map(\.relativePath).filter { path in
            roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        })
        cancelUploads(paths)
    }
    
    /// Stops queued and in-flight ROM uploads that the current exclusion list or size ceiling rejects.
    private func abortBlockedUploads() {
        let paths = Set(uploadOps().filter { shouldAbortUpload($0) }.map(\.relativePath))
        cancelUploads(paths)
    }
    
    private func cancelUploads(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        withLock {
            for path in paths {
                if pending[path]?.kind == .upload { pending[path] = nil }
                if deferred[path]?.kind == .upload { deferred[path] = nil }
            }
        }
        transfer.cancelUploads(paths)
        schedulePersistQueuedOps()
        Log.debug("[iCloud Sync] aborted ROM uploads count=\(paths.count) \(paths.sorted().joined(separator: ", "))")
    }
    
    private func uploadOps() -> [FilesSyncOp] {
        withLock {
            var seen = Set<String>()
            var result: [FilesSyncOp] = []
            func collect(_ ops: Dictionary<String, FilesSyncOp>.Values) {
                for op in ops where op.kind == .upload {
                    guard seen.insert(op.relativePath).inserted else { continue }
                    result.append(op)
                }
            }
            collect(pending.values)
            collect(deferred.values)
            collect(inFlight.values)
            return result
        }
    }
    
    private func shouldAbortUpload(_ op: FilesSyncOp) -> Bool {
        if isROMExcluded(op.relativePath) { return true }
        let (exclusion, limits) = withLock { (romExclusion, romLimits) }
        guard limits.sizeLimit > 0, exclusion.isROM(op.relativePath) else { return false }
        let bytes = op.payloadBytes > 0 ? op.payloadBytes : localSize(op.relativePath)
        return limits.exceedsSize(exclusion.transferSize(op.relativePath, fallback: bytes))
    }
    
    private func enqueueWork(_ name: String, _ body: @escaping () async -> Void) {
        lock.lock()
        let previous = workTail
        let generation = workGeneration
        let next = Task.detached(priority: .utility) { [weak self] in
            await previous.value
            guard let self, self.withLock({ self.started && self.workGeneration == generation }) else { return }
            Log.debug("[iCloud Sync] work begin: \(name) main=\(Thread.isMainThread)")
            await body()
            Log.debug("[iCloud Sync] work end: \(name)")
        }
        workTail = next
        lock.unlock()
    }
    
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
    
    private func queueSummary() -> String {
        withLock {
            "pending=\(pending.count) deferred=\(deferred.count) inFlight=\(inFlight.count) draining=\(drainTask != nil)"
        }
    }
    
    private func describe(_ fingerprint: FilesSyncFingerprint?) -> String {
        guard let fingerprint else { return "nil" }
        return "size=\(fingerprint.size) mtime=\(Int(fingerprint.mtime))"
    }
    
    private func publishIdle() {
        publish {
            $0.phase = .idle
            $0.completedCount = 0
            $0.totalCount = 0
            $0.bytesTransferred = 0
            $0.bytesTotal = 0
            $0.currentFileName = nil
        }
    }
    
    /// After a failed fetch, leave the progress bar alone if transfers are still running.
    private func publishIdleIfQuiet() {
        let quiet = withLock { pending.isEmpty && inFlight.isEmpty && drainTask == nil }
        if quiet {
            publishIdle()
        }
    }
    
    /// Single writer for `_progress`. Drain and the work chain run concurrently,
    /// so the read-modify-write must happen under the lock.
    private func publish(_ update: (inout FilesSyncProgress) -> Void) {
        let result = withLock { () -> (next: FilesSyncProgress, describe: Bool, post: Bool) in
            var next = _progress
            update(&next)
            let phaseChanged = next.phase != _progress.phase
            let stateChanged = next.blockedReason != _progress.blockedReason || next.needsAppUpdate != _progress.needsAppUpdate
            let describe = phaseChanged
                || stateChanged
                || next.currentFileName != _progress.currentFileName
                || next.totalCount != _progress.totalCount
            _progress = next
            let now = Date().timeIntervalSince1970
            var post = false
            if phaseChanged || stateChanged || next.phase == .idle || now - lastProgressPostedAt >= 0.25 {
                lastProgressPostedAt = now
                post = true
            }
            return (next, describe, post)
        }
        if result.describe {
            Log.debug("[iCloud Sync] progress phase=\(result.next.phase.rawValue) file=\(result.next.currentFileName ?? "-") completed=\(result.next.completedCount)/\(result.next.totalCount) blocked=\(result.next.blockedReason?.rawValue ?? "-")")
        }
        guard result.post else { return }
        let next = result.next
        onProgress?(next)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: R.NotificationName.iCloudDriveSyncChange, object: next)
        }
    }
}
