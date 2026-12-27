//  FolderROM.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//  SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import CryptoKit

/// Only the small package descriptors travel with Game. File lists travel with the ROM.
struct FolderROM: Codable, Equatable {
    enum Platform: String, Codable, CaseIterable {
        case wiiU = "WiiU"

        var initialExtras: Data? {
            switch self {
            case .wiiU: return [ExtraKey.isExternalWiiU.rawValue: false].jsonData()
            }
        }

        var gameType: GameType {
            switch self {
            case .wiiU: return .wiiu
            }
        }
    }

    enum Role: String, Codable, CaseIterable {
        case base = "Base"
        case update = "Update"
        case dlc = "DLC"
    }

    struct Part: Codable, Equatable {
        let role: Role
        let version: Int
        let entry: String
        let size: Int64
        let manifestHash: String
    }

    struct File: Codable {
        let path: String
        let size: Int64
        let sha256: String

        func matches(_ url: URL, verifyHash: Bool) -> Bool {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.int64Value == size else { return false }
            return !verifyHash || TransferHashCache.shared.hash(ofFile: url.path)?.sha256 == sha256
        }
    }

    static let manifestName = "manic-manifest.json"
    static let fileExtension = "folderrom"
    let platform: Platform
    let titleID: String
    var parts: [Part]

    var id: String { "folder-" + (part(.base)?.manifestHash ?? "") }
    var size: Int64 { parts.reduce(0) { $0 + $1.size } }
    var relativePath: String { "Datas/\(platform.rawValue)/\(id)" }
    var root: URL { URL(fileURLWithPath: R.Path.Document).appendingPathComponent(relativePath, isDirectory: true) }

    static func rootPath(containing path: String) -> String? {
        guard path.hasPrefix("Datas/") else { return nil }
        let components = path.split(separator: "/", maxSplits: 3)
        guard components.count >= 3, components[2].hasPrefix("folder-"),
              Platform(rawValue: String(components[1])) != nil,
              isDigest(String(components[2].dropFirst(7))) else { return nil }
        return components.prefix(3).joined(separator: "/")
    }

    func part(_ role: Role) -> Part? { parts.first { $0.role == role } }

    func directory(_ role: Role) -> URL {
        root.appendingPathComponent(role.rawValue, isDirectory: true)
    }

    func launchURL(_ part: Part) -> URL {
        let dir = directory(part.role)
        return part.entry.isEmpty ? dir : dir.appendingPathComponent(part.entry)
    }

