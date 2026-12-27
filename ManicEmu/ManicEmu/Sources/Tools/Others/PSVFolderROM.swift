//  PSVFolderROM.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//  SPDX-License-Identifier: AGPL-3.0-or-later

#if (os(iOS) || os(tvOS)) && !SIMULATOR
import Foundation
import RealmSwift
import vita3K

/// A single Vita content root. The core owns the installed copy under ux0.
struct PSVFolderROM {
    private typealias Failure = FolderROM.Failure
    private static let manager = FileManager.default
    let titleID: String
    private let origin: FolderROMImporter.Origin?
    private let directory: URL
    private let role: FolderROM.Role
    private let contentID: String
    private let version: String

    static func recognizes(_ directory: URL) -> Bool {
        manager.fileExists(atPath: directory.appendingPathComponent("sce_sys/param.sfo").path)
    }

    init(stage root: URL, in temporary: URL, origin: FolderROMImporter.Origin?) throws {
        self.origin = origin
        var files = [String: URL]()
        try FolderROMImporter.collectFiles(root, prefix: "", files: &files)
        guard let sfo = files["sce_sys/param.sfo"], files["theme.xml"] == nil,
              let size = try sfo.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (20...1_048_576).contains(size) else { throw Failure.invalid }
        let data = try Data(contentsOf: sfo)
        func field(_ name: String) -> String {
            PSVEmulatorBridge.sfoValue(name, in: data) ?? ""
        }
        titleID = field("TITLE_ID")
        contentID = field("CONTENT_ID")
        version = field("APP_VER")
        guard titleID.range(of: "^[A-Z0-9]{9}$", options: .regularExpression) != nil,
              contentID.isEmpty || (contentID.range(of: "^[A-Z0-9]{6}-[A-Z0-9]{9}_[0-9]{2}-[A-Za-z0-9_-]{16}$", options: .regularExpression) != nil
                                    && contentID.dropFirst(7).prefix(9) == titleID) else { throw Failure.invalid }
        switch field("CATEGORY") {
        case "gd" where files["eboot.bin"] != nil: role = .base
        case "gp": role = .update
        case "ac" where !contentID.isEmpty: role = .dlc
        default: throw Failure.invalid
        }
        if let expected = origin?.expected {
            guard titleID == expected.titleID, contentID == expected.contentID, version == expected.version,
                  role == expected.role || (role == .update && expected.role == .base && files["mai_moe/mai.suprx"] != nil)
            else { throw Failure.invalid }
        }
        directory = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for (path, file) in files {
            let target = directory.appendingPathComponent(path)
            try Self.manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if file == sfo {
                try data.write(to: target)
            } else {
                try Self.manager.copyItem(at: file, to: target)
            }
        }
    }

    private static func installOrder(_ a: Self, _ b: Self) -> Bool {
        if a.titleID != b.titleID { return a.titleID < b.titleID }
        let left = a.origin?.expected?.role ?? a.role
        let right = b.origin?.expected?.role ?? b.role
        if left != right { return left == .base || right == .dlc }
        return a.version.compare(b.version, options: .numeric) == .orderedDescending
    }

    private struct Installation {
        let app: PSVInstalledApp
        let component: FolderROMImporter.Component
        let origin: FolderROMImporter.Origin?
        let undo: () throws -> Void
    }

