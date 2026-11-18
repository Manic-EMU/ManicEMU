//
//  ManicTransferProtocol.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import IceCream

/// Wire contract between the iPhone / iPad host (`TVHostServer`) and the Apple TV client (`TVTransferClient`).
/// Both sides compile this file, so endpoints and checks never drift apart.
enum ManicTransferProtocol {
    /// Bumped on any incompatible change to endpoints or payloads.
    static let version = 1
    /// Bonjour type advertised by the host.
    static let serviceType = "_manicemutv._tcp"
    /// Auth header carrying the pairing token.
    static let tokenHeader = "X-Manic-Token"
    /// Pairing codes are six digits shown on the host.
    static let pairCodeLength = 6
    
    enum Endpoint {
        /// GET → `HostInfo`, no auth.
        static let info = "/v1/info"
        /// POST `PairRequest` → `PairResponse`, no auth.
        static let pair = "/v1/pair"
        /// POST, auth. Revokes the caller's token.
        static let unpair = "/v1/unpair"
        /// GET, auth. Compacted Realm copy of the host library.
        static let snapshot = "/v1/snapshot"
        /// GET (Range, ETag) / PUT `?path=<root>/<relative>`, auth.
        static let file = "/v1/file"
        /// POST, auth. Body is `TransferRecordCodec.encode` output.
        static let records = "/v1/records"
    }
    
    /// Query key of `Endpoint.file`.
    static let pathQueryKey = "path"
    
    /// Top-level folders the file endpoint may touch. Everything else is rejected.
    enum Root: String, CaseIterable {
        /// ROMs (`R.Path.Data`). Read only.
        case datas = "Datas"
        /// NES / FDS battery saves.
        case nestopia = "Nestopia"
        /// BIOS files. Read only.
        case bios = "BIOS"
        /// Realm-managed assets (covers, save-state data). Read only; uploads go to `inbox`.
        case creamAsset = "CreamAsset"
        /// Host staging area for assets referenced by uploaded records.
        case inbox = "Inbox"
        
        var isWritable: Bool {
            self == .nestopia || self == .inbox
        }
    }
    
    struct HostInfo: Codable, Equatable {
        let hostId: String
        let hostName: String
        let appVersion: String
        let protocolVersion: Int
        let schemaVersion: UInt64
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
    
    enum ErrorCode: Int, Codable {
        case badRequest = 400
        case unauthorized = 401
        case forbidden = 403
        case notFound = 404
        case versionMismatch = 409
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
    
    /// Validate `<root>/<relative>`: known root, no traversal, no absolute paths.
    static func parse(path: String) -> (root: Root, relativePath: String)? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.count >= 2,
              let root = Root(rawValue: components[0]),
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return (root, components.dropFirst().joined(separator: "/"))
    }
    
    /// Local folder for `root` on this device. `inbox` is a temp folder.
    static func directory(for root: Root) -> String {
        switch root {
        case .datas: return R.Path.Data
        case .nestopia: return R.Path.Nestopia
        case .bios: return R.Path.BIOS
        case .creamAsset: return CreamAsset.creamAssetDefaultURL().path
        case .inbox: return R.Path.Temp.appendingPathComponent("TransferInbox")
        }
    }
    
    /// Absolute local path for a validated wire path.
    static func localPath(for path: String) -> String? {
        guard let parsed = parse(path: path) else { return nil }
        return directory(for: parsed.root).appendingPathComponent(parsed.relativePath)
    }
    
    /// Wire path for a local file under one of the roots, used by the sender.
    static func wirePath(forLocalPath localPath: String) -> String? {
        let standardized = (localPath as NSString).standardizingPath
        for root in Root.allCases {
            let directory = (directory(for: root) as NSString).standardizingPath + "/"
            if standardized.hasPrefix(directory) {
                return root.rawValue + "/" + String(standardized.dropFirst(directory.count))
            }
        }
        return nil
    }
    
    /// Strong ETag from size and modification date; cheap and stable for unchanged files.
    static func etag(forFileAt path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date else { return nil }
        return "\"\(size.int64Value)-\(Int64(date.timeIntervalSince1970 * 1000))\""
    }
}

