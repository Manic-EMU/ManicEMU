//
//  ManicTransferProtocol.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import CryptoKit
import IceCream

/// Wire contract between the iPhone / iPad host (`TVHostServer`) and the Apple TV client (`TVTransferClient`).
/// Both sides compile this file, so endpoints and checks never drift apart.
enum ManicTransferProtocol {
    /// Bumped when pairing or the file layout changes in a way older builds cannot follow.
    static let version = 2
    /// Bonjour type advertised by the host.
    static let serviceType = "_manicemutv._tcp"
    /// Auth header carrying the pairing token.
    static let tokenHeader = "X-Manic-Token"
    /// Pairing codes are six digits shown on the host.
    static let pairCodeLength = 6
    /// Host heartbeat interval. The TV treats the link as down after missing more than two of these.
    static let heartbeatInterval: TimeInterval = 10
    static let heartbeatTimeout: TimeInterval = 25
    /// Posted on the TV after a host snapshot is merged into the open Realm.
    static let libraryDidMerge = Notification.Name("ManicTransferLibraryDidMerge")
    
    enum Endpoint {
        /// GET → `HostInfo`, no auth.
        static let info = "/v1/info"
        /// POST `PairRequest` → `PairResponse`, no auth.
        static let pair = "/v1/pair"
        /// POST, auth. The host keeps a single token, so this does not revoke it. The TV forgets locally.
        static let unpair = "/v1/unpair"
        /// GET, auth. Compacted Realm copy of the host library.
        static let snapshot = "/v1/snapshot"
        /// GET (Range, ETag) / PUT `?path=Documents/...` or `CreamAsset/...` or `Inbox/...`, auth.
        static let file = "/v1/file"
        /// GET `?id=<gameId>`, auth. Image the host is actually showing for that game.
        static let cover = "/v1/cover"
        /// POST, auth. Body is `TransferRecordCodec.encode` output.
        static let records = "/v1/records"
        /// POST `DiffRequest` → `DiffResponse`, auth. Compare one Documents subtree.
        static let diff = "/v1/diff"
        /// POST `StatRequest` → `StatResponse`, auth. One Documents file or directory.
        static let stat = "/v1/stat"
    }
    
    /// Query key of `Endpoint.file`.
    static let pathQueryKey = "path"
    /// Query key of `Endpoint.cover`.
    static let coverGameIdQueryKey = "id"
    
    /// Bonjour TXT published when the host starts, so a TV can label the device before it connects.
    /// Keys stay short; values are UTF-8 strings.
    enum TXTKey {
        static let deviceModel = "model"
        static let appVersion = "ver"
        /// Decimal TCP port of the heartbeat listener.
        static let tcpPort = "tcp"
        /// Stable host id, so a TV can tell a saved host from a new nearby one.
        static let hostId = "id"
    }
    
    /// Top-level storage the file endpoint may touch. Game files live under `documents`.
    enum StorageRoot: String, CaseIterable {
        case documents = "Documents"
        case creamAsset = "CreamAsset"
        /// Staging area for CreamAsset bytes referenced by uploaded records.
        case inbox = "Inbox"
        
        /// Paired TVs may upload game files and record attachments. They never delete.
        var isWritable: Bool {
            self == .documents || self == .inbox
        }
    }
    
    struct HostInfo: Codable, Equatable {
        let hostId: String
        let hostName: String
        let appVersion: String
        let protocolVersion: Int
        let schemaVersion: UInt64
        /// Marketing name collected when the host starts, e.g. "iPhone 18 Pro Max".
        let deviceModel: String
        /// TCP port of the heartbeat listener. Zero when the listener failed to start.
        let tcpPort: Int
        
