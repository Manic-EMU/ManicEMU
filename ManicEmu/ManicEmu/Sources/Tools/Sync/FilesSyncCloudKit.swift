//
//  FilesSyncCloudKit.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/24.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import CloudKit
import CryptoKit
import Device

/// Replica state carried by every `ManicFile` main record. Doubles as the tombstone.
enum FilesSyncCloudState: Int, Codable {
    case present = 0
    case deleted = 1
    case excluded = 2
    
    var debugLabel: String {
        switch self {
        case .present: return "present"
        case .deleted: return "deleted"
        case .excluded: return "excluded"
        }
    }
}

/// CloudKit layout for Documents files. Once deployed to Production, fields may only be added;
/// type and encryption of an existing field can never change.
enum FilesSyncCloudSchema {
    static let recordType = "ManicFile"
    static let zoneName = "ManicFilesZone"
    /// Record format, not the app version. Raise only when stored bytes change in a way older
    /// clients cannot decode; adding fields or `extras` keys does not count.
    static let formatVersion: Int64 = 1
    /// Files above this go up as `part` records so an interrupted upload resumes per part.
    static let chunkThreshold: Int64 = 128 * 1024 * 1024
    static let partSize: Int64 = 64 * 1024 * 1024
    
    enum Kind: String {
        case file
        case part
    }
    
    enum Key {
        static let v = "v"
        static let kind = "kind"
        static let path = "path"
        static let extras = "extras"
        static let state = "state"
        static let generation = "generation"
        static let size = "size"
        static let mtime = "mtime"
        static let sha256 = "sha256"
        static let device = "device"
        static let file = "file"
        static let partCount = "partCount"
        static let partSize = "partSize"
        static let parent = "parent"
        static let index = "index"
    }
    
    static let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    
    /// Listing keys. The asset is left out so a zone fetch never downloads file bytes.
    static let metadataKeys: [CKRecord.FieldKey] = [
        Key.v, Key.kind, Key.path, Key.extras, Key.state, Key.generation, Key.size, Key.mtime,
        Key.sha256, Key.device, Key.partCount, Key.partSize, Key.parent, Key.index
    ]
    
    /// File systems may hand back NFD names; record names must not depend on that.
    static func normalizedPath(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping
    }
    
    static func pathDigest(_ path: String) -> String {
        normalizedPath(path).sha256()
    }
    
    static func fileRecordID(path: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "f_" + pathDigest(path), zoneID: zoneID)
    }
    
    /// Content hash in the name keeps parts of different versions apart, which is what makes
    /// "skip parts already uploaded" safe.
    static func partRecordID(path: String, sha256: String, index: Int) -> CKRecord.ID {
        CKRecord.ID(recordName: "p_\(pathDigest(path))_\(sha256.prefix(16))_\(index)", zoneID: zoneID)
    }
    
    static func partRecordIDs(for entry: FilesSyncCloudEntry) -> [CKRecord.ID] {
        guard entry.partCount > 0, let sha256 = entry.sha256 else { return [] }
        return (0..<entry.partCount).map { partRecordID(path: entry.path, sha256: sha256, index: $0) }
    }
    
    static func partCount(for size: Int64) -> Int {
        guard size > chunkThreshold else { return 0 }
        return Int((size + partSize - 1) / partSize)
    }
}

/// Mirror row for one main record. Built from metadata only, never from the asset.
struct FilesSyncCloudEntry: Codable {
    var path: String
    var formatVersion: Int64
    var state: FilesSyncCloudState
    var generation: Int
    var size: Int64
    var mtime: TimeInterval
    var sha256: String?
    var device: String?
    var partCount: Int
    var modifiedAt: TimeInterval
    /// Archived system fields, so the next save carries the change tag for conflict detection.
    var systemFields: Data?
    
    var isSupported: Bool { formatVersion <= FilesSyncCloudSchema.formatVersion }
    
    var hasPayload: Bool { state == .present && sha256 != nil }
    
    var fingerprint: FilesSyncFingerprint {
        FilesSyncFingerprint(size: size, mtime: mtime, hash: sha256)
    }
    
    /// Same server content, ignoring the archived change tag.
    func sameContent(as other: FilesSyncCloudEntry) -> Bool {
        state == other.state
            && generation == other.generation
            && size == other.size
            && sha256 == other.sha256
            && partCount == other.partCount
            && formatVersion == other.formatVersion
            && abs(mtime - other.mtime) < 0.001
    }
}

/// A `part` record seen in the zone, tracked only so orphans can be collected.
struct FilesSyncCloudPart: Codable {
    var parentDigest: String
    var sha256Prefix: String
    var modifiedAt: TimeInterval
}