    static func install(_ titles: [Self], errors: inout [String]) -> Bool {
        PSVEmulatorBridge.installationLock.lock()
        defer { PSVEmulatorBridge.installationLock.unlock() }
        PSVEmulatorBridge.prepare()
        var installed = [Installation]()
        var apps = [String: PSVInstalledApp]()
        let existing = PSVTitle.live(in: Database.realm)
        var checked = Set<String>()
#if os(tvOS)
        var repairs = [String: Repair]()
#endif
        for title in titles.sorted(by: installOrder) {
            do {
                var repair = false
                if checked.insert(title.titleID).inserted,
                   let owner = existing.first(where: { $0.id == title.titleID }), owner.hash != nil, !owner.isPresent {
#if os(tvOS)
                    guard TVStorage.shared.currentMode == .local else { throw Failure.busy }
                    repairs[title.titleID] = Repair(owner)
#else
                    if owner.hasBase { checked.remove(title.titleID); throw Failure.busy }
#endif
                }
#if os(tvOS)
                if let damaged = repairs[title.titleID] {
                    if title.role == .dlc {
                        if damaged.needsApp && apps[title.titleID] == nil { throw Failure.missingBase }
                        guard damaged.needsDLC(title.contentID) else { continue }
                        repair = true
                    } else {
                        guard damaged.needsApp else { continue }
                        if apps[title.titleID] == nil {
                            guard title.role == .base || title.isStandalone else { throw Failure.missingBase }
                            repair = true
                        }
                    }
                }
#endif
                let result = try title.install(repair: repair)
                installed.append(result)
                apps[title.titleID] = result.app
            } catch Failure.duplicate where apps[title.titleID] != nil {
                continue
            } catch {
                errors.append("\(title.titleID) · \(error.localizedDescription)")
            }
        }
#if os(tvOS)
        // Never publish a shorter inventory just because a repair source was unavailable.
        for (id, repair) in repairs where apps[id] != nil {
            let changes = installed.filter { $0.component.titleID == id }
            guard !repair.complete(changes.map(\.component)) else { continue }
            for item in changes.reversed() {
                do { try item.undo() } catch { errors.append(error.localizedDescription) }
            }
            installed.removeAll { $0.component.titleID == id }
            apps[id] = nil
            Vita3KCore.shared.refreshInstalledApps()
            errors.append("\(id) · \(R.string.localizable.tvFolderRepairIncomplete())")
        }
#endif
        guard !installed.isEmpty else { return false }
        do {
            try FilesImporter.registerPSVFolders(Array(apps.values))
#if os(tvOS)
            let records = installed.map { ($0.component, $0.origin) }
            DispatchQueue.main.async {
                let games = Database.realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == .psv }
                for (component, origin) in records {
                    guard let game = games.first(where: { $0.psvTitleID == component.titleID }) else { continue }
                    TVStorage.shared.recordFolder(game: game, origin: origin, component: component)
                }
            }
#endif
            return true
        } catch {
            errors.append(error.localizedDescription)
            for item in installed.reversed() {
                do { try item.undo() } catch { errors.append(error.localizedDescription) }
            }
            Vita3KCore.shared.refreshInstalledApps()
            return false
        }
    }

#if os(tvOS)
    /// Updates merge into app. A missing DLC can be repaired without replacing that merged app.
    private struct Repair {
        let needsApp: Bool
        let needsUpdate: Bool
        let missingDLC: Set<String>

        init(_ owner: PSVTitle) {
            let known = TVStorage.shared.recoveryEntries.compactMap(\.folder).filter { $0.titleID == owner.id }
            let missing = (try? owner.inventory())?.filter {
                !$0.matches(FilesSyncPolicy.localURL(relativePath: $0.path), verifyHash: false)
            }
            let prefix = PSVTitle.ux + "/addcont/" + owner.id + "/"
            needsApp = !owner.hasBase || missing == nil || missing?.contains { !$0.path.hasPrefix(prefix) } == true
            needsUpdate = needsApp && known.contains { $0.role == .update }
            if let missing {
                missingDLC = Set(missing.compactMap { file -> String? in
                    guard file.path.hasPrefix(prefix) else { return nil }
                    return file.path.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
                })
            } else {
                missingDLC = Set(known.filter { $0.role == .dlc }.compactMap { $0.contentID.map { String($0.suffix(16)) } })
            }
        }

        func needsDLC(_ content: String) -> Bool { missingDLC.contains(String(content.suffix(16))) }

        func complete(_ changes: [FolderROMImporter.Component]) -> Bool {
            if needsApp && !changes.contains(where: { $0.role == .base }) { return false }
            if needsUpdate && !changes.contains(where: { $0.role == .update }) { return false }
            let restored = changes.filter { $0.role == .dlc }.compactMap { $0.contentID.map { String($0.suffix(16)) } }
            return missingDLC.isSubset(of: restored)
        }
    }
