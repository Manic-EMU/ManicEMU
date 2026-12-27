//
//  TVStorage.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import IceCream
import KeychainAccess
import CloudServiceKit
import RealmSwift

/// Where the Apple TV library lives. Inactive modes sit in `Caches/Modes/<folder>`. The active one is the real
/// directory `Caches/Runtime`, so `R.Path.Document` / `R.Path.Library` never change. tvOS refuses `symlink`.
/// iCloud is not a separate library: Local stores files on this Apple TV, and Settings can sync that library.
enum TVStorageMode: Equatable {
    /// Data stored on this Apple TV. iCloud sync is optional and follows the iOS switch.
    case local
    /// Borrowed from an iPhone / iPad host; the host owns the data.
    case transfer(hostId: String)
    
    /// Folder name under `Caches/Modes`.
    var folderName: String {
        switch self {
        case .local: return "Local"
        case .transfer(let hostId):
            let safeId = hostId.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
            return "Transfer-" + String(String.UnicodeScalarView(safeId))
        }
    }
    
    /// Value persisted in UserDefaults.
    var storageValue: String {
        switch self {
        case .local: return "local"
        case .transfer(let hostId): return "transfer:" + hostId
        }
    }
    
    init?(storageValue: String) {
        // `icloud` is the pre-merge mode. Treat it as Local so a missed rewrite still focuses the right card.
        if storageValue == "local" || storageValue == "icloud" {
            self = .local
        } else if storageValue.hasPrefix("transfer:") {
            self = .transfer(hostId: String(storageValue.dropFirst("transfer:".count)))
        } else {
            return nil
        }
    }
    
    var title: String {
        switch self {
        case .local: return R.string.localizable.tvModeLocalTitle()
        case .transfer: return R.string.localizable.tvModeTransferTitle()
        }
    }
    
    var isTransfer: Bool {
        if case .transfer = self { return true }
        return false
    }
}

final class TVStorage {
    static let shared = TVStorage()
    
    // MARK: Paths
    
    static let cachesPath = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first!
    /// Real directory of the active mode. Switched by renaming, not by a symlink.
    static let runtimeRootPath = cachesPath.appendingPathComponent("Runtime")
    static let runtimeDocumentPath = runtimeRootPath.appendingPathComponent("Documents")
    static let runtimeLibraryPath = runtimeRootPath.appendingPathComponent("Library")
    /// Large resources (System.bundle, Libretro assets, caches) shared by every mode.
    static let sharedRootPath = cachesPath.appendingPathComponent("Shared")
    static let sharedCachePath = sharedRootPath.appendingPathComponent("Caches")
    static let modesRootPath = cachesPath.appendingPathComponent("Modes")
    /// Target of the symlink before any mode is chosen, so early writes never turn Runtime into a real folder.
    private static let idleFolderName = "Idle"
    private static let sentinelName = ".manic-sentinel"
    
    private enum DefaultKey {
        static let lastMode = "TVStorageLastMode"
        static let initializedModes = "TVStorageInitializedModes"
        static let recoveryIndex = "TVStorageRecoveryIndex"
        static let runtimeFolder = "TVStorageRuntimeFolder"
        static let mergedICloudMode = "TVStorageMergedICloudMode"
    }
    
    /// Folder name used before iCloud was folded into Local.
    private static let legacyICloudFolder = "iCloud"
    /// Same UserDefaults key as `Settings.iCloudSyncEnable`. Written here so migration does not start sync.
    private static let iCloudSyncEnableKey = "iCloudSyncEnable"
    
    /// Result of switching the runtime root.
    struct Activation {
        let realmURL: URL
        let creamAssetURL: URL
        /// The mode had been set up before but its folder was purged by the system.
        let wasPurged: Bool
    }
    
    /// Bumped on every activation; shared caches of Realm objects compare against it.
    private(set) var generation = 0
    private(set) var currentMode: TVStorageMode?
    
    var lastMode: TVStorageMode? {
        UserDefaults.standard.string(forKey: DefaultKey.lastMode).flatMap(TVStorageMode.init(storageValue:))
    }
    
    /// Short text for the Settings row.
    var modeSummary: String? {
        guard let currentMode else { return nil }
        if currentMode.isTransfer, let status = TVTransferClient.shared.statusSummary {
            return currentMode.title + " · " + status
        }
        return currentMode.title
    }
    