struct FilesSyncZoneChanges {
    var changed: [CKRecord] = []
    var deleted: [CKRecord.ID] = []
    var token: CKServerChangeToken?
}

/// The upload was stopped because the ROM is no longer allowed to reach CloudKit.
struct FilesSyncUploadAborted: Error {
    /// The main record save finished before the cancel landed. Nil when nothing durable was written.
    var savedRecord: CKRecord?
}

struct FilesSyncTransferOptions {
    var allowsCellular = true
    var userInitiated = false
}

enum FilesSyncCloudError: Error {
    /// The record moved on since the mirror was filled; refetch before retrying.
    case staleRecord
    /// Downloaded bytes do not match the record's size or hash.
    case integrity
    /// The record has no asset where one was expected.
    case missingAsset
    /// CloudKit returned no per-record result.
    case missingResult
    /// The local file changed while it was being snapshotted.
    case fileBusy
    /// The user excluded this ROM while its upload was still running.
    case cancelled
}

/// What a failed CloudKit call means for the engine.
enum FilesSyncCloudFailure {
    case retry(after: TimeInterval)
    case network
    case quotaExceeded
    case notAuthenticated
    case zoneMissing
    case serverRecordChanged(CKRecord?)
    case unknownItem
    case limitExceeded
    case changeTokenExpired
    case staleRecord
    case other
    
    static func classify(_ error: Error) -> FilesSyncCloudFailure {
        if let local = error as? FilesSyncCloudError {
            switch local {
            case .staleRecord, .missingAsset: return .staleRecord
            case .fileBusy: return .retry(after: 3)
            case .integrity, .missingResult, .cancelled: return .other
            }
        }
        guard let ckError = error as? CKError else { return .other }
        switch ckError.code {
        case .serviceUnavailable, .requestRateLimited, .zoneBusy:
            return .retry(after: ckError.retryAfterSeconds ?? 10)
        case .networkFailure, .networkUnavailable, .serverResponseLost:
            return .network
        case .quotaExceeded:
            return .quotaExceeded
        case .notAuthenticated, .accountTemporarilyUnavailable:
            return .notAuthenticated
        case .zoneNotFound, .userDeletedZone:
            // Also covers an encrypted-data reset, which CloudKit reports as zoneNotFound.
            return .zoneMissing
        case .serverRecordChanged:
            return .serverRecordChanged(ckError.serverRecord)
        case .unknownItem:
            return .unknownItem
        case .limitExceeded:
            return .limitExceeded
        case .changeTokenExpired:
            return .changeTokenExpired
        case .operationCancelled:
            return .other
        case .partialFailure:
            if let first = ckError.partialErrorsByItemID?.values.first {
                return classify(first)
            }
            return .other
        default:
            if let after = ckError.retryAfterSeconds {
                return .retry(after: after)
            }
            return .other
        }
    }
    
    /// An upload the user aborted. Callers must not retry it.
    static func isCancellation(_ error: Error) -> Bool {
        if case .cancelled = error as? FilesSyncCloudError { return true }
        guard let ckError = error as? CKError else { return false }
        if ckError.code == .operationCancelled { return true }
        if ckError.code == .partialFailure, let first = ckError.partialErrorsByItemID?.values.first {
            return isCancellation(first)
        }
        return false
    }
}

/// CloudKit asks the whole client to back off, so one throttle is shared by every request.
final class FilesSyncBackoff {
    private let lock = NSLock()
    private var until: TimeInterval = 0
    
    func push(_ seconds: TimeInterval) {
        lock.lock()
        until = max(until, Date().timeIntervalSince1970 + min(max(seconds, 1), 600))
        lock.unlock()
        Log.debug("[iCloud Sync] CloudKit backoff \(Int(seconds))s")
    }
    
    func wait() async {
        lock.lock()
        let delay = until - Date().timeIntervalSince1970
        lock.unlock()
        guard delay > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
}

enum FilesSyncHasher {
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 1 << 20) } ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().hexString
    }
}

extension SHA256.Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

/// Scratch files for uploads and downloads. Lives next to Documents so moves stay on one volume.
enum FilesSyncStaging {
    static var root: URL {
        URL(fileURLWithPath: R.Path.FilesSyncStaging, isDirectory: true)
    }
    
    static func makeURL(suffix: String = "") -> URL {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent(UUID().uuidString + suffix)
    }
    
    /// Leftovers from a killed session are useless: every transfer starts from a fresh snapshot.
    static func clear() {
        try? FileManager.default.removeItem(at: root)
    }
    
