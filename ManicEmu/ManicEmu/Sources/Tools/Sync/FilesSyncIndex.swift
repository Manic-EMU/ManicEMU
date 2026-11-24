//
//  FilesSyncIndex.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/9/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import CloudKit
import Device

struct FilesSyncFingerprint: Codable, Equatable {
    var size: Int64
    var mtime: TimeInterval
    /// Full SHA-256 hex. Only known after a transfer or an explicit hash.
    var hash: String?
    
    func matches(_ other: FilesSyncFingerprint) -> Bool {
        if size != other.size { return false }
        if let hash, let otherHash = other.hash {
            return hash == otherHash
        }
        return abs(mtime - other.mtime) < 2
    }
    
    /// Size (and hash when both are known) is the real identity; mtime can be restamped.
    func samePayload(_ other: FilesSyncFingerprint) -> Bool {
        if size != other.size { return false }
        if let hash, let otherHash = other.hash {
            return hash == otherHash
        }
        return true
    }
}

enum FilesSyncTombstone {
    enum Reason: String, Codable {
        case deleted
        case excluded
    }
}

struct FilesSyncIndexStore: Codable {
    var files: [String: FilesSyncLedgerEntry] = [:]
    var lastFullScan: TimeInterval?
    /// Last record generation applied on this device.
    var appliedGenerations: [String: Int] = [:]
    /// Legacy iCloud Drive fingerprint already considered for import, so an unchanged Drive copy
    /// is not pulled again.
    var legacyImported: [String: FilesSyncFingerprint] = [:]
    /// Pre-upgrade ledger rows. A Drive copy that still matches one is what this device synced last.
    var legacyBaseline: [String: FilesSyncLedgerEntry] = [:]
    /// Last legacy delete intent generation applied on this device.
    var legacyApplied: [String: Int] = [:]
    var legacySeeded = false
    
    init() {}
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        files = try container.decodeIfPresent([String: FilesSyncLedgerEntry].self, forKey: .files) ?? [:]
        lastFullScan = try container.decodeIfPresent(TimeInterval.self, forKey: .lastFullScan)
        appliedGenerations = try container.decodeIfPresent([String: Int].self, forKey: .appliedGenerations) ?? [:]
        legacyImported = try container.decodeIfPresent([String: FilesSyncFingerprint].self, forKey: .legacyImported) ?? [:]
        legacyBaseline = try container.decodeIfPresent([String: FilesSyncLedgerEntry].self, forKey: .legacyBaseline) ?? [:]
        legacyApplied = try container.decodeIfPresent([String: Int].self, forKey: .legacyApplied) ?? [:]
        legacySeeded = try container.decodeIfPresent(Bool.self, forKey: .legacySeeded) ?? false
    }
}

struct FilesSyncLedgerEntry: Codable {
    var fingerprint: FilesSyncFingerprint
    var lastSyncedAt: TimeInterval
}

struct FilesSyncPendingStore: Codable {
    var ops: [String: FilesSyncOp] = [:]
}

/// Per-device ledger: what this device last synced for each path.
enum FilesSyncIndex {
    private static let lock = NSLock()
    private static var _store = FilesSyncIndexStore()
    
    static var store: FilesSyncIndexStore {
        lock.lock()
        defer { lock.unlock() }
        return _store
    }
    
    static func modify(_ body: (inout FilesSyncIndexStore) -> Void) {
        lock.lock()
        body(&_store)
        lock.unlock()
    }
    
    static func reset() {
        modify { $0 = FilesSyncIndexStore() }
        try? FileManager.default.removeItem(atPath: R.Path.FilesSyncIndex)
        try? FileManager.default.removeItem(atPath: R.Path.FilesSyncPending)
        save()
        Log.debug("[iCloud Sync] ledger reset")
    }
    
    static func load() {
        try? FileManager.default.createDirectory(atPath: R.Path.FilesSync, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: URL(fileURLWithPath: R.Path.FilesSyncIndex)),
           let decoded = try? JSONDecoder().decode(FilesSyncIndexStore.self, from: data) {
            modify { $0 = decoded }
            Log.debug("[iCloud Sync] ledger loaded files=\(decoded.files.count) applied=\(decoded.appliedGenerations.count) lastFullScan=\(decoded.lastFullScan.map { String(Int($0)) } ?? "nil")")
        } else {
            modify { $0 = FilesSyncIndexStore() }
            Log.debug("[iCloud Sync] ledger missing, starting empty")
        }
    }
    