    /// Realm file of whichever mode currently occupies `Runtime`.
    var realmFileURL: URL {
        URL(fileURLWithPath: Self.runtimeLibraryPath).appendingPathComponent("Realm/default.realm")
    }
    
    private init() {}
    
    // MARK: Launch
    
    /// Call first in `didFinishLaunching`, before anything touches `R.Path`.
    func prepareForLaunch() {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(atPath: Self.sharedCachePath, withIntermediateDirectories: true)
        try? fileManager.createDirectory(atPath: Self.modesRootPath, withIntermediateDirectories: true)
        // Before any Realm opens. An iCloud library already sitting at Runtime is renamed in place.
        migrateLegacyICloudModeIfNeeded()
        // A purge removes Runtime. Recreate it as the idle folder; an existing Runtime is the last mode.
        if !fileManager.fileExists(atPath: Self.runtimeRootPath) {
            try? attachRuntime(folder: Self.idleFolderName)
        }
        Delta.libraryPathOverride = Self.sharedRootPath
        LibretroCore.setTVDocumentDir(Self.runtimeDocumentPath, libraryDir: Self.sharedRootPath)
    }
    
    // MARK: Activation
    
    /// Point the runtime root at `mode`. Callers stop sync and tear down UI first.
    @discardableResult
    func activate(_ mode: TVStorageMode) throws -> Activation {
        let folder = mode.folderName
        var initialized = Set(UserDefaults.standard.stringArray(forKey: DefaultKey.initializedModes) ?? [])
        let wasPurged = initialized.contains(folder)
            && !FileManager.default.fileExists(atPath: directory(for: folder).appendingPathComponent(Self.sentinelName))
        
        try attachRuntime(folder: folder)
        let sentinelURL = URL(fileURLWithPath: Self.runtimeRootPath).appendingPathComponent(Self.sentinelName)
        if !FileManager.default.fileExists(atPath: sentinelURL.path) {
            FileManager.default.createFile(atPath: sentinelURL.path, contents: Data())
        }
        initialized.insert(folder)
        UserDefaults.standard.set(Array(initialized), forKey: DefaultKey.initializedModes)
        UserDefaults.standard.set(mode.storageValue, forKey: DefaultKey.lastMode)
        
        let creamAssetURL = URL(fileURLWithPath: Self.runtimeLibraryPath).appendingPathComponent("CreamAsset")
        CreamAsset.customRootURL = creamAssetURL
        currentMode = mode
        generation += 1
        Log.info("TVStorage activated \(folder) purged:\(wasPurged)")
        return Activation(realmURL: realmFileURL, creamAssetURL: creamAssetURL, wasPurged: wasPurged)
    }
    
    /// Drop the active mode before the user picks another one. Runtime becomes the idle folder again.
    func deactivate() {
        stopTrackingLocalRecovery()
        try? attachRuntime(folder: Self.idleFolderName)
        currentMode = nil
        CreamAsset.customRootURL = nil
        generation += 1
    }
    
    /// Delete a transfer mode cache, e.g. after the host revokes pairing.
    func removeModeData(_ mode: TVStorageMode) {
        guard mode != currentMode else { return }
        let folder = mode.folderName
        try? FileManager.default.removeItem(atPath: Self.modesRootPath.appendingPathComponent(folder))
        var initialized = Set(UserDefaults.standard.stringArray(forKey: DefaultKey.initializedModes) ?? [])
        initialized.remove(folder)
        UserDefaults.standard.set(Array(initialized), forKey: DefaultKey.initializedModes)
    }
    
    /// Folder name whose bytes currently sit at `Runtime`.
    private var runtimeFolder: String {
        get { UserDefaults.standard.string(forKey: DefaultKey.runtimeFolder) ?? Self.idleFolderName }
        set { UserDefaults.standard.set(newValue, forKey: DefaultKey.runtimeFolder) }
    }
    
    /// `Runtime` when that folder is the active one, otherwise `Modes/<folder>`.
    private func directory(for folder: String) -> String {
        if runtimeFolder == folder, FileManager.default.fileExists(atPath: Self.runtimeRootPath) {
            return Self.runtimeRootPath
        }
        return Self.modesRootPath.appendingPathComponent(folder)
    }
    