    /// Copies the file (an APFS clone, so no extra space) and rejects it if the source changed
    /// meanwhile, which means a core is still writing it.
    static func snapshot(of url: URL) throws -> (url: URL, fingerprint: FilesSyncFingerprint) {
        guard let before = FilesSyncIndex.fingerprint(for: url) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let destination = makeURL(suffix: "-" + url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: destination)
        guard let after = FilesSyncIndex.fingerprint(for: url),
              after.size == before.size, abs(after.mtime - before.mtime) < 0.001 else {
            try? FileManager.default.removeItem(at: destination)
            throw FilesSyncCloudError.fileBusy
        }
        return (destination, before)
    }
    
    static func writeSlice(of source: URL, offset: Int64, length: Int64, to destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        try reader.seek(toOffset: UInt64(offset))
        var remaining = length
        while remaining > 0 {
            let count = Int(min(remaining, 1 << 20))
            let data = try autoreleasepool { try reader.read(upToCount: count) } ?? Data()
            if data.isEmpty { break }
            try writer.write(contentsOf: data)
            remaining -= Int64(data.count)
        }
    }
}

/// Encodes and decodes `ManicFile` records. Path, hash, device and extras are encrypted.
enum FilesSyncCloudRecord {
    typealias Key = FilesSyncCloudSchema.Key
    
    static func kind(of record: CKRecord) -> FilesSyncCloudSchema.Kind? {
        guard record.recordType == FilesSyncCloudSchema.recordType,
              let raw = record[Key.kind] as? String else { return nil }
        return FilesSyncCloudSchema.Kind(rawValue: raw)
    }
    
    static func entry(from record: CKRecord) -> FilesSyncCloudEntry? {
        guard kind(of: record) == .file,
              let path = record.encryptedValues[Key.path] as? String,
              let stateRaw = number(record[Key.state])?.intValue,
              let state = FilesSyncCloudState(rawValue: stateRaw) else { return nil }
        return FilesSyncCloudEntry(path: path,
                                   formatVersion: number(record[Key.v])?.int64Value ?? 1,
                                   state: state,
                                   generation: number(record[Key.generation])?.intValue ?? 0,
                                   size: number(record[Key.size])?.int64Value ?? 0,
                                   mtime: number(record[Key.mtime])?.doubleValue ?? 0,
                                   sha256: record.encryptedValues[Key.sha256] as? String,
                                   device: record.encryptedValues[Key.device] as? String,
                                   partCount: number(record[Key.partCount])?.intValue ?? 0,
                                   modifiedAt: record.modificationDate?.timeIntervalSince1970 ?? Date().timeIntervalSince1970,
                                   systemFields: archiveSystemFields(record))
    }
    
    static func part(from record: CKRecord) -> FilesSyncCloudPart? {
        guard kind(of: record) == .part else { return nil }
        // Record name is p_<pathDigest>_<sha prefix>_<index>.
        let components = record.recordID.recordName.split(separator: "_")
        guard components.count == 4 else { return nil }
        return FilesSyncCloudPart(parentDigest: String(components[1]),
                                  sha256Prefix: String(components[2]),
                                  modifiedAt: record.modificationDate?.timeIntervalSince1970 ?? Date().timeIntervalSince1970)
    }
    
    static func archiveSystemFields(_ record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }
    
    static func record(fromSystemFields data: Data?) -> CKRecord? {
        guard let data, let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        let record = CKRecord(coder: coder)
        coder.finishDecoding()
        return record
    }
    
    /// Reuses the archived record so the save carries its change tag; a fresh record is only
    /// right when the server has never had one.
    static func fileRecord(path: String, base: CKRecord?) -> CKRecord {
        let recordID = FilesSyncCloudSchema.fileRecordID(path: path)
        if let base, base.recordID == recordID {
            return base
        }
        return CKRecord(recordType: FilesSyncCloudSchema.recordType, recordID: recordID)
    }
    
    static func fill(_ record: CKRecord,
                     path: String,
                     state: FilesSyncCloudState,
                     generation: Int,
                     size: Int64,
                     mtime: TimeInterval,
                     sha256: String?,
                     partCount: Int,
                     asset: URL?) {
        record[Key.v] = FilesSyncCloudSchema.formatVersion
        record[Key.kind] = FilesSyncCloudSchema.Kind.file.rawValue
        record.encryptedValues[Key.path] = FilesSyncCloudSchema.normalizedPath(path)
        record[Key.state] = state.rawValue
        record[Key.generation] = generation
        record[Key.size] = size
        record[Key.mtime] = mtime
        record.encryptedValues[Key.sha256] = sha256
        record.encryptedValues[Key.device] = Device.version().rawValue
        if record.encryptedValues[Key.extras] == nil {
            record.encryptedValues[Key.extras] = "{}"
        }
        record[Key.partCount] = partCount
        record[Key.partSize] = partCount > 0 ? FilesSyncCloudSchema.partSize : 0
        record[Key.file] = asset.map { CKAsset(fileURL: $0) }
    }
    