    static func save() {
        try? FileManager.default.createDirectory(atPath: R.Path.FilesSync, withIntermediateDirectories: true)
        let snapshot = store
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: URL(fileURLWithPath: R.Path.FilesSyncIndex), options: .atomic)
        }
    }
    
    /// Copies the iCloud Drive era ledger into the legacy baseline once, and drops the old queue:
    /// its ops targeted iCloud Drive and mean nothing to CloudKit.
    static func seedLegacyBaselineIfNeeded() {
        guard !store.legacySeeded else { return }
        var baseline: [String: FilesSyncLedgerEntry] = [:]
        var applied: [String: Int] = [:]
        if let data = try? Data(contentsOf: URL(fileURLWithPath: R.Path.FilesSyncLegacyIndex)),
           let legacy = try? JSONDecoder().decode(FilesSyncIndexStore.self, from: data) {
            baseline = legacy.files
            applied = legacy.appliedGenerations
        }
        modify {
            $0.legacyBaseline = baseline
            $0.legacyApplied = applied
            $0.legacySeeded = true
        }
        try? FileManager.default.removeItem(atPath: R.Path.FilesSyncLegacyPending)
        save()
        Log.debug("[iCloud Sync] legacy baseline seeded files=\(baseline.count) applied=\(applied.count)")
    }
    
    static func loadPending() -> [String: FilesSyncOp] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: R.Path.FilesSyncPending)),
              let decoded = try? JSONDecoder().decode(FilesSyncPendingStore.self, from: data) else {
            Log.debug("[iCloud Sync] pending store empty")
            return [:]
        }
        Log.debug("[iCloud Sync] pending store loaded ops=\(decoded.ops.count)")
        return decoded.ops
    }
    
    static func savePending(_ ops: [String: FilesSyncOp]) {
        try? FileManager.default.createDirectory(atPath: R.Path.FilesSync, withIntermediateDirectories: true)
        let store = FilesSyncPendingStore(ops: ops)
        if ops.isEmpty {
            try? FileManager.default.removeItem(atPath: R.Path.FilesSyncPending)
            Log.debug("[iCloud Sync] pending store cleared")
            return
        }
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: URL(fileURLWithPath: R.Path.FilesSyncPending), options: .atomic)
            Log.debug("[iCloud Sync] pending store saved ops=\(ops.count)")
        }
    }
    
    static var needsInitialScan: Bool {
        store.lastFullScan == nil
    }
    
    /// Size and mtime only. Hashing is explicit because it reads the whole file.
    static func fingerprint(for url: URL) -> FilesSyncFingerprint? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]),
              values.isDirectory != true else { return nil }
        let size = Int64(values.fileSize ?? 0)
        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        return FilesSyncFingerprint(size: size, mtime: mtime, hash: nil)
    }
    
    /// Reuses the ledger hash while the file is unchanged since the last sync.
    static func hash(relativePath: String, local: FilesSyncFingerprint, url: URL) -> String? {
        if let ledger = store.files[relativePath]?.fingerprint, let hash = ledger.hash,
           ledger.size == local.size, abs(ledger.mtime - local.mtime) < 2 {
            return hash
        }
        return try? FilesSyncHasher.sha256(of: url)
    }
    
    static func recordSynced(relativePath: String, fingerprint: FilesSyncFingerprint, generation: Int? = nil) {
        modify {
            $0.files[relativePath] = FilesSyncLedgerEntry(fingerprint: fingerprint, lastSyncedAt: Date().timeIntervalSince1970)
            if let generation {
                $0.appliedGenerations[relativePath] = generation
            }
        }
    }
    
    static func appliedGeneration(for relativePath: String) -> Int {
        store.appliedGenerations[relativePath] ?? 0
    }
    
    static func setAppliedGeneration(_ relativePath: String, _ generation: Int) {
        modify { $0.appliedGenerations[relativePath] = generation }
    }
    
    static func removeFile(_ relativePath: String) {
        modify { $0.files[relativePath] = nil }
    }
    
    static func markFullScan() {
        modify { $0.lastFullScan = Date().timeIntervalSince1970 }
    }
    
    static func markLegacyImported(_ relativePath: String, drive: FilesSyncFingerprint) {
        modify {
            $0.legacyImported[relativePath] = drive
            $0.legacyBaseline[relativePath] = nil
        }
    }
    
    static func setLegacyApplied(_ relativePath: String, _ generation: Int) {
        modify { $0.legacyApplied[relativePath] = generation }
    }
    
    static func clearLegacyState() {
        modify {
            $0.legacyImported.removeAll()
            $0.legacyBaseline.removeAll()
            $0.legacyApplied.removeAll()
        }
        save()
    }
    
    static func backupLoser(localURL: URL, relativePath: String) {
        try? FileManager.default.createDirectory(atPath: R.Path.FilesSyncConflicts, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let dest = URL(fileURLWithPath: R.Path.FilesSyncConflicts)
            .appendingPathComponent("\(stamp)_\(relativePath.replacingOccurrences(of: "/", with: "_"))")
        try? FileManager.safeCopyItem(at: localURL, to: dest, shouldReplace: true)
        Log.debug("[iCloud Sync] Conflict backup: \(relativePath) -> \(dest.lastPathComponent)")
    }
    
    static func conflictSiblingURL(for url: URL) -> URL {
        let device = Device.version().rawValue
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        let stamp = Int(Date().timeIntervalSince1970)
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let name: String
        if ext.isEmpty {
            name = "\(base).conflict.\(device).\(stamp)"
        } else {
            name = "\(base).conflict.\(device).\(stamp).\(ext)"
        }
        return url.deletingLastPathComponent().appendingPathComponent(name)
    }
}