    private func createContents(at root: String) {
        for sub in ["Documents", "Library/Realm", "Library/CreamAsset"] {
            try? FileManager.default.createDirectory(atPath: root.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
    }
    
    /// Make `Runtime` the real directory for `folder`. The previous occupant is moved back under `Modes`.
    private func attachRuntime(folder: String) throws {
        let fileManager = FileManager.default
        let runtime = Self.runtimeRootPath
        if let _ = try? fileManager.destinationOfSymbolicLink(atPath: runtime) {
            try fileManager.removeItem(atPath: runtime)
        }
        if runtimeFolder == folder, fileManager.fileExists(atPath: runtime) {
            createContents(at: runtime)
            return
        }
        // The open Realm is keyed by this path. Close it before the rename or it keeps the old file.
        Database.prepareForStorageSwap()
        if fileManager.fileExists(atPath: runtime) {
            let parked = Self.modesRootPath.appendingPathComponent(runtimeFolder)
            if fileManager.fileExists(atPath: parked) {
                try fileManager.removeItem(atPath: parked)
            }
            try fileManager.moveItem(atPath: runtime, toPath: parked)
        }
        let source = Self.modesRootPath.appendingPathComponent(folder)
        if !fileManager.fileExists(atPath: source) {
            createContents(at: source)
        }
        do {
            try fileManager.moveItem(atPath: source, toPath: runtime)
        } catch {
            let parked = Self.modesRootPath.appendingPathComponent(runtimeFolder)
            if !fileManager.fileExists(atPath: runtime), fileManager.fileExists(atPath: parked) {
                try? fileManager.moveItem(atPath: parked, toPath: runtime)
            }
            throw error
        }
        runtimeFolder = folder
    }
    
    // MARK: Legacy iCloud mode
    
    /// One shot: the old iCloud mode becomes Local. The library that was not last used is renamed under Modes and kept.
    private func migrateLegacyICloudModeIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: DefaultKey.mergedICloudMode) else { return }
        
        let fileManager = FileManager.default
        let runtimeExists = fileManager.fileExists(atPath: Self.runtimeRootPath)
        let icloudAtRuntime = runtimeExists && runtimeFolder == Self.legacyICloudFolder
        let localAtRuntime = runtimeExists && runtimeFolder == TVStorageMode.local.folderName
        let icloudPath = icloudAtRuntime
            ? Self.runtimeRootPath
            : Self.modesRootPath.appendingPathComponent(Self.legacyICloudFolder)
        let localPath = localAtRuntime
            ? Self.runtimeRootPath
            : Self.modesRootPath.appendingPathComponent(TVStorageMode.local.folderName)
        let icloudHasContent = hasLibraryContent(at: icloudPath)
        let localHasContent = hasLibraryContent(at: localPath)
        let lastValue = defaults.string(forKey: DefaultKey.lastMode)
        let lastWasICloud = lastValue == "icloud"
        // Promote when the iCloud library is the only one, or the one the user last opened.
        // A purged iCloud library (no bytes left) still turns sync on if Local is empty, so CloudKit can refill it.
        let shouldPromoteICloud = icloudHasContent && (!localHasContent || lastWasICloud)
        let purgedICloudOnly = lastWasICloud && !icloudHasContent && !localHasContent
        
        do {
            if shouldPromoteICloud && localHasContent {
                try promoteICloudReplacingLocal(icloudAtRuntime: icloudAtRuntime,
                                                 localAtRuntime: localAtRuntime,
                                                 localPath: localPath)
            } else if shouldPromoteICloud {
                try promoteICloud(icloudAtRuntime: icloudAtRuntime,
                                  localAtRuntime: localAtRuntime,
                                  localPath: localPath)
            } else if icloudHasContent {
                try retireICloud(icloudAtRuntime: icloudAtRuntime, icloudPath: icloudPath, localPath: localPath)
            } else {
                try discardEmptyICloud(icloudAtRuntime: icloudAtRuntime,
                                        icloudPath: icloudPath,
                                        localHasContent: localHasContent)
            }
        } catch {
            // Leave the flag unset so the next launch can retry. Moves above are into new folders, so a retry still finds the bytes.
            Log.error("TVStorage iCloud mode migration failed: \(error)")
            return
        }
        defaults.set(true, forKey: DefaultKey.mergedICloudMode)
        
        if shouldPromoteICloud || purgedICloudOnly {
            defaults.set(true, forKey: Self.iCloudSyncEnableKey)
        }
        if lastWasICloud {
            defaults.set(TVStorageMode.local.storageValue, forKey: DefaultKey.lastMode)
        }
        var initialized = Set(defaults.stringArray(forKey: DefaultKey.initializedModes) ?? [])
        initialized.remove(Self.legacyICloudFolder)
        if shouldPromoteICloud || lastWasICloud {
            initialized.insert(TVStorageMode.local.folderName)
        }
        defaults.set(Array(initialized), forKey: DefaultKey.initializedModes)
        Log.info("TVStorage merged iCloud mode promote:\(shouldPromoteICloud) purged:\(purgedICloudOnly) sync:\(shouldPromoteICloud || purgedICloudOnly)")
    }
    
