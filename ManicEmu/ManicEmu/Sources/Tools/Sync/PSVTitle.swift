//  PSVTitle.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//  SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Darwin
import RealmSwift

/// Installed content is identical for folders, packages and archives. Only the
/// descriptor goes in Realm. The file inventory lives outside the game's files.
struct PSVTitle: Codable, Equatable {
    static let core = EmulationCore.Vita3K.name
    static let ux = core + "/vita/ux0"
    static let saves = ux + "/user/00/savedata"
    static let firmware = ["os0", "pd0", "sa0", "vs0"].map { core + "/vita/" + $0 }
    private static let indexes = core + "/ManicTitles"
    private static var documents: URL { URL(fileURLWithPath: R.Path.Document) }
    private static let manager = FileManager.default

    let id: String
    let addcont: String
    let savedata: String
    private(set) var size: Int64 = 0
    private(set) var hash: String?

    var app: String { Self.ux + "/app/" + id }
    var save: String { Self.saves + "/" + savedata }
    var index: String { Self.indexes + "/" + id }
    var manifest: String { index + "/" + FolderROM.manifestName }
    var content: [String] {
        var paths = [app, Self.ux + "/patch/" + id, Self.ux + "/license/" + id, Self.ux + "/addcont/" + id]
        if addcont != id { paths.append(Self.ux + "/addcont/" + addcont) }
        return paths
    }
    var roots: [String] { content + [index] }
    var urls: [URL] { roots.map(Self.directory) }

    static func directory(_ relative: String) -> URL {
        documents.appendingPathComponent(relative, isDirectory: true)
    }