        init(hostId: String,
             hostName: String,
             appVersion: String,
             protocolVersion: Int,
             schemaVersion: UInt64,
             deviceModel: String,
             tcpPort: Int) {
            self.hostId = hostId
            self.hostName = hostName
            self.appVersion = appVersion
            self.protocolVersion = protocolVersion
            self.schemaVersion = schemaVersion
            self.deviceModel = deviceModel
            self.tcpPort = tcpPort
        }
        
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hostId = try container.decode(String.self, forKey: .hostId)
            hostName = try container.decode(String.self, forKey: .hostName)
            appVersion = try container.decode(String.self, forKey: .appVersion)
            protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
            schemaVersion = try container.decode(UInt64.self, forKey: .schemaVersion)
            deviceModel = try container.decodeIfPresent(String.self, forKey: .deviceModel) ?? ""
            tcpPort = try container.decodeIfPresent(Int.self, forKey: .tcpPort) ?? 0
        }
        
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(hostId, forKey: .hostId)
            try container.encode(hostName, forKey: .hostName)
            try container.encode(appVersion, forKey: .appVersion)
            try container.encode(protocolVersion, forKey: .protocolVersion)
            try container.encode(schemaVersion, forKey: .schemaVersion)
            try container.encode(deviceModel, forKey: .deviceModel)
            try container.encode(tcpPort, forKey: .tcpPort)
        }
        
        private enum CodingKeys: String, CodingKey {
            case hostId, hostName, appVersion, protocolVersion, schemaVersion, deviceModel, tcpPort
        }
    }
    
    struct PairRequest: Codable {
        let code: String
        let deviceId: String
        let deviceName: String
    }
    
    struct PairResponse: Codable {
        let token: String
        let host: HostInfo
    }
    
    /// One file inside a Documents subtree. `path` is relative to the diff root and uses `/`.
    struct FileEntry: Codable, Equatable {
        let path: String
        let size: Int64
        let sha256: String
    }
    
    enum DiffIntent: String, Codable {
        /// iPhone is the source. The response lists files the TV should download.
        case pull
        /// Apple TV is the source of changes. The response lists files the TV should upload.
        case push
    }
    
    struct DiffRequest: Codable {
        let root: String
        let intent: DiffIntent
        let entries: [FileEntry]
    }
    
    struct DiffResponse: Codable {
        /// Relative paths to download (`pull`) or upload (`push`). Neither side deletes the other side's extras.
        let paths: [String]
    }
    
    struct StatRequest: Codable {
        /// Path relative to Documents, e.g. `Datas/Game.nes`.
        let path: String
    }
    
    struct StatResponse: Codable {
        let exists: Bool
        let isDirectory: Bool
        let size: Int64
        let sha256: String
    }
    
    enum ErrorCode: Int, Codable {
        case badRequest = 400
        case unauthorized = 401
        case forbidden = 403
        case notFound = 404
        case versionMismatch = 409
        /// The host regenerated its pairing code, so this token is no longer valid.
        case pairingExpired = 419
        /// Host is not in host mode or is busy (e.g. playing).
        case unavailable = 503
        case server = 500
    }
    
    struct ErrorBody: Codable {
        let code: ErrorCode
        let message: String
    }
    
    /// Schema of the local Realm; both ends must match before a snapshot is merged.
    static var schemaVersion: UInt64 { Database.schemaVersion }
    
    static func isCompatible(_ info: HostInfo) -> Bool {
        info.protocolVersion == version && info.schemaVersion == schemaVersion
    }
    
    /// Short stable id of a token, carried in the heartbeat so a TV notices a regenerated code without an HTTP call.
    static func tokenStamp(_ token: String) -> String {
        guard !token.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(token.utf8))
        return digest.prefix(8).map { String(format: "%02x", Int($0)) }.joined()
    }
    
    // MARK: Paths
    
    /// Validate `<root>/<relative>`: known storage root, no traversal, no absolute paths.
    static func parse(path: String) -> (root: StorageRoot, relativePath: String)? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.count >= 2,
              let root = StorageRoot(rawValue: components[0]),
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return (root, components.dropFirst().joined(separator: "/"))
    }
    
    /// Local folder for a storage root. `inbox` is a temp folder.
    static func directory(for root: StorageRoot) -> String {
        switch root {
        case .documents: return R.Path.Document
        case .creamAsset: return CreamAsset.creamAssetDefaultURL().path
        case .inbox: return R.Path.Temp.appendingPathComponent("TransferInbox")
        }
    }
    
    /// Absolute local path for a validated wire path. The result must stay inside the storage root.
    static func localPath(for path: String) -> String? {
        guard let parsed = parse(path: path) else { return nil }
        return containedPath(directory(for: parsed.root), relative: parsed.relativePath)
    }
    
    /// Wire path for a local file under Documents, CreamAsset, or Inbox.
    static func wirePath(forLocalPath localPath: String) -> String? {
        let standardized = (localPath as NSString).standardizingPath
        for root in StorageRoot.allCases {
            let directory = (directory(for: root) as NSString).standardizingPath
            if standardized == directory { return nil }
            let prefix = directory + "/"
            if standardized.hasPrefix(prefix) {
                return root.rawValue + "/" + String(standardized.dropFirst(prefix.count))
            }
        }
        return nil
    }
    
    /// Documents-relative form of a local path, used by diff roots and `stat`.
    static func documentsRelative(forLocalPath localPath: String) -> String? {
        let standardized = (localPath as NSString).standardizingPath
        let directory = (directory(for: .documents) as NSString).standardizingPath
        let prefix = directory + "/"
        guard standardized.hasPrefix(prefix) else { return nil }
        let relative = String(standardized.dropFirst(prefix.count))
        guard !relative.isEmpty, sanitizeRelative(relative) != nil else { return nil }
        return relative
    }
    
    /// Absolute directory for a Documents-relative diff root such as `BIOS` or `PPSSPP`.
    static func documentsDirectory(relativeRoot: String) -> String? {
        containedPath(directory(for: .documents), relative: relativeRoot)
    }
    
    /// Join a diff root and a relative file into a wire path under Documents.
    static func documentsWirePath(root: String, relative: String) -> String? {
        let combined = relative.isEmpty ? root : root + "/" + relative
        guard sanitizeRelative(combined) != nil else { return nil }
        return StorageRoot.documents.rawValue + "/" + combined
    }
    
    /// Strong ETag from size and modification date; cheap and stable for unchanged files.
    static func etag(forFileAt path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date else { return nil }
        return "\"\(size.int64Value)-\(Int64(date.timeIntervalSince1970 * 1000))\""
    }
    
    private static func containedPath(_ directory: String, relative: String) -> String? {
        guard let relative = sanitizeRelative(relative) else { return nil }
        let base = (directory as NSString).standardizingPath
        let full = (base as NSString).appendingPathComponent(relative)
        let standard = (full as NSString).standardizingPath
        guard standard == base || standard.hasPrefix(base + "/") else { return nil }
        return standard
    }
    
    private static func sanitizeRelative(_ relative: String) -> String? {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\\") else { return nil }
        let components = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return components.joined(separator: "/")
    }
}