    /// Realm file or any regular file under Documents. Empty folders and the sentinel do not count.
    private func hasLibraryContent(at root: String) -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root) else { return false }
        let realmPath = root.appendingPathComponent("Library/Realm/default.realm")
        if fileManager.fileExists(atPath: realmPath) { return true }
        let documents = URL(fileURLWithPath: root.appendingPathComponent("Documents"))
        guard let enumerator = fileManager.enumerator(at: documents,
                                                      includingPropertiesForKeys: [.isRegularFileKey],
                                                      options: [.skipsHiddenFiles]) else { return false }
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                return true
            }
        }
        return false
    }
    
    /// iCloud is the only library. Leave its bytes in place when they already occupy Runtime.
    private func promoteICloud(icloudAtRuntime: Bool, localAtRuntime: Bool, localPath: String) throws {
        if icloudAtRuntime {
            if localPath != Self.runtimeRootPath {
                try removeDirectoryIfPresent(localPath)
            }
            runtimeFolder = TVStorageMode.local.folderName
            return
        }
        let icloudPath = Self.modesRootPath.appendingPathComponent(Self.legacyICloudFolder)
        if localAtRuntime {
            try removeDirectoryIfPresent(Self.runtimeRootPath)
            try moveReplacing(from: icloudPath, to: Self.runtimeRootPath)
            runtimeFolder = TVStorageMode.local.folderName
            return
        }
        try removeDirectoryIfPresent(localPath)
        try moveReplacing(from: icloudPath, to: Self.modesRootPath.appendingPathComponent(TVStorageMode.local.folderName))
    }
    
    /// Both libraries have data and the user last used iCloud. Archive Local, then adopt the iCloud bytes.
    private func promoteICloudReplacingLocal(icloudAtRuntime: Bool, localAtRuntime: Bool, localPath: String) throws {
        if icloudAtRuntime {
            try moveReplacing(from: localPath, to: uniqueModesPath(baseName: "Local-archived"))
            runtimeFolder = TVStorageMode.local.folderName
            return
        }
        let icloudPath = Self.modesRootPath.appendingPathComponent(Self.legacyICloudFolder)
        if localAtRuntime {
            try moveReplacing(from: Self.runtimeRootPath, to: uniqueModesPath(baseName: "Local-archived"))
            try moveReplacing(from: icloudPath, to: Self.runtimeRootPath)
            runtimeFolder = TVStorageMode.local.folderName
            return
        }
        try moveReplacing(from: localPath, to: uniqueModesPath(baseName: "Local-archived"))
        try moveReplacing(from: icloudPath, to: Self.modesRootPath.appendingPathComponent(TVStorageMode.local.folderName))
    }
    
    /// Both libraries have data and the user last used Local or Transfer. Keep Local; park the iCloud bytes.
    private func retireICloud(icloudAtRuntime: Bool, icloudPath: String, localPath: String) throws {
        let archived = uniqueModesPath(baseName: "iCloud-retired")
        if icloudAtRuntime {
            // Runtime is the only name the next launch looks up. If adopting Local fails,
            // put the iCloud bytes back there instead of leaving them in the archive.
            try moveReplacing(from: Self.runtimeRootPath, to: archived)
            do {
                try moveReplacing(from: localPath, to: Self.runtimeRootPath)
            } catch {
                if !FileManager.default.fileExists(atPath: Self.runtimeRootPath),
                   FileManager.default.fileExists(atPath: archived) {
                    try? FileManager.default.moveItem(atPath: archived, toPath: Self.runtimeRootPath)
                }
                throw error
            }
            runtimeFolder = TVStorageMode.local.folderName
            return
        }
        try moveReplacing(from: icloudPath, to: archived)
    }
    
    /// Drop an empty iCloud shell. An empty Runtime that was the iCloud mode becomes Local without a rename of bytes.
    private func discardEmptyICloud(icloudAtRuntime: Bool, icloudPath: String, localHasContent: Bool) throws {
        if icloudAtRuntime {
            if localHasContent {
                // Local's bytes live under Modes. Removing the empty Runtime lets launch attach Idle.
                try removeDirectoryIfPresent(Self.runtimeRootPath)
            } else {
                runtimeFolder = TVStorageMode.local.folderName
            }
            return
        }
        try removeDirectoryIfPresent(icloudPath)
    }
    
    /// `baseName`, or `baseName-<timestamp>` when that folder is already there. Never overwrites an archive.
    private func uniqueModesPath(baseName: String) -> String {
        let fileManager = FileManager.default
        let plain = Self.modesRootPath.appendingPathComponent(baseName)
        if !fileManager.fileExists(atPath: plain) { return plain }
        let stamped = Self.modesRootPath.appendingPathComponent(baseName + "-" + String(Int(Date().timeIntervalSince1970)))
        if !fileManager.fileExists(atPath: stamped) { return stamped }
        return Self.modesRootPath.appendingPathComponent(baseName + "-" + UUID().uuidString)
    }
    
    private func moveReplacing(from source: String, to destination: String) throws {
        if FileManager.default.fileExists(atPath: destination) {
            throw CocoaError(.fileWriteFileExists)
        }
        try FileManager.default.moveItem(atPath: source, toPath: destination)
    }
    
    private func removeDirectoryIfPresent(_ path: String) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else { return }
        try fileManager.removeItem(atPath: path)
    }
}