struct FilesSyncCloudMirrorStore: Codable {
    /// Main records keyed by Documents-relative path.
    var entries: [String: FilesSyncCloudEntry] = [:]
    /// Part records keyed by record name.
    var parts: [String: FilesSyncCloudPart] = [:]
    var changeToken: Data?
}

/// Local copy of every `ManicFile` main record's metadata, kept current with zone change tokens.
/// Replaces the iCloud Drive listing.
enum FilesSyncCloudMirror {
    private static let lock = NSLock()
    private static var _store = FilesSyncCloudMirrorStore()
    private static var pathByRecordName: [String: String] = [:]
    /// Saving before `load` would overwrite the file with an empty mirror.
    private static var loaded = false
    private static var saveWorkItem: DispatchWorkItem?
    private static let saveQueue = DispatchQueue(label: "com.aoshuang.manicemu.files-sync-mirror", qos: .utility)
    
    private static func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
    
    static func load() {
        let decoded: FilesSyncCloudMirrorStore
        if let data = try? Data(contentsOf: URL(fileURLWithPath: R.Path.FilesSyncCloudMirror)),
           let value = try? PropertyListDecoder().decode(FilesSyncCloudMirrorStore.self, from: data) {
            decoded = value
        } else {
            decoded = FilesSyncCloudMirrorStore()
        }
        withLock {
            _store = decoded
            loaded = true
            rebuildIndex()
        }
        Log.debug("[iCloud Sync] cloud mirror loaded entries=\(decoded.entries.count) parts=\(decoded.parts.count) token=\(decoded.changeToken != nil)")
    }
    