/// Length-prefixed JSON heartbeat. The host writes one to every connected TV.
enum TransferHeartbeat {
    struct Payload: Codable, Equatable {
        var hostId: String
        var deviceModel: String
        /// Bumps when a synced Realm type changes on the host.
        var realmRevision: Int
        var biosStamp: String
        var shadersStamp: String
        /// Empty when the TV has not paired. Compared with the TV's saved token.
        var tokenStamp: String
        // Optional for older transfer clients. Each socket gets a fresh challenge.
        var controllerChallenge: UUID?
    }

    static let controllerReplyLength: UInt = 34

    static func controllerReply(port: UInt16, challenge: UUID, token: String) -> Data {
        let bytes = Data([UInt8(port >> 8), UInt8(truncatingIfNeeded: port)])
        let message = Data("Manic TV port \(challenge.uuidString)".utf8) + bytes
        return bytes + Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: Data(token.utf8))))
    }
    
    static func frame(for payload: Payload) -> Data? {
        guard let body = try? JSONEncoder().encode(payload), body.count <= Int(UInt32.max) else { return nil }
        var length = UInt32(body.count).bigEndian
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        return data
    }
    
    static func payload(from body: Data) -> Payload? {
        try? JSONDecoder().decode(Payload.self, from: body)
    }
}

/// Content hashes for transfer diffs. Unchanged files are not read again.
final class TransferHashCache {
    static let shared = TransferHashCache()
    
    private struct Record: Codable {
        var size: Int64
        var mtime: Int64
        var sha256: String
    }
    
    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private let fileURL: URL
    
    private init() {
        let directory = URL(fileURLWithPath: R.Path.Library).appendingPathComponent("Transfer")
        fileURL = directory.appendingPathComponent("hashes.json")
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = stored
        }
    }
    
    /// SHA-256 of a regular file, reusing the cached digest while size and modification time match.
    func hash(ofFile path: String) -> (size: Int64, sha256: String)? {
        let standard = (path as NSString).standardizingPath
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: standard),
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date else { return nil }
        let mtime = Int64(date.timeIntervalSince1970 * 1000)
        let sizeValue = size.int64Value
        lock.lock()
        if let cached = records[standard], cached.size == sizeValue, cached.mtime == mtime {
            let digest = cached.sha256
            lock.unlock()
            return (sizeValue, digest)
        }
        lock.unlock()
        guard let digest = Self.sha256(ofFileAt: standard) else { return nil }
        lock.lock()
        records[standard] = Record(size: sizeValue, mtime: mtime, sha256: digest)
        lock.unlock()
        return (sizeValue, digest)
    }
    
    func save() {
        lock.lock()
        let snapshot = records
        lock.unlock()
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
    
    /// Files inside `directory`, relative to that directory. Hidden names are skipped.
    func entries(inDirectory directory: String) -> [ManicTransferProtocol.FileEntry] {
        let base = (directory as NSString).standardizingPath
        guard let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: base),
                                                              includingPropertiesForKeys: [.isRegularFileKey],
                                                              options: [.skipsHiddenFiles]) else { return [] }
        var entries: [ManicTransferProtocol.FileEntry] = []
        for case let url as URL in enumerator {
            let path = (url.path as NSString).standardizingPath
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            let prefix = base + "/"
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard !relative.contains("\\"), !relative.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { continue }
            guard let hashed = hash(ofFile: path) else { continue }
            entries.append(.init(path: relative, size: hashed.size, sha256: hashed.sha256))
        }
        save()
        return entries
    }
    
    /// Fingerprint of a Documents subtree. Missing directories stamp as empty.
    func stamp(relativeRoot: String) -> String {
        guard let directory = ManicTransferProtocol.documentsDirectory(relativeRoot: relativeRoot),
              FileManager.default.fileExists(atPath: directory) else { return "" }
        let lines = entries(inDirectory: directory).map { "\($0.path)\t\($0.sha256)" }.sorted().joined(separator: "\n")
        let digest = SHA256.hash(data: Data(lines.utf8))
        return digest.map { String(format: "%02x", Int($0)) }.joined()
    }
    
    private static func sha256(ofFileAt path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", Int($0)) }.joined()
    }
}