    var saveURL: URL? {
        switch platform {
        case .wiiU:
            return URL(fileURLWithPath: R.Path.MeloCafe)
                .appendingPathComponent("mlc01/usr/save/00050000/\(titleID.suffix(8))", isDirectory: true)
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).hexString
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    var valid: Bool {
        guard part(.base) != nil, Set(parts.map(\.role)).count == parts.count,
              parts.allSatisfy({ $0.version >= 0 && $0.size > 0 && $0.size < Int64.max / 4 && Self.isDigest($0.manifestHash) }) else { return false }
        switch platform {
        case .wiiU:
            return titleID.count == 16 && titleID.hasPrefix("00050000") && UInt64(titleID, radix: 16) != nil
                && parts.allSatisfy { $0.entry.isEmpty || $0.entry == "title.tmd" }
        }
    }

    static func safePath(_ path: String) -> Bool {
        !path.contains("\\") && !path.contains("\0") && !path.isEmpty &&
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    /// Reject links at every level, including an existing parent of a missing download.
    static func checkPath(_ url: URL, under root: URL) throws {
        let prefix = root.standardizedFileURL.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(prefix) else { throw Failure.invalid }
        var cursor = url
        while cursor.path.count > root.path.count {
            if (try? cursor.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { throw Failure.invalid }
            cursor.deleteLastPathComponent()
        }
    }

    private func manifest(_ part: Part) throws -> [File] {
        let url = directory(part.role).appendingPathComponent(Self.manifestName)
        try Self.checkPath(url, under: URL(fileURLWithPath: R.Path.Document))
        guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 64 * 1024 * 1024 else { throw Failure.invalid }
        let data = try Data(contentsOf: url)
        guard Self.digest(data) == part.manifestHash else { throw Failure.invalid }
        let files = try JSONDecoder().decode([File].self, from: data)
        var remaining = part.size
        var seen: Set<String> = [Self.manifestName]
        for file in files {
            guard Self.safePath(file.path), file.size >= 0, file.size <= remaining,
                  Self.isDigest(file.sha256), seen.insert(file.path).inserted else { throw Failure.invalid }
            remaining -= file.size
        }
        guard remaining == 0, part.entry.isEmpty || seen.contains(part.entry) else { throw Failure.invalid }
        return files
    }

    var isPresent: Bool {
        parts.allSatisfy { part in
            guard let files = try? manifest(part) else { return false }
            let dir = directory(part.role)
            return files.allSatisfy { $0.matches(dir.appendingPathComponent($0.path), verifyHash: false) }
        }
    }

    /// A directory may exist after an interrupted transfer or partial tvOS cache eviction.
    /// Both transports fetch only missing or mismatched files, including the manifest itself.
    func prepare(fetch: (URL, String) async throws -> Void) async throws {
        let documents = URL(fileURLWithPath: R.Path.Document)
        defer { TransferHashCache.shared.save() }
        for part in parts {
            let dir = directory(part.role)
            let list = dir.appendingPathComponent(Self.manifestName)
            try Self.checkPath(list, under: documents)
            let files: [File]
            do {
                files = try manifest(part)
            } catch {
                try await fetch(list, part.manifestHash)
                files = try manifest(part)
            }
            for file in files {
                let url = dir.appendingPathComponent(file.path)
                try Self.checkPath(url, under: documents)
                if file.matches(url, verifyHash: true) { continue }
                try await fetch(url, file.sha256)
                guard file.matches(url, verifyHash: true) else { throw Failure.invalid }
            }
            try restoreDirectories(part)
        }
    }

#if os(tvOS)
    /// An update may drop files while keeping the same role. Never prune saves or the shared core tree.
    func pruneTransferCache() throws {
        for role in Role.allCases {
            let dir = directory(role)
            try Self.checkPath(dir, under: URL(fileURLWithPath: R.Path.Document))
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            guard let part = part(role) else {
                try FileManager.default.removeItem(at: dir)
                continue
            }
            var keep = Set(try manifest(part).map(\.path))
            keep.insert(Self.manifestName)
            guard let iterator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                                               options: [.skipsHiddenFiles]) else { throw Failure.invalid }
            for case let item as URL in iterator {
                guard try item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                guard item.path.hasPrefix(dir.path + "/") else { throw Failure.invalid }
                let relative = String(item.path.dropFirst(dir.path.count + 1))
                if !keep.contains(relative) { try FileManager.default.removeItem(at: item) }
            }
        }
    }
#endif

    func restoreDirectories(_ part: Part) throws {
        switch platform {
        case .wiiU where part.entry.isEmpty:
            // Extracted updates may have an empty content folder. Neither transport sends empty folders.
            for name in ["code", "content", "meta"] {
                let url = directory(part.role).appendingPathComponent(name)
                try Self.checkPath(url, under: root)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
        default: break
        }
    }

    enum Failure: LocalizedError {
        case invalid, missingBase, duplicate, busy
        var errorDescription: String? {
            switch self {
            case .invalid: return R.string.localizable.unrecognizedGameFolder()
            case .missingBase: return R.string.localizable.folderROMMissingBase()
            case .duplicate: return R.string.localizable.folderROMAlreadyInstalled()
            case .busy: return R.string.localizable.folderROMChanged()
            }
        }
    }
}

extension Game {
    var isFolderROM: Bool { fileExtension == FolderROM.fileExtension }

    var folderROM: FolderROM? {
        guard isFolderROM, let value = getExtraString(key: ExtraKey.folderROM.rawValue),
              let rom = try? JSONDecoder().decode(FolderROM.self, from: Data(value.utf8)),
              rom.valid, rom.id == id, rom.platform.gameType == gameType else { return nil }
        return rom
    }
}