// MARK: - Local mode recovery index

extension TVStorage {
    /// Enough to re-fetch a local-mode game from its import source after the system purges Caches.
    struct RecoveryEntry: Codable, Equatable {
        let gameId: String
        let name: String
        let gameType: String
        let fileName: String
        /// `ImportService.id` the file came from; nil for Wi-Fi uploads.
        let serviceId: Int?
        /// Path of the file inside that service.
        let sourcePath: String?
        var folder: FolderROMImporter.Component?
    }
    
    var recoveryEntries: [RecoveryEntry] {
        guard let data = UserDefaults.standard.data(forKey: DefaultKey.recoveryIndex),
              let entries = try? JSONDecoder().decode([RecoveryEntry].self, from: data) else { return [] }
        return entries
    }
    
    /// Each component keeps its own network source. Vita DLCs share a title ID, but not a content ID.
    func recordFolder(game: Game, origin: FolderROMImporter.Origin?, component: FolderROMImporter.Component) {
        guard currentMode == .local else { return }
        var entries = recoveryEntries.filter { entry in
            guard entry.gameId == game.id else { return true }
            guard let old = entry.folder else { return component.role != .base }
            return old.role != component.role || (old.role == .dlc && old.contentID != component.contentID)
        }
        entries.append(RecoveryEntry(gameId: game.id, name: game.name, gameType: game.gameType.localizedShortName,
                                     fileName: game.fileName, serviceId: origin?.service, sourcePath: origin?.path,
                                     folder: component))
        saveRecovery(entries)
    }

    func removeFolder(gameID: String, role: FolderROM.Role) {
        guard currentMode == .local else { return }
        saveRecovery(recoveryEntries.filter { $0.gameId != gameID || $0.folder?.role != role })
    }
    
    func recordRecovery(_ entry: RecoveryEntry) {
        guard currentMode == .local else { return }
        var entries = recoveryEntries.filter { $0.gameId != entry.gameId }
        entries.append(entry)
        saveRecovery(entries)
    }
    
