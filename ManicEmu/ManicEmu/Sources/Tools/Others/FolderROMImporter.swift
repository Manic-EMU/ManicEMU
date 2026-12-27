//  FolderROMImporter.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//  SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import RealmSwift

struct FolderROMSource {
    let directory: URL
    let platform: FolderROM.Platform
    let titleID: String
    let role: FolderROM.Role
    let version: Int
    let name: String
    let entry: String
    let files: [String: URL]
}

enum FolderROMImporter {
    private typealias Failure = FolderROM.Failure
    private static let manager = FileManager.default

    struct Component: Codable, Equatable {
        let titleID: String
        let role: FolderROM.Role
        var contentID: String?
        var version: String?
    }

    struct Origin {
        let service: Int
        let path: String
        var expected: Component?
        var owner: String?

        func nested(_ directory: URL, under root: URL) throws -> Self {
            let relative = directory.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            if relative.isEmpty { return self }
            guard expected == nil, FolderROM.safePath(relative) else { throw Failure.invalid }
            return Self(service: service, path: path.appendingPathComponent(relative))
        }
    }

    private struct Staged {
        let origin: Origin?
        let platform: FolderROM.Platform
        let titleID: String
        let name: String
        let part: FolderROM.Part
        let directory: URL
    }

    private static func children(_ directory: URL) throws -> [URL] {
        let items = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey
        ], options: [.skipsHiddenFiles])
        for url in items {
            let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard v.isSymbolicLink != true, v.isDirectory == true || v.isRegularFile == true else { throw Failure.invalid }
        }
        return items
    }

    static func collectFiles(_ directory: URL, prefix: String, files: inout [String: URL]) throws {
        var pending = [(directory, prefix)]
        while let (dir, relative) = pending.popLast() {
            for item in try children(dir) {
                let path = relative.isEmpty ? item.lastPathComponent : relative + "/" + item.lastPathComponent
                guard FolderROM.safePath(path), files[path] == nil else { throw Failure.invalid }
                if try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    pending.append((item, path))
                } else {
                    files[path] = item
                }
            }
        }
    }