    static func partRecord(path: String, sha256: String, index: Int, size: Int64, asset: URL) -> CKRecord {
        let recordID = FilesSyncCloudSchema.partRecordID(path: path, sha256: sha256, index: index)
        let record = CKRecord(recordType: FilesSyncCloudSchema.recordType, recordID: recordID)
        record[Key.v] = FilesSyncCloudSchema.formatVersion
        record[Key.kind] = FilesSyncCloudSchema.Kind.part.rawValue
        record.encryptedValues[Key.path] = FilesSyncCloudSchema.normalizedPath(path)
        record[Key.parent] = FilesSyncCloudSchema.fileRecordID(path: path).recordName
        record[Key.index] = index
        record.encryptedValues[Key.sha256] = sha256
        record[Key.size] = size
        record[Key.file] = CKAsset(fileURL: asset)
        return record
    }
    
    private static func number(_ value: Any?) -> NSNumber? {
        value as? NSNumber
    }
}

/// Thin async wrapper over CloudKit operations on the private database.
final class FilesSyncCloudStore {
#if !SIDE_LOAD
    // Sideload builds are not entitled for CloudKit. The default container traps on init.
    private let container = CKContainer.default()
    private var database: CKDatabase { container.privateCloudDatabase }
#endif
    let backoff = FilesSyncBackoff()
    private static let zoneCreatedKey = "FilesSyncCloudZoneCreated"
    private let zoneID = FilesSyncCloudSchema.zoneID
    
    /// Set once this device created or confirmed the zone. A later zoneNotFound then means the
    /// data was deleted rather than never created.
    static var zoneWasCreated: Bool {
        UserDefaults.standard.bool(forKey: zoneCreatedKey)
    }
    
    static func forgetZone() {
        UserDefaults.standard.removeObject(forKey: zoneCreatedKey)
    }
    