    func removeRecovery(gameIds: [String]) {
        guard currentMode == .local, !gameIds.isEmpty else { return }
        saveRecovery(recoveryEntries.filter { !gameIds.contains($0.gameId) })
    }
    
    private func saveRecovery(_ entries: [RecoveryEntry]) {
        // UserDefaults on tvOS is capped, so keep the index compact.
        guard let data = try? JSONEncoder().encode(entries), data.count < 400 * 1024 else {
            Log.error("TVStorage recovery index too large; not saved")
            return
        }
        UserDefaults.standard.set(data, forKey: DefaultKey.recoveryIndex)
        saveFolderServices(entries)
    }
    
    /// Sources of files being downloaded, keyed by downloaded file name until the import creates the game.
    private static var pendingImportSources: [String: (serviceId: Int, sourcePath: String)] = [:]
    
    /// SMB downloads are relative to a share; both are packed into one source path.
    static func smbSourcePath(share: String, path: String) -> String {
        share + "/" + path
    }
    
    static func splitSMBSourcePath(_ sourcePath: String) -> (share: String, path: String)? {
        guard let index = sourcePath.firstIndex(of: "/") else { return nil }
        return (String(sourcePath[..<index]), String(sourcePath[sourcePath.index(after: index)...]))
    }
    
    /// Called on the main thread when a browser download starts.
    func noteImportSource(fileName: String, serviceId: Int, sourcePath: String) {
        guard currentMode == .local else { return }
        Self.pendingImportSources[fileName] = (serviceId, sourcePath)
    }
    
    /// Called by the importer (any thread) after a game was created from `sourceFileName`.
    func recordImportedGame(id: String, name: String, gameType: String, fileName: String, sourceFileName: String) {
        DispatchQueue.main.async {
            let source = Self.pendingImportSources.removeValue(forKey: sourceFileName)
            // A recovery re-import has no pending source; keep the one already on record.
            let existing = self.recoveryEntries.first { $0.gameId == id }
            self.recordRecovery(RecoveryEntry(gameId: id,
                                              name: name,
                                              gameType: gameType,
                                              fileName: fileName,
                                              serviceId: source?.serviceId ?? existing?.serviceId,
                                              sourcePath: source?.sourcePath ?? existing?.sourcePath))
        }
    }
}

/// Local mode: fetch purged ROMs again from the import services they came from.
enum TVLocalRecovery {
    /// Providers are kept alive until their downloads finish.
    private static var activeProviders: [AnyObject] = []
    
    static func start() {
        let realm = Database.realm
        let missing = TVStorage.shared.recoveryEntries.filter { entry in
            guard let game = realm.object(ofType: Game.self, forPrimaryKey: entry.gameId), !game.isInvalidated else { return true }
            return !game.isDeleted && !game.isRomExtsts
        }
        guard !missing.isEmpty else {
            UIView.makeToast(message: R.string.localizable.tvRecoverNothing())
            return
        }
        let folders = missing.filter { $0.folder != nil }
        if !folders.isEmpty { recoverFolders(folders) }
        let groups = Dictionary(grouping: missing.filter { $0.folder == nil }) { $0.serviceId ?? -1 }
        var unavailable: [String] = []
        for (serviceId, entries) in groups {
            guard let service = realm.object(ofType: ImportService.self, forPrimaryKey: serviceId), !service.isDeleted else {
                unavailable.append(contentsOf: entries.map(\.name))
                continue
            }
            switch service.type {
            case .samba:
                recoverSMB(service: service, entries: entries)
            case .webdav:
                let provider = WebDavServiceProvider(service: service)
                download(entries: entries) { provider.downloadableRequest(of: $0) }
            case .romm:
                let provider = RommServiceProvider(service: service)
                download(entries: entries) { provider.downloadableRequest(of: $0) }
            default:
                unavailable.append(contentsOf: entries.map(\.name))
            }
        }
        if groups.isEmpty { return }
        if unavailable.isEmpty {
            UIView.makeToast(message: R.string.localizable.tvRecoverStarted(missing.count))
        } else {
            UIView.makeAlert(title: R.string.localizable.tvRecoverPartialTitle(),
                             detail: R.string.localizable.tvRecoverPartialDetail(unavailable.joined(separator: "\n")),
                             cancelTitle: R.string.localizable.confirmTitle())
        }
    }
    