#if os(iOS) || os(tvOS)
    // Managed ROMs stay in Datas. Native installers own their files and library identity.
    private enum Source {
        case managed(FolderROMSource)
#if !SIMULATOR
        case vita(URL)
#endif
    }

    private static func discover(_ root: URL) throws -> [Source] {
        var sources = [Source]()
        var pending = [root]
        while let dir = pending.popLast() {
            let items = try children(dir)
#if !SIMULATOR
            if items.contains(where: { $0.lastPathComponent == "sce_sys" }),
               PSVFolderROM.recognizes(dir) {
                sources.append(.vita(dir))
                continue
            }
#endif
            var found: FolderROMSource?
            for platform in FolderROM.Platform.allCases {
                switch platform {
                case .wiiU: found = try WiiUFolderROM.identify(dir, children: items)
                }
                if found != nil { break }
            }
            if let found {
                sources.append(.managed(found))
            } else {
                for item in items where try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    pending.append(item)
                }
            }
        }
        guard !sources.isEmpty else { throw Failure.invalid }
        return sources
    }

    private static func stage(_ source: FolderROMSource, in temp: URL, origin: Origin?) throws -> Staged {
        let destination = temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var files = [FolderROM.File]()
        var size: Int64 = 0
        for path in source.files.keys.sorted() {
            guard let original = source.files[path], FolderROM.safePath(path),
                  try original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.invalid }
            let target = destination.appendingPathComponent(path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: original, to: target)
            guard let length = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failure.invalid }
            let digest = try FilesSyncHasher.sha256(of: target)
            size += Int64(length)
            files.append(.init(path: path, size: Int64(length), sha256: digest))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(files)
        guard data.count <= 64 * 1024 * 1024 else { throw Failure.invalid }
        try data.write(to: destination.appendingPathComponent(FolderROM.manifestName))
        let part = FolderROM.Part(role: source.role, version: source.version, entry: source.entry,
                                  size: size, manifestHash: FolderROM.digest(data))
        if let expected = origin?.expected {
            guard expected.titleID == source.titleID, expected.role == source.role,
                  expected.contentID == nil, expected.version == part.manifestHash,
                  source.role != .base || origin?.owner == "folder-" + part.manifestHash else { throw Failure.invalid }
        }
        return Staged(origin: origin, platform: source.platform, titleID: source.titleID, name: source.name, part: part, directory: destination)
    }

    private struct Selection {
#if !SIMULATOR
        var vita = [PSVFolderROM]()
#endif
        var files = [URL]()
        var folders = [Staged]()
        var errors = [String]()
        var vitaInstalled = false
    }

    /// Opening folders requires open-in-place. Give legacy importers private copies of ordinary files.
    private static func read(_ urls: [URL], into temp: URL, origins: [String: Origin]) throws -> Selection {
        var selection = Selection()
        let copies = temp.appendingPathComponent("Files", isDirectory: true)
        try manager.createDirectory(at: copies, withIntermediateDirectories: true)
        for original in urls {
            let access = original.startAccessingSecurityScopedResource()
            defer { if access { original.stopAccessingSecurityScopedResource() } }
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: original, options: .withoutChanges, error: &error) { url in
                do {
                    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values.isSymbolicLink != true else { throw Failure.invalid }
                    if values.isDirectory == true {
                        let origin = origins[original.path]
                        let sources = try discover(url)
                        for source in sources {
                            do {
                                switch source {
                                case .managed(let rom):
                                    selection.folders.append(try stage(rom, in: temp, origin: origin?.nested(rom.directory, under: url)))
#if !SIMULATOR
                                case .vita(let root):
                                    selection.vita.append(try PSVFolderROM(stage: root, in: temp, origin: origin?.nested(root, under: url)))
#endif
                                }
                            } catch {
                                selection.errors.append(error.localizedDescription)
                            }
                        }
                    } else {
                        var target = copies.appendingPathComponent(original.lastPathComponent)
                        if manager.fileExists(atPath: target.path) {
                            let unique = copies.appendingPathComponent(UUID().uuidString)
                            try manager.createDirectory(at: unique, withIntermediateDirectories: true)
                            target = unique.appendingPathComponent(original.lastPathComponent)
                        }
                        try manager.copyItem(at: url, to: target)
                        selection.files.append(target)
                    }
                } catch {
                    selection.errors.append(error.localizedDescription)
                }
            }
            if let error { selection.errors.append(error.localizedDescription) }
        }
        return selection
    }

    @MainActor private static var importing = false

    @MainActor static func start(_ urls: [URL], scene: UIWindowScene?, origins: [String: Origin] = [:],
                                 didRead: @escaping () -> Void = {}) {
        guard !importing else {
            didRead()
            UIView.makeToast(message: Failure.busy.localizedDescription)
            return
        }
        importing = true
        let temporary = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        UIView.makeLoading()
        Task {
            var selection = Selection()
            do {
                selection = try await Task.detached(priority: .userInitiated) {
                    var result = try read(urls, into: temporary, origins: origins)
#if !SIMULATOR
                    if !result.vita.isEmpty {
                        result.vitaInstalled = PSVFolderROM.install(result.vita, errors: &result.errors)
                    }
#endif
                    return result
                }.value
            } catch {
                selection.errors.append(error.localizedDescription)
            }
            didRead()
            UIView.hideLoading()
            let groups = Dictionary(grouping: selection.folders) {
                $0.platform.rawValue + "/" + $0.titleID + "/" + ($0.origin?.owner ?? "")
            }
            var changed = selection.vitaInstalled
            for group in groups.values {
                do {
                    if try await install(group) { changed = true }
                    else { selection.errors.append(Failure.duplicate.localizedDescription) }
                } catch is CancellationError {
                    continue
                } catch {
                    selection.errors.append(error.localizedDescription)
                }
            }
            importing = false
            func finish() {
                DispatchQueue.global(qos: .utility).async { try? manager.removeItem(at: temporary) }
            }
            func importFiles() {
                if selection.files.isEmpty { finish() }
                else { FilesImporter.importFiles(urls: selection.files, in: scene) { _ in finish() } }
            }
            if changed { UIView.makeToast(message: R.string.localizable.importGameSuccessTitle()) }
            if selection.errors.isEmpty {
                importFiles()
            } else {
                UIView.makeAlert(title: R.string.localizable.importErrorTitle(),
                                 detail: selection.errors.joined(separator: "\n"),
                                 cancelTitle: R.string.localizable.confirmTitle(), hideAction: { _ in importFiles() })
            }
        }
    }

    /// Multiple editions can have the same Cafe title ID. Only the base content determines ownership.
    @MainActor private static func install(_ group: [Staged]) async throws -> Bool {
        guard let first = group.first else { throw Failure.invalid }
        let realm = Database.realm
        var bases = [String: Staged]()
        var addons = [Staged]()
        for item in group where item.part.role == .base {
            bases["folder-" + item.part.manifestHash] = item
        }
        for role in [FolderROM.Role.update, .dlc] {
            let matches = group.filter { $0.part.role == role }
            if let newest = matches.max(by: { $0.part.version < $1.part.version }) {
                guard !matches.contains(where: { $0.part.version == newest.part.version && $0.part != newest.part }) else {
                    throw Failure.invalid
                }
                addons.append(newest)
            }
        }
        var candidates = bases.mapValues(\.name)
        if bases.isEmpty {
            for game in realm.objects(Game.self).where({ !$0.isDeleted }) where game.isFolderROM {
                if let owner = first.origin?.owner, owner != game.id { continue }
                if let rom = game.folderROM, rom.platform == first.platform, rom.titleID == first.titleID {
                    candidates[game.id] = game.displayName
                }
            }
        }
        guard !candidates.isEmpty else { throw Failure.missingBase }
        let ids = candidates.keys.sorted()
        var selected = ids[0]
        if !addons.isEmpty && ids.count > 1 {
            let index: Int? = await withCheckedContinuation { continuation in
                ChevronSheetView.show(title: R.string.localizable.folderROMChooseBase(),
                                      stringOptions: ids.map { "\(candidates[$0] ?? "") · \($0.suffix(8))" }) {
                    continuation.resume(returning: $0)
                }
            }
            guard let index else { throw CancellationError() }
            selected = ids[index]
        }
        var changed = false
        for id in ids where bases[id] != nil || id == selected {
            let existing = realm.object(ofType: Game.self, forPrimaryKey: id)
            let base = bases[id]
            let old = existing?.isDeleted == false ? existing?.folderROM : nil
            guard existing == nil || existing?.folderROM != nil, old != nil || base != nil,
                  old == nil || (old?.titleID == first.titleID && old?.platform == first.platform) else { throw Failure.busy }
            var rom = old ?? FolderROM(platform: first.platform, titleID: first.titleID, parts: [])
            let unchanged = old.map { previous in
                group.contains { previous.part($0.part.role) == $0.part }
            } ?? false
            var complete = false
            if unchanged, let old {
                complete = await Task.detached(priority: .userInitiated) {
                    do {
                        try await old.prepare { _, _ in throw Failure.invalid }
                        return true
                    } catch {
                        return false
                    }
                }.value
                guard existing?.isInvalidated == false, existing?.folderROM == old, existing?.isDeleted == false else {
                    throw Failure.busy
                }
            }
            let incoming = [base].compactMap { $0 } + (selected == id ? addons : [])
            var changes = [FolderROM.Role: URL]()
            for item in incoming {
                let part = item.part
                if let current = rom.part(part.role) {
                    if current.version > part.version { continue }
                    if current == part && complete { continue }
                    if current.version == part.version && current != part { throw Failure.duplicate }
                }
                rom.parts.removeAll { $0.role == part.role }
                rom.parts.append(part)
                changes[part.role] = item.directory
            }
            guard !changes.isEmpty else { continue }
            guard rom.valid, rom.id == id else { throw Failure.invalid }
            let game = existing ?? Game()
            if existing == nil {
                game.id = id
                game.name = base?.name ?? first.name
                game.fileExtension = FolderROM.fileExtension
                game.gameType = rom.platform.gameType
                game.importDate = Date()
                game.extras = rom.platform.initialExtras
                FilesSyncPolicy.applyDefaultROMSyncFlag(to: game)
            }
            try commit(rom, game: game, changes: changes, removed: [])
#if os(tvOS)
            for item in incoming where changes[item.part.role] == item.directory {
                TVStorage.shared.recordFolder(game: game, origin: item.origin,
                    component: Component(titleID: item.titleID, role: item.part.role, version: item.part.manifestHash))
            }
#endif
            if existing == nil {
                OnlineCoverManager.shared.addCoverMatch(OnlineCoverManager.CoverMatch(game: game))
            }
            changed = true
        }
        return changed
    }