    static func validID(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// Recognize the whole installation namespace even before its Realm record arrives.
    static func root(of path: String) -> String? {
        guard path.hasPrefix(core + "/") else { return nil }
        if path.hasPrefix(indexes + "/") {
            return path.split(separator: "/", maxSplits: 3).prefix(3).joined(separator: "/")
        }
        guard path.hasPrefix(ux + "/") else { return nil }
        let parts = path.split(separator: "/", maxSplits: 5)
        guard parts.count >= 5, ["app", "patch", "addcont", "license"].contains(String(parts[3])) else { return nil }
        return parts.prefix(5).joined(separator: "/")
    }

    init?(id: String) {
        guard Self.validID(id) else { return nil }
        self.id = id
        let url = Self.directory(Self.ux + "/app/" + id).appendingPathComponent("sce_sys/param.sfo")
        let data: Data?
        if (try? FolderROM.checkPath(url, under: Self.documents)) != nil,
           let length = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, length <= 1_048_576 {
            data = try? Data(contentsOf: url)
        } else {
            data = nil
        }
        func field(_ key: String) -> String? {
            guard let data, let value = PSVEmulatorBridge.sfoValue(key, in: data), Self.validID(value) else { return nil }
            return value
        }
        addcont = field("INSTALL_DIR_ADDCONT") ?? id
        savedata = field("INSTALL_DIR_SAVEDATA") ?? field("SAVEDATA") ?? id
    }

    init?(game: Game) {
        guard game.gameType == .psv else { return nil }
        if let raw = game.getExtraString(key: ExtraKey.psvInstallation.rawValue),
           let descriptor = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)),
           descriptor.id == game.psvTitleID, Self.validID(descriptor.id),
           Self.validID(descriptor.addcont), Self.validID(descriptor.savedata),
           descriptor.size > 0, FolderROM.isDigest(descriptor.hash ?? "") {
            self = descriptor
        } else {
            self.init(id: game.psvTitleID)
        }
    }

    // A legacy row may learn its shared directory IDs only after param.sfo arrives.
    func matches(_ game: Game) -> Bool {
        guard !game.isDeleted, let current = Self(game: game) else { return false }
        return current.id == id && current.hash == hash
    }

    var hasBase: Bool {
        let base = Self.directory(app)
        let sfo = base.appendingPathComponent("sce_sys/param.sfo")
        let executable = base.appendingPathComponent("eboot.bin")
        guard (try? FolderROM.checkPath(sfo, under: Self.documents)) != nil,
              let attributes = try? executable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let length = try? sfo.resourceValues(forKeys: [.fileSizeKey]).fileSize, length <= 1_048_576,
              let data = try? Data(contentsOf: sfo) else { return false }
        return PSVEmulatorBridge.sfoValue("TITLE_ID", in: data) == id
    }

    func inventory() throws -> [FolderROM.File] {
        let url = FilesSyncPolicy.localURL(relativePath: manifest)
        try FolderROM.checkPath(url, under: Self.documents)
        guard let hash, let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              bytes <= 64 * 1024 * 1024 else { throw FolderROM.Failure.invalid }
        let data = try Data(contentsOf: url)
        guard FolderROM.digest(data) == hash else { throw FolderROM.Failure.invalid }
        let files = try JSONDecoder().decode([FolderROM.File].self, from: data)
        var remaining = size
        var paths = Set<String>()
        for file in files {
            guard let root = Self.root(of: file.path), content.contains(root), file.path != root,
                  FolderROM.safePath(file.path), paths.insert(file.path).inserted,
                  FolderROM.isDigest(file.sha256), file.size >= 0, file.size <= remaining else { throw FolderROM.Failure.invalid }
            remaining -= file.size
        }
        guard remaining == 0, paths.contains(app + "/eboot.bin"), paths.contains(app + "/sce_sys/param.sfo") else {
            throw FolderROM.Failure.invalid
        }
        return files
    }

    var isPresent: Bool {
        guard hasBase else { return false }
        guard hash != nil else { return true }
        guard let files = try? inventory() else { return false }
        return files.allSatisfy { $0.matches(FilesSyncPolicy.localURL(relativePath: $0.path), verifyHash: false) }
    }

    /// A cloud or TV cache can have an old update with the same file names and sizes.
    func prepare(fetch: (URL, String) async throws -> Void) async throws {
        guard let hash else {
            guard hasBase else { throw FolderROM.Failure.missingBase }
            return
        }
        defer { TransferHashCache.shared.save() }
        let files: [FolderROM.File]
        do {
            files = try inventory()
        } catch {
            let url = FilesSyncPolicy.localURL(relativePath: manifest)
            try FolderROM.checkPath(url, under: Self.documents)
            try await fetch(url, hash)
            files = try inventory()
        }
        for file in files {
            let url = FilesSyncPolicy.localURL(relativePath: file.path)
            try FolderROM.checkPath(url, under: Self.documents)
            if file.matches(url, verifyHash: true) { continue }
            try await fetch(url, file.sha256)
            guard file.matches(url, verifyHash: true) else { throw FolderROM.Failure.invalid }
        }
        guard hasBase else { throw FolderROM.Failure.missingBase }
    }

    // Legacy installs have no inventory. Count each path once across the two replicas.
    func legacySize() -> Int64 {
        var sizes = [String: Int64]()
        for root in content {
            for (path, file) in FilesSyncIO.enumerateLocalFiles(root: Self.directory(root)) {
                sizes[path] = file.size
            }
            for path in FilesSyncCloudMirror.presentPaths(matchingPrefix: root) {
                sizes[path] = max(sizes[path] ?? 0, FilesSyncCloudMirror.entry(for: path)?.size ?? 0)
            }
        }
        return sizes.values.reduce(0) { total, bytes in
            bytes >= 0 && Int64.max - total >= bytes ? total + bytes : Int64.max
        }
    }

    static func live(in realm: Realm) -> [PSVTitle] {
        realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == .psv }.compactMap { Self(game: $0) }
    }

    /// Remove only empty parents, stopping at the title boundary. A recursive
    /// delete here could race a reinstallation or remove a sibling DLC.
    static func pruneEmptyParents(of file: URL, root: String) {
        let boundary = directory(root).standardizedFileURL.path
        var parent = file.deletingLastPathComponent().standardizedFileURL
        while parent.path == boundary || parent.path.hasPrefix(boundary + "/") {
            guard rmdir(parent.path) == 0 else { break }
            parent.deleteLastPathComponent()
        }
    }

    static func remove(_ paths: Set<String>) throws {
        for path in paths {
            let url = directory(path)
            try FolderROM.checkPath(url, under: documents)
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
        }
    }

    /// The core has finished merging patches at this point. Hash the final files,
    /// never the original archive or the temporary patch directory.
    private mutating func capture() throws {
        guard hasBase else { throw FolderROM.Failure.missingBase }
        var files = [FolderROM.File]()
        for root in content {
            let directory = Self.directory(root)
            try FolderROM.checkPath(directory, under: Self.documents)
            guard Self.manager.fileExists(atPath: directory.path) else { continue }
            var sources = [String: URL]()
            try FolderROMImporter.collectFiles(directory, prefix: root, files: &sources)
            for (path, url) in sources {
                guard let digest = TransferHashCache.shared.hash(ofFile: url.path) else { throw FolderROM.Failure.invalid }
                files.append(.init(path: path, size: digest.size, sha256: digest.sha256))
                size += digest.size
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(files.sorted { $0.path < $1.path })
        guard data.count <= 64 * 1024 * 1024 else { throw FolderROM.Failure.invalid }
        hash = FolderROM.digest(data)
        let url = FilesSyncPolicy.localURL(relativePath: manifest)
        try FolderROM.checkPath(url, under: Self.documents)
        try Self.manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func didInstall(_ ids: Set<String>) {
        PSVEmulatorBridge.installationLock.lock()
        defer { PSVEmulatorBridge.installationLock.unlock() }
        let realm = Database.realm
        let games = realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == .psv }
        let affected = Set(games.compactMap { game -> String? in
            guard let title = Self(game: game), ids.contains(title.id) || ids.contains(title.addcont) else { return nil }
            return title.id
        })
        for id in affected {
            guard var title = Self(id: id) else { continue }
            let rows = Array(games.filter { $0.psvTitleID == id })
            let previous = rows.first.flatMap { Self(game: $0) }
            let oldFiles = (try? previous?.inventory()) ?? []
            do {
                try title.capture()
                let raw = String(decoding: try JSONEncoder().encode(title), as: UTF8.self)
                try realm.write {
                    for game in rows where !game.isDeleted {
                        if let extras = game.extras {
                            game.extras = Game.updateExtra(extras: extras, key: ExtraKey.psvInstallation.rawValue, value: raw)
                        } else {
                            game.extras = [ExtraKey.psvInstallation.rawValue: raw].jsonData()
                        }
                    }
                }
                let lost = oldFiles.compactMap { file -> URL? in
                    let url = FilesSyncPolicy.localURL(relativePath: file.path)
                    return manager.fileExists(atPath: url.path) ? nil : url
                }
                if rows.contains(where: { FilesSyncPolicy.shouldSyncROM($0) }) {
                    FilesSyncManager.shared.psvInstalled(title, removed: lost)
                }
            } catch {
                Log.error("PSV inventory failed for \(id): \(error)")
            }
        }
        TransferHashCache.shared.save()
    }
}