    /// Called only after local validation and any available iCloud repair have failed.
    static func offerRepair(_ game: Game) -> Bool {
        guard TVStorage.shared.currentMode == .local, !game.isDeleted else { return false }
        let entries = TVStorage.shared.recoveryEntries.filter { $0.gameId == game.id && $0.folder != nil }
        guard !entries.isEmpty else { return false }
        if entries.contains(where: { $0.serviceId != nil }) {
            UIView.makeAlert(title: R.string.localizable.tvCachePurgedTitle(),
                             detail: R.string.localizable.tvCachePurgedLocalDetail(),
                             cancelTitle: R.string.localizable.cancelTitle(),
                             confirmTitle: R.string.localizable.tvRecoverFromSource(),
                             confirmAction: { recoverFolders(entries) })
        } else {
            UIView.makeAlert(title: R.string.localizable.tvCachePurgedTitle(),
                             detail: R.string.localizable.tvFolderReupload(),
                             cancelTitle: R.string.localizable.confirmTitle())
        }
        return true
    }

    /// Collect all sources before installing. A base and its updates can live on different servers.
    private static func recoverFolders(_ entries: [TVStorage.RecoveryEntry]) {
        let generation = TVStorage.shared.generation
        Task { @MainActor in
            UIView.makeLoading()
            var batches = [TVFolderDownload]()
            var failures = Set<String>()
            var origins = [String: FolderROMImporter.Origin]()
            for entry in entries {
                guard generation == TVStorage.shared.generation else { break }
                guard let id = entry.serviceId, let path = entry.sourcePath,
                      let service = Database.realm.object(ofType: ImportService.self, forPrimaryKey: id),
                      !service.isDeleted else {
                    failures.insert(entry.name)
                    continue
                }
                do {
                    let provider: CloudServiceProvider
                    let root: CloudItem
                    switch service.type {
                    case .samba:
                        guard let source = TVStorage.splitSMBSourcePath(path) else { throw FolderROM.Failure.invalid }
                        let smb = SMBServiceProvider(service: service)
                        provider = smb
                        root = try await smb.recoveryFolder(share: source.share, path: source.path,
                                                            user: service.user, password: service.password)
                    case .webdav:
                        provider = WebDavServiceProvider(service: service)
                        root = CloudItem(id: path, name: path.lastPathComponent, path: path, isDirectory: true)
                    default:
                        throw FolderROM.Failure.invalid
                    }
                    let batch = try await TVFolderDownload.fetch([root], from: provider, recovery: entry)
                    batches.append(batch)
                    origins.merge(batch.origins) { _, new in new }
                } catch {
                    failures.insert(entry.name)
                }
            }
            UIView.hideLoading()
            let downloads = batches
            let urls = downloads.flatMap(\.urls)
            guard generation == TVStorage.shared.generation else {
                downloads.forEach { $0.discard() }
                return
            }
            if !urls.isEmpty {
                FolderROMImporter.start(urls, scene: nil, origins: origins) {
                    downloads.forEach { $0.discard() }
                }
            }
            if !failures.isEmpty {
                UIView.makeAlert(title: R.string.localizable.tvRecoverPartialTitle(),
                                 detail: R.string.localizable.tvRecoverPartialDetail(failures.sorted().joined(separator: "\n")),
                                 cancelTitle: R.string.localizable.confirmTitle())
            }
        }
    }

    private static func recoverSMB(service: ImportService, entries: [TVStorage.RecoveryEntry]) {
        let byShare = Dictionary(grouping: entries.compactMap { entry -> (share: String, path: String)? in
            entry.sourcePath.flatMap(TVStorage.splitSMBSourcePath)
        }) { $0.share }
        for (share, items) in byShare {
            let provider = SMBServiceProvider(service: service)
            activeProviders.append(provider)
            provider.recover(share: share, paths: items.map(\.path)) { urls, failures in
                activeProviders.removeAll { $0 === provider }
                var errors = [ImportError]()
                if !failures.isEmpty {
                    errors.append(ImportError.downloadError(filenames: failures.joined(separator: "\n")))
                }
                FilesImporter.importFiles(urls: urls, preErrors: errors, in: nil)
            }
        }
    }
    