#endif

    /// Keep partially downloaded games recoverable until the library deletion commits.
    static func removeGames(_ folders: [FolderROM], installedRoots: [URL], write: (Realm) throws -> Void) throws {
        var backups = [URL: URL]()
        do {
            for root in folders.map(\.root) + installedRoots {
                try FolderROM.checkPath(root, under: URL(fileURLWithPath: R.Path.Document))
                guard manager.fileExists(atPath: root.path) else { continue }
                let backup = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try manager.moveItem(at: root, to: backup)
                backups[root] = backup
            }
            let realm = Database.realm
            try realm.write { try write(realm) }
        } catch {
            for (root, backup) in backups { try manager.moveItem(at: backup, to: root) }
            throw error
        }
        discardBackups(Array(backups.values))
        FilesSyncManager.shared.noteFolderRemoval(folders.map(\.root) + installedRoots)
    }

    private static func discardBackups(_ urls: [URL]) {
        DispatchQueue.global(qos: .utility).async {
            for url in urls { try? manager.removeItem(at: url) }
        }
    }

    static func remove(_ role: FolderROM.Role, from game: Game) throws {
        guard role != .base, var rom = game.folderROM, rom.part(role) != nil else { throw Failure.invalid }
        rom.parts.removeAll { $0.role == role }
        try commit(rom, game: game, changes: [:], removed: [role])
#if os(tvOS)
        TVStorage.shared.removeFolder(gameID: game.id, role: role)
#endif
    }

    /// Stage outside Documents. Swap only the affected roles, keeping old files until Realm commits.
    private static func commit(_ rom: FolderROM, game: Game, changes: [FolderROM.Role: URL],
                               removed: [FolderROM.Role]) throws {
        guard !PlayViewController.isGaming else { throw Failure.busy }
        let realm = Database.realm
        let previous = game.folderROM
        let encoded = String(decoding: try JSONEncoder().encode(rom), as: UTF8.self)
        guard let extras = Game.updateExtra(extras: game.extras ?? Data(), key: ExtraKey.folderROM.rawValue,
                                            value: encoded) else { throw Failure.invalid }
        let roles = Array(changes.keys) + removed
        var backups = [URL: URL]()
        var installed = [URL]()
        try FolderROM.checkPath(rom.root, under: URL(fileURLWithPath: R.Path.Document))
        do {
            for role in roles {
                let target = rom.directory(role)
                try FolderROM.checkPath(target, under: rom.root)
                if manager.fileExists(atPath: target.path) {
                    // Keep rollback copies outside the staging area so a restore error cannot discard them.
                    let backup = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try manager.moveItem(at: target, to: backup)
                    backups[target] = backup
                }
                if let source = changes[role], let part = rom.part(role) {
                    try manager.createDirectory(at: rom.root, withIntermediateDirectories: true)
                    try manager.moveItem(at: source, to: target)
                    installed.append(target)
                    try rom.restoreDirectories(part)
                }
            }
            try realm.write {
                game.extras = extras
                game.isDeleted = false
                if game.realm == nil { realm.add(game) }
            }
        } catch {
            for target in installed { try? manager.removeItem(at: target) }
            for (target, backup) in backups { try manager.moveItem(at: backup, to: target) }
            throw error
        }
        discardBackups(Array(backups.values))
        let sync = FilesSyncManager.shared
        for role in roles {
            let url = rom.directory(role)
            if removed.contains(role) || backups[url] != nil { sync.noteLocalRemoval(at: url) }
        }
        // A size change can unblock the base when a large add-on was removed.
        sync.folderROMChanged(game, previous: previous, roles: roles)
    }
}