#endif

    private var isStandalone: Bool {
        role == .update && Self.manager.fileExists(atPath: directory.appendingPathComponent("mai_moe/mai.suprx").path)
    }

    private func install(repair: Bool) throws -> Installation {
        let core = Vita3KCore.shared
        guard core.state == .stopped else { throw Failure.busy }
        let manager = Self.manager
        let root = PSVEmulatorBridge.vitaRoot.appendingPathComponent("ux0", isDirectory: true)
        let app = root.appendingPathComponent("app/\(titleID)", isDirectory: true)
        let patch = root.appendingPathComponent("patch/\(titleID)", isDirectory: true)
        let target = role == .dlc ? root.appendingPathComponent("addcont/\(titleID)/\(contentID.suffix(16))", isDirectory: true) : app
        let license = root.appendingPathComponent("license/\(titleID)", isDirectory: true)
        for path in [app, patch, target, license] {
            try FolderROM.checkPath(path, under: PSVEmulatorBridge.storageRoot)
        }
        let installed = (!repair || role == .dlc) && manager.fileExists(atPath: app.appendingPathComponent("eboot.bin").path)
        if role == .dlc && !installed { throw Failure.missingBase }
        if !repair && role == .base && manager.fileExists(atPath: app.path) { throw Failure.duplicate }
        if role == .update && manager.fileExists(atPath: patch.path) { throw Failure.busy }
        if role == .update && !installed && !isStandalone {
            throw Failure.missingBase
        }
        let replacing = manager.fileExists(atPath: target.path)
        let effectiveRole: FolderROM.Role = role == .update && !installed ? .base : role
        if let expected = origin?.expected, expected.role != effectiveRole { throw Failure.missingBase }
        if replacing && !repair {
            let sfo = try Data(contentsOf: target.appendingPathComponent("sce_sys/param.sfo"))
            guard PSVEmulatorBridge.sfoValue("TITLE_ID", in: sfo) == titleID else { throw Failure.invalid }
            let old = PSVEmulatorBridge.sfoValue("APP_VER", in: sfo) ?? ""
            guard !version.isEmpty, version.compare(old, options: .numeric) == .orderedDescending else { throw Failure.duplicate }
        }

        // Updates merge into app. Keep a rollback copy until both the native install and Realm commit succeed.
        let backup = directory.appendingPathExtension("previous")
        let previousLicense = directory.appendingPathExtension("license")
        let hadLicense = manager.fileExists(atPath: license.path)
        if hadLicense { try manager.copyItem(at: license, to: previousLicense) }
        if replacing {
            if repair || role == .dlc { try manager.moveItem(at: target, to: backup) }
            else { try manager.copyItem(at: target, to: backup) }
        }
        func undo() throws {
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            if replacing { try manager.moveItem(at: backup, to: target) }
            if role == .update && manager.fileExists(atPath: patch.path) { try manager.removeItem(at: patch) }
            if manager.fileExists(atPath: license.path) { try manager.removeItem(at: license) }
            if hadLicense { try manager.moveItem(at: previousLicense, to: license) }
        }
        do {
            let apps = try PSVEmulatorBridge.installFile(at: directory, zrif: nil)
            guard let entry = apps.first(where: { $0.titleID == titleID }),
                  manager.fileExists(atPath: target.appendingPathComponent("sce_sys/param.sfo").path),
                  manager.fileExists(atPath: app.appendingPathComponent("eboot.bin").path) else { throw Failure.invalid }
            let component = FolderROMImporter.Component(titleID: titleID, role: effectiveRole, contentID: contentID, version: version)
            return Installation(app: entry, component: component, origin: origin, undo: undo)
        } catch {
            defer { core.refreshInstalledApps() }
            try undo()
            throw error
        }
    }
}
#endif