    private static func download(entries: [TVStorage.RecoveryEntry], request: (CloudItem) -> URLRequest?) {
        var urls: [URL] = []
        var names: [String] = []
        var headers: [String: String]?
        for entry in entries {
            guard let path = entry.sourcePath else { continue }
            let name = path.lastPathComponent
            guard let urlRequest = request(CloudItem(id: path, name: name, path: path, isDirectory: false)),
                  let url = urlRequest.url else { continue }
            urls.append(url)
            names.append(name)
            headers = urlRequest.allHTTPHeaderFields
        }
        guard !urls.isEmpty else { return }
        DownloadManager.shared.downloads(urls: urls, fileNames: names, headers: headers)
    }
}

// MARK: - Local recovery tracking

extension TVStorage {
    private static var gamesToken: NotificationToken?
    private static var servicesToken: NotificationToken?

    // Realm lives in Caches too. Only retain the connections required for a folder restore,
    // in the device keychain, never in the recovery index or an iCloud-synced preference.
    private struct Connection: Codable {
        let id: Int
        let type: Int
        let scheme: String?
        let host: String
        let port: Int?
        let path: String?
        let user: String?
        let password: String?
    }
    private static let keychain = Keychain(service: R.Config.AppIdentifier + ".tv.folder-recovery")
        .accessibility(.afterFirstUnlockThisDeviceOnly)

    private func saveFolderServices(_ entries: [RecoveryEntry]) {
        let ids = Set(entries.compactMap { $0.folder == nil ? nil : $0.serviceId })
        let services = Database.realm.objects(ImportService.self).compactMap { service -> Connection? in
            guard ids.contains(service.id), !service.isDeleted, let host = service.host,
                  service.type == .samba || service.type == .webdav else { return nil }
            return Connection(id: service.id, type: service.type.rawValue, scheme: service.scheme, host: host,
                              port: service.port, path: service.path, user: service.user, password: service.password)
        }
        do {
            if services.isEmpty { try Self.keychain.remove("services") }
            else { try Self.keychain.set(JSONEncoder().encode(Array(services)), key: "services") }
        } catch {
            Log.error("Failed to save local folder recovery services")
        }
    }

    func restoreFolderServices() {
        let ids = Set(recoveryEntries.compactMap { $0.folder == nil ? nil : $0.serviceId })
        guard !ids.isEmpty, let data = try? Self.keychain.getData("services"),
              let connections = try? JSONDecoder().decode([Connection].self, from: data) else { return }
        let realm = Database.realm
        do {
            try realm.write {
                for item in connections where ids.contains(item.id) {
                    guard let type = ImportServiceType(rawValue: item.type), type == .samba || type == .webdav,
                          realm.object(ofType: ImportService.self, forPrimaryKey: item.id) == nil else { continue }
                    let service = ImportService.genLanService(type: type, host: item.host, user: item.user, password: item.password)
                    service.id = item.id
                    service.scheme = item.scheme
                    service.port = item.port
                    service.path = item.path
                    realm.add(service)
                }
            }
        } catch {
            Log.error("Failed to restore local folder recovery services")
        }
    }
    
    /// Local mode: drop recovery entries for games the user deleted, so a later recovery does not bring them back.
    func startTrackingLocalRecovery() {
        stopTrackingLocalRecovery()
        guard currentMode == .local else { return }
        var previous = [String]()
        Self.gamesToken = Database.realm.objects(Game.self).where { !$0.isDeleted }.observe { [weak self] change in
            switch change {
            case .initial(let games):
                previous = games.map(\.id)
            case .update(let games, let deletions, _, _):
                guard !deletions.isEmpty else { previous = games.map(\.id); return }
                let removed = deletions.compactMap { previous.indices.contains($0) ? previous[$0] : nil }
                previous = games.map(\.id)
                self?.removeRecovery(gameIds: removed.filter { !previous.contains($0) })
            case .error: break
            }
        }
        Self.servicesToken = Database.realm.objects(ImportService.self).observe { [weak self] change in
            guard let self, case .update = change else { return }
            saveFolderServices(recoveryEntries)
        }
    }

    func stopTrackingLocalRecovery() {
        Self.gamesToken?.invalidate()
        Self.gamesToken = nil
        Self.servicesToken?.invalidate()
        Self.servicesToken = nil
    }
}