    static func save() {
        let item = withLock { () -> DispatchWorkItem? in
            let value = saveWorkItem
            saveWorkItem = nil
            return value
        }
        item?.cancel()
        guard let snapshot = withLock({ () -> FilesSyncCloudMirrorStore? in loaded ? _store : nil }) else { return }
        try? FileManager.default.createDirectory(atPath: R.Path.FilesSync, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: URL(fileURLWithPath: R.Path.FilesSyncCloudMirror), options: .atomic)
        }
    }
    
    /// The mirror is re-encoded in full, so per-transfer writes are coalesced.
    static func scheduleSave() {
        let work: DispatchWorkItem? = withLock {
            if saveWorkItem != nil { return nil }
            let item = DispatchWorkItem { save() }
            saveWorkItem = item
            return item
        }
        guard let work else { return }
        saveQueue.asyncAfter(deadline: .now() + 2, execute: work)
    }
    
    static func reset() {
        withLock {
            saveWorkItem?.cancel()
            saveWorkItem = nil
            _store = FilesSyncCloudMirrorStore()
            loaded = true
            pathByRecordName.removeAll()
        }
        try? FileManager.default.removeItem(atPath: R.Path.FilesSyncCloudMirror)
        Log.debug("[iCloud Sync] cloud mirror reset")
    }
    
    static var changeToken: CKServerChangeToken? {
        guard let data = withLock({ _store.changeToken }) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }
    
    static var isEmpty: Bool {
        withLock { _store.entries.isEmpty }
    }
    
    static var entries: [String: FilesSyncCloudEntry] {
        withLock { _store.entries }
    }
    
    static func entry(for relativePath: String) -> FilesSyncCloudEntry? {
        withLock { _store.entries[relativePath] }
    }
    
    /// Paths at or below `prefix` whose record still has content.
    static func presentPaths(matchingPrefix prefix: String) -> [String] {
        withLock {
            _store.entries.values.compactMap { entry in
                guard entry.state == .present,
                      entry.path == prefix || entry.path.hasPrefix(prefix + "/") else { return nil }
                return entry.path
            }
        }
    }
    
    /// Applies a zone fetch and returns the paths whose main record changed.
    /// `replacing` rebuilds from scratch, as after an expired token or a repair.
    static func apply(_ changes: FilesSyncZoneChanges, replacing: Bool) -> Set<String> {
        var touched = Set<String>()
        withLock {
            let previous = _store.entries
            if replacing {
                _store.entries.removeAll()
                _store.parts.removeAll()
                pathByRecordName.removeAll()
            }
            for record in changes.changed {
                switch FilesSyncCloudRecord.kind(of: record) {
                case .file:
                    guard let entry = FilesSyncCloudRecord.entry(from: record) else { continue }
                    guard FilesSyncPolicy.isAcceptableCloudPath(entry.path) else {
                        Log.debug("[iCloud Sync] rejected cloud record with unsafe path \(record.recordID.recordName)")
                        continue
                    }
                    insert(entry, recordName: record.recordID.recordName)
                    if let old = previous[entry.path], old.sameContent(as: entry), !replacing {
                        continue
                    }
                    touched.insert(entry.path)
                case .part:
                    if let part = FilesSyncCloudRecord.part(from: record) {
                        _store.parts[record.recordID.recordName] = part
                    }
                case nil:
                    continue
                }
            }
            for recordID in changes.deleted {
                let name = recordID.recordName
                if let path = pathByRecordName.removeValue(forKey: name) {
                    _store.entries[path] = nil
                    touched.insert(path)
                } else {
                    _store.parts[name] = nil
                }
            }
            if replacing {
                // A full rebuild only matters for paths whose content actually moved.
                for (path, old) in previous {
                    if let current = _store.entries[path] {
                        if old.sameContent(as: current) { touched.remove(path) }
                    } else {
                        touched.insert(path)
                    }
                }
            }
            if let token = changes.token {
                _store.changeToken = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
            }
        }
        return touched
    }
    
    /// Records what our own save produced, so the next save carries the new change tag.
    @discardableResult
    static func upsert(_ record: CKRecord) -> FilesSyncCloudEntry? {
        guard let entry = FilesSyncCloudRecord.entry(from: record),
              FilesSyncPolicy.isAcceptableCloudPath(entry.path) else { return nil }
        withLock { insert(entry, recordName: record.recordID.recordName) }
        scheduleSave()
        return entry
    }
    
    static func remove(relativePath: String) {
        withLock {
            _store.entries[relativePath] = nil
            pathByRecordName[FilesSyncCloudSchema.fileRecordID(path: relativePath).recordName] = nil
        }
        scheduleSave()
    }
    
    static func removeParts(_ recordIDs: [CKRecord.ID]) {
        withLock {
            for recordID in recordIDs { _store.parts[recordID.recordName] = nil }
        }
        scheduleSave()
    }
    
    /// Parts no current main record points at. The age guard leaves room for an upload that is
    /// still sending parts before its main record lands.
    static func orphanPartIDs(olderThan age: TimeInterval) -> [CKRecord.ID] {
        withLock {
            var live: [String: String] = [:]
            for entry in _store.entries.values where entry.partCount > 0 {
                if let sha = entry.sha256 {
                    live[FilesSyncCloudSchema.pathDigest(entry.path)] = String(sha.prefix(16))
                }
            }
            let cutoff = Date().timeIntervalSince1970 - age
            return _store.parts.compactMap { name, part in
                guard part.modifiedAt < cutoff, live[part.parentDigest] != part.sha256Prefix else { return nil }
                return CKRecord.ID(recordName: name, zoneID: FilesSyncCloudSchema.zoneID)
            }
        }
    }
    
    /// Caller holds `lock`.
    private static func insert(_ entry: FilesSyncCloudEntry, recordName: String) {
        _store.entries[entry.path] = entry
        pathByRecordName[recordName] = entry.path
    }
    
    /// Caller holds `lock`.
    private static func rebuildIndex() {
        pathByRecordName.removeAll(keepingCapacity: true)
        for entry in _store.entries.values {
            pathByRecordName[FilesSyncCloudSchema.fileRecordID(path: entry.path).recordName] = entry.path
        }
    }
}