    func ensureZone() async throws {
        if Self.zoneWasCreated { return }
        await backoff.wait()
        let operation = CKModifyRecordZonesOperation(recordZonesToSave: [CKRecordZone(zoneID: zoneID)], recordZoneIDsToDelete: nil)
        operation.configuration = Self.configuration(FilesSyncTransferOptions())
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            operation.modifyRecordZonesResultBlock = { result in
                continuation.resume(with: result)
            }
#if !SIDE_LOAD
            database.add(operation)
#else
            continuation.resume(throwing: FilesSyncCloudError.cancelled)
#endif
        }
        UserDefaults.standard.set(true, forKey: Self.zoneCreatedKey)
        Log.debug("[iCloud Sync] CloudKit zone ready \(zoneID.zoneName)")
    }
    
    func fetchChanges(since token: CKServerChangeToken?) async throws -> FilesSyncZoneChanges {
        await backoff.wait()
        let zoneConfiguration = CKFetchRecordZoneChangesOperation.ZoneConfiguration(previousServerChangeToken: token,
                                                                                    resultsLimit: nil,
                                                                                    desiredKeys: FilesSyncCloudSchema.metadataKeys)
        let operation = CKFetchRecordZoneChangesOperation(recordZoneIDs: [zoneID],
                                                          configurationsByRecordZoneID: [zoneID: zoneConfiguration])
        operation.fetchAllChanges = true
        operation.configuration = Self.configuration(FilesSyncTransferOptions())
        let lock = NSLock()
        var changes = FilesSyncZoneChanges()
        var zoneError: Error?
        return try await withCheckedThrowingContinuation { continuation in
            operation.recordWasChangedBlock = { _, result in
                guard case .success(let record) = result else { return }
                lock.lock()
                changes.changed.append(record)
                lock.unlock()
            }
            operation.recordWithIDWasDeletedBlock = { recordID, _ in
                lock.lock()
                changes.deleted.append(recordID)
                lock.unlock()
            }
            operation.recordZoneChangeTokensUpdatedBlock = { _, token, _ in
                lock.lock()
                changes.token = token
                lock.unlock()
            }
            operation.recordZoneFetchResultBlock = { _, result in
                lock.lock()
                switch result {
                case .success(let value):
                    changes.token = value.serverChangeToken
                case .failure(let error):
                    zoneError = error
                }
                lock.unlock()
            }
            operation.fetchRecordZoneChangesResultBlock = { result in
                lock.lock()
                let snapshot = changes
                let zoneFailure = zoneError
                lock.unlock()
                if let zoneFailure {
                    continuation.resume(throwing: zoneFailure)
                    return
                }
                switch result {
                case .success:
                    continuation.resume(returning: snapshot)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
#if !SIDE_LOAD
            database.add(operation)
#else
            continuation.resume(throwing: FilesSyncCloudError.cancelled)
#endif
        }
    }
    
    /// Non-atomic save so one bad record does not sink the batch. Throws only when the whole
    /// operation failed; per-record failures come back in the result map.
    func modify(saving records: [CKRecord],
                deleting recordIDs: [CKRecord.ID] = [],
                options: FilesSyncTransferOptions,
                willStart: ((CKModifyRecordsOperation) -> Void)? = nil,
                progress: ((CKRecord.ID, Double) -> Void)? = nil) async throws -> [CKRecord.ID: Result<CKRecord, Error>] {
        guard !records.isEmpty || !recordIDs.isEmpty else { return [:] }
        await backoff.wait()
        let operation = CKModifyRecordsOperation(recordsToSave: records.isEmpty ? nil : records,
                                                 recordIDsToDelete: recordIDs.isEmpty ? nil : recordIDs)
        operation.savePolicy = .ifServerRecordUnchanged
        operation.isAtomic = false
        operation.configuration = Self.configuration(options)
        let lock = NSLock()
        var results: [CKRecord.ID: Result<CKRecord, Error>] = [:]
        return try await withCheckedThrowingContinuation { continuation in
            operation.perRecordProgressBlock = { record, fraction in
                progress?(record.recordID, fraction)
            }
            operation.perRecordSaveBlock = { recordID, result in
                lock.lock()
                results[recordID] = result
                lock.unlock()
            }
            operation.modifyRecordsResultBlock = { result in
                lock.lock()
                let snapshot = results
                lock.unlock()
                if case .failure(let error) = result,
                   (error as? CKError)?.code != .partialFailure,
                   snapshot.isEmpty {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: snapshot)
            }
            willStart?(operation)
#if !SIDE_LOAD
            database.add(operation)
#else
            continuation.resume(throwing: FilesSyncCloudError.cancelled)
#endif
        }
    }
    
    /// Missing records are expected by callers and show up as per-record `unknownItem`.
    func fetch(_ recordIDs: [CKRecord.ID],
               desiredKeys: [CKRecord.FieldKey]?,
               options: FilesSyncTransferOptions,
               progress: ((CKRecord.ID, Double) -> Void)? = nil) async throws -> [CKRecord.ID: Result<CKRecord, Error>] {
        guard !recordIDs.isEmpty else { return [:] }
        await backoff.wait()
        let operation = CKFetchRecordsOperation(recordIDs: recordIDs)
        operation.desiredKeys = desiredKeys
        operation.configuration = Self.configuration(options)
        let lock = NSLock()
        var results: [CKRecord.ID: Result<CKRecord, Error>] = [:]
        return try await withCheckedThrowingContinuation { continuation in
            operation.perRecordProgressBlock = { recordID, fraction in
                progress?(recordID, fraction)
            }
            operation.perRecordResultBlock = { recordID, result in
                lock.lock()
                results[recordID] = result
                lock.unlock()
            }
            operation.fetchRecordsResultBlock = { result in
                lock.lock()
                let snapshot = results
                lock.unlock()
                if case .failure(let error) = result,
                   (error as? CKError)?.code != .partialFailure,
                   snapshot.isEmpty {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: snapshot)
            }
#if !SIDE_LOAD
            database.add(operation)
#else
            continuation.resume(throwing: FilesSyncCloudError.cancelled)
#endif
        }
    }
    
    private static func configuration(_ options: FilesSyncTransferOptions) -> CKOperation.Configuration {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = options.userInitiated ? .userInitiated : .utility
        configuration.allowsCellularAccess = options.allowsCellular
        // A 64 MB part can sit idle longer than the 60 s default on a slow link.
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        return configuration
    }
}

/// Lets the engine cancel the CloudKit operation that is currently uploading a path.
private final class FilesSyncUploadGate {
    private let lock = NSLock()
    private var cancelled = Set<String>()
    private var current: [String: CKOperation] = [:]
    
    func cancel(_ paths: Set<String>) {
        let operations: [CKOperation]
        lock.lock()
        cancelled.formUnion(paths)
        operations = paths.compactMap { current[$0] }
        lock.unlock()
        operations.forEach { $0.cancel() }
    }
    
    /// A new upload is allowed to run. Clears an abort that belonged to the previous attempt.
    func allow(_ path: String) {
        lock.lock()
        cancelled.remove(path)
        lock.unlock()
    }
    
    func isCancelled(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled.contains(path)
    }
    
    func track(_ path: String, _ operation: CKOperation) {
        lock.lock()
        current[path] = operation
        let abort = cancelled.contains(path)
        lock.unlock()
        if abort { operation.cancel() }
    }
    
    func untrack(_ path: String, _ operation: CKOperation) {
        lock.lock()
        if current[path] === operation { current[path] = nil }
        lock.unlock()
    }
}

/// File-level transfers on top of the store: batching, parts, verification.
final class FilesSyncCloudTransfer {
    typealias Key = FilesSyncCloudSchema.Key
    
    struct UploadRequest {
        var path: String
        var snapshot: URL
        var sha256: String
        /// Size and mtime of the local file when it was snapshotted.
        var fingerprint: FilesSyncFingerprint
        var generation: Int
        var base: CKRecord?
    }
    
    private let store: FilesSyncCloudStore
    private let uploads = FilesSyncUploadGate()
    private let lookupBatchSize = 200
    
    init(store: FilesSyncCloudStore) {
        self.store = store
    }
    
    /// Stops the CloudKit operation currently sending these paths. Queued work is the engine's job.
    func cancelUploads(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        uploads.cancel(paths)
    }
    
    func isUploadCancelled(_ path: String) -> Bool {
        uploads.isCancelled(path)
    }
    
    /// Called when an upload is queued on purpose, so a previous abort does not block it.
    func allowUpload(_ path: String) {
        uploads.allow(path)
    }
    
    /// Small files travel in one operation, each record carrying its asset.
    func uploadSmall(_ requests: [UploadRequest],
                     options: FilesSyncTransferOptions,
                     progress: ((String, Double) -> Void)? = nil) async throws -> [String: Result<CKRecord, Error>] {
        var records: [CKRecord] = []
        var pathByID: [CKRecord.ID: String] = [:]
        for request in requests {
            let record = FilesSyncCloudRecord.fileRecord(path: request.path, base: request.base)
            FilesSyncCloudRecord.fill(record,
                                      path: request.path,
                                      state: .present,
                                      generation: request.generation,
                                      size: request.fingerprint.size,
                                      mtime: request.fingerprint.mtime,
                                      sha256: request.sha256,
                                      partCount: 0,
                                      asset: request.snapshot)
            records.append(record)
            pathByID[record.recordID] = request.path
        }
        let trackedPath = requests.count == 1 ? requests[0].path : nil
        if let trackedPath, uploads.isCancelled(trackedPath) {
            throw FilesSyncCloudError.cancelled
        }
        var trackedOperation: CKOperation?
        let results = try await store.modify(saving: records, options: options, willStart: { operation in
            trackedOperation = operation
            if let trackedPath { self.uploads.track(trackedPath, operation) }
        }) { recordID, fraction in
            if let path = pathByID[recordID] { progress?(path, fraction) }
        }
        if let trackedPath, let trackedOperation {
            uploads.untrack(trackedPath, trackedOperation)
        }
        if let trackedPath, uploads.isCancelled(trackedPath) {
            let savedRecord: CKRecord?
            if let recordID = records.first?.recordID, case .success(let record) = results[recordID] {
                savedRecord = record
            } else {
                savedRecord = nil
            }
            throw FilesSyncUploadAborted(savedRecord: savedRecord)
        }
        var byPath: [String: Result<CKRecord, Error>] = [:]
        for (recordID, path) in pathByID {
            byPath[path] = results[recordID] ?? .failure(FilesSyncCloudError.missingResult)
        }
        return byPath
    }
    
    /// Uploads missing parts first, then the main record. Parts already on the server are
    /// skipped, so a retry resumes where the last attempt stopped.
    func uploadLarge(_ request: UploadRequest,
                     options: FilesSyncTransferOptions,
                     progress: ((Int64) -> Void)? = nil) async throws -> CKRecord {
        let size = request.fingerprint.size
        let partCount = FilesSyncCloudSchema.partCount(for: size)
        let partIDs = (0..<partCount).map {
            FilesSyncCloudSchema.partRecordID(path: request.path, sha256: request.sha256, index: $0)
        }
        do {
            try await uploadLargeParts(request, partIDs: partIDs, size: size, options: options, progress: progress)
            if uploads.isCancelled(request.path) { throw FilesSyncCloudError.cancelled }
            let main = FilesSyncCloudRecord.fileRecord(path: request.path, base: request.base)
            FilesSyncCloudRecord.fill(main,
                                      path: request.path,
                                      state: .present,
                                      generation: request.generation,
                                      size: size,
                                      mtime: request.fingerprint.mtime,
                                      sha256: request.sha256,
                                      partCount: partCount,
                                      asset: nil)
            let results = try await modifyUpload(path: request.path, records: [main], options: options, progress: nil)
            guard let result = results[main.recordID] else { throw FilesSyncCloudError.missingResult }
            let record = try result.get()
            if uploads.isCancelled(request.path) {
                throw FilesSyncUploadAborted(savedRecord: record)
            }
            return record
        } catch {
            if let aborted = error as? FilesSyncUploadAborted { throw aborted }
            // Parts of this attempt are not a file until the main record is saved. Drop them
            // so an excluded ROM does not stay in CloudKit half-uploaded.
            if FilesSyncCloudFailure.isCancellation(error) || uploads.isCancelled(request.path) {
                await deleteRecords(partIDs)
                throw FilesSyncUploadAborted(savedRecord: nil)
            }
            throw error
        }
    }
    
    private func uploadLargeParts(_ request: UploadRequest,
                                  partIDs: [CKRecord.ID],
                                  size: Int64,
                                  options: FilesSyncTransferOptions,
                                  progress: ((Int64) -> Void)?) async throws {
        if uploads.isCancelled(request.path) { throw FilesSyncCloudError.cancelled }
        let existing = try await existingRecordIDs(partIDs, options: options)
        var sent: Int64 = 0
        for (index, partID) in partIDs.enumerated() {
            if uploads.isCancelled(request.path) { throw FilesSyncCloudError.cancelled }
            let offset = Int64(index) * FilesSyncCloudSchema.partSize
            let length = min(FilesSyncCloudSchema.partSize, size - offset)
            if existing.contains(partID) {
                sent += length
                progress?(sent)
                continue
            }
            let slice = FilesSyncStaging.makeURL(suffix: ".part")
            defer { try? FileManager.default.removeItem(at: slice) }
            try FilesSyncStaging.writeSlice(of: request.snapshot, offset: offset, length: length, to: slice)
            let record = FilesSyncCloudRecord.partRecord(path: request.path, sha256: request.sha256,
                                                         index: index, size: length, asset: slice)
            let base = sent
            let results = try await modifyUpload(path: request.path, records: [record], options: options) { _, fraction in
                progress?(base + Int64(Double(length) * fraction))
            }
            switch results[partID] {
            case .success:
                break
            case .failure(let error):
                // Another device uploading the same content got there first; the part is usable.
                if case .serverRecordChanged = FilesSyncCloudFailure.classify(error) { break }
                throw error
            case nil:
                throw FilesSyncCloudError.missingResult
            }
            sent += length
            progress?(sent)
            Log.debug("[iCloud Sync] part \(index + 1)/\(partIDs.count) uploaded \(request.path)")
        }
    }
    
    /// Registers the operation so a ROM-policy change can cancel it before the part finishes.
    private func modifyUpload(path: String,
                              records: [CKRecord],
                              options: FilesSyncTransferOptions,
                              progress: ((CKRecord.ID, Double) -> Void)? = nil) async throws -> [CKRecord.ID: Result<CKRecord, Error>] {
        if uploads.isCancelled(path) { throw FilesSyncCloudError.cancelled }
        var tracked: CKOperation?
        defer {
            if let tracked { uploads.untrack(path, tracked) }
        }
        return try await store.modify(saving: records, options: options, willStart: { operation in
            tracked = operation
            self.uploads.track(path, operation)
        }, progress: progress)
    }
    
    /// Writes the verified bytes to `destination`; the caller installs them into Documents.
    func download(_ entry: FilesSyncCloudEntry,
                  to destination: URL,
                  options: FilesSyncTransferOptions,
                  progress: ((Int64) -> Void)? = nil) async throws {
        guard let expected = entry.sha256 else { throw FilesSyncCloudError.missingAsset }
        if entry.partCount == 0 {
            let recordID = FilesSyncCloudSchema.fileRecordID(path: entry.path)
            let results = try await store.fetch([recordID], desiredKeys: [Key.file, Key.sha256], options: options) { _, fraction in
                progress?(Int64(Double(entry.size) * fraction))
            }
            guard let result = results[recordID] else { throw FilesSyncCloudError.missingResult }
            let record = try result.get()
            guard (record.encryptedValues[Key.sha256] as? String) == expected else { throw FilesSyncCloudError.staleRecord }
            guard let asset = record[Key.file] as? CKAsset, let source = asset.fileURL else { throw FilesSyncCloudError.missingAsset }
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: source, to: destination)
            } catch {
                try FileManager.default.copyItem(at: source, to: destination)
            }
            let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? -1
            guard size == entry.size, try FilesSyncHasher.sha256(of: destination) == expected else {
                throw FilesSyncCloudError.integrity
            }
            return
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        var hasher = SHA256()
        var written: Int64 = 0
        for index in 0..<entry.partCount {
            let partID = FilesSyncCloudSchema.partRecordID(path: entry.path, sha256: expected, index: index)
            let base = written
            let results = try await store.fetch([partID], desiredKeys: [Key.file, Key.sha256], options: options) { _, fraction in
                progress?(base + Int64(Double(FilesSyncCloudSchema.partSize) * fraction))
            }
            guard let result = results[partID] else { throw FilesSyncCloudError.missingResult }
            let record: CKRecord
            do {
                record = try result.get()
            } catch {
                // Parts of a replaced version are deleted after the new main record lands.
                if case .unknownItem = FilesSyncCloudFailure.classify(error) { throw FilesSyncCloudError.staleRecord }
                throw error
            }
            guard (record.encryptedValues[Key.sha256] as? String) == expected,
                  let asset = record[Key.file] as? CKAsset, let source = asset.fileURL else {
                throw FilesSyncCloudError.staleRecord
            }
            let reader = try FileHandle(forReadingFrom: source)
            defer {
                try? reader.close()
                // Leaving the cached part would double the space a big ROM needs on Apple TV.
                try? FileManager.default.removeItem(at: source)
            }
            while true {
                let chunk = try autoreleasepool { try reader.read(upToCount: 1 << 20) } ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
                try writer.write(contentsOf: chunk)
                written += Int64(chunk.count)
            }
            progress?(written)
        }
        guard written == entry.size, hasher.finalize().hexString == expected else {
            throw FilesSyncCloudError.integrity
        }
    }
    
    /// Saves tombstones for many paths in one operation per batch.
    func writeTombstones(_ items: [(path: String, state: FilesSyncCloudState, generation: Int, base: CKRecord?)],
                         options: FilesSyncTransferOptions) async throws -> [String: Result<CKRecord, Error>] {
        var records: [CKRecord] = []
        var pathByID: [CKRecord.ID: String] = [:]
        for item in items {
            let record = FilesSyncCloudRecord.fileRecord(path: item.path, base: item.base)
            FilesSyncCloudRecord.fill(record,
                                      path: item.path,
                                      state: item.state,
                                      generation: item.generation,
                                      size: 0,
                                      mtime: Date().timeIntervalSince1970,
                                      sha256: nil,
                                      partCount: 0,
                                      asset: nil)
            records.append(record)
            pathByID[record.recordID] = item.path
        }
        let results = try await store.modify(saving: records, options: options)
        var byPath: [String: Result<CKRecord, Error>] = [:]
        for (recordID, path) in pathByID {
            byPath[path] = results[recordID] ?? .failure(FilesSyncCloudError.missingResult)
        }
        return byPath
    }
    
    /// Best effort: a leftover record only costs quota and is collected later.
    func deleteRecords(_ recordIDs: [CKRecord.ID], options: FilesSyncTransferOptions = FilesSyncTransferOptions()) async {
        guard !recordIDs.isEmpty else { return }
        var start = 0
        while start < recordIDs.count {
            let batch = Array(recordIDs[start..<min(start + lookupBatchSize, recordIDs.count)])
            start += lookupBatchSize
            do {
                _ = try await store.modify(saving: [], deleting: batch, options: options)
            } catch {
                Log.debug("[iCloud Sync] delete records failed count=\(batch.count): \(error)")
            }
        }
    }
    
    private func existingRecordIDs(_ recordIDs: [CKRecord.ID], options: FilesSyncTransferOptions) async throws -> Set<CKRecord.ID> {
        var existing = Set<CKRecord.ID>()
        var start = 0
        while start < recordIDs.count {
            let batch = Array(recordIDs[start..<min(start + lookupBatchSize, recordIDs.count)])
            start += lookupBatchSize
            let results = try await store.fetch(batch, desiredKeys: [Key.index], options: options)
            for (recordID, result) in results {
                if case .success = result { existing.insert(recordID) }
            }
        }
        return existing
    }
}
