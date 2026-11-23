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
enum TVStorageMode: Equatable {
    /// Data imported on this Apple TV only.
    case local
    /// The member's iCloud library, synced with the same stack as iOS.
    case iCloud
    /// Borrowed from an iPhone / iPad host; the host owns the data.
    case transfer(hostId: String)
    
    /// Folder name under `Caches/Modes`.
    var folderName: String {
        switch self {
        case .local: return "Local"
        case .iCloud: return "iCloud"
        case .transfer(let hostId):
            let safeId = hostId.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
            return "Transfer-" + String(String.UnicodeScalarView(safeId))
        }
    }
    
    /// Value persisted in UserDefaults.
    var storageValue: String {
        switch self {
        case .local: return "local"
        case .iCloud: return "icloud"
        case .transfer(let hostId): return "transfer:" + hostId
        }
    }
    
    init?(storageValue: String) {
        if storageValue == "local" {
            self = .local
        } else if storageValue == "icloud" {
            self = .iCloud
        } else if storageValue.hasPrefix("transfer:") {
            self = .transfer(hostId: String(storageValue.dropFirst("transfer:".count)))
        } else {
            return nil
        }
    }
    
    var title: String {
        switch self {
        case .local: return R.string.localizable.tvModeLocalTitle()
        case .iCloud: return R.string.localizable.tvModeICloudTitle()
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
    }
    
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
        stopMirroringImportServices()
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
    }
    
    var recoveryEntries: [RecoveryEntry] {
        guard let data = UserDefaults.standard.data(forKey: DefaultKey.recoveryIndex),
              let entries = try? JSONDecoder().decode([RecoveryEntry].self, from: data) else { return [] }
        return entries
    }
    
    /// Recoverable entries, i.e. those that still have a source service.
    var recoverableEntries: [RecoveryEntry] {
        recoveryEntries.filter { $0.serviceId != nil && $0.sourcePath != nil }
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
        let missing = TVStorage.shared.recoverableEntries.filter { entry in
            guard let game = realm.object(ofType: Game.self, forPrimaryKey: entry.gameId), !game.isInvalidated else { return true }
            return !FileManager.default.fileExists(atPath: game.romUrl.path)
        }
        guard !missing.isEmpty else {
            UIView.makeToast(message: R.string.localizable.tvRecoverNothing())
            return
        }
        let groups = Dictionary(grouping: missing) { $0.serviceId ?? -1 }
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
        if unavailable.isEmpty {
            UIView.makeToast(message: R.string.localizable.tvRecoverStarted(missing.count))
        } else {
            UIView.makeAlert(title: R.string.localizable.tvRecoverPartialTitle(),
                             detail: R.string.localizable.tvRecoverPartialDetail(unavailable.joined(separator: "\n")),
                             cancelTitle: R.string.localizable.confirmTitle())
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

// MARK: - Import service mirror

extension TVStorage {
    private static let keychain = Keychain(service: R.Config.AppIdentifier + ".tv.import-services")
    private static let importServicesKey = "ImportServices"
    
    private static var importServicesToken: NotificationToken?
    
    /// Local mode: refresh the Keychain mirror whenever a service is added, edited or removed.
    func startMirroringImportServices() {
        stopMirroringImportServices()
        guard currentMode == .local else { return }
        mirrorImportServices()
        Self.importServicesToken = Database.realm.objects(ImportService.self).observe { [weak self] change in
            if case .update = change {
                self?.mirrorImportServices()
            }
        }
        // Games the user deletes must not come back with a later recovery. Only deletions prune, so a
        // recovery that is still re-importing (insertions only) keeps the remaining entries.
        Self.gamesToken = Database.realm.objects(Game.self).observe { [weak self] change in
            guard let self, case .update(let games, let deletions, _, _) = change, !deletions.isEmpty else { return }
            let remaining = Set(games.map(\.id))
            self.removeRecovery(gameIds: self.recoveryEntries.map(\.gameId).filter { !remaining.contains($0) })
        }
    }
    
    private static var gamesToken: NotificationToken?
    
    func stopMirroringImportServices() {
        Self.importServicesToken?.invalidate()
        Self.importServicesToken = nil
        Self.gamesToken?.invalidate()
        Self.gamesToken = nil
    }
    
    /// Keep a Keychain copy of the local-mode import services (with credentials) so a purge does not lose them.
    func mirrorImportServices() {
        guard currentMode == .local else { return }
        let services = Database.realm.objects(ImportService.self).where { !$0.isDeleted }
        let snapshots = services.map { ImportServiceSnapshot(service: $0) }
        if let data = try? JSONEncoder().encode(Array(snapshots)) {
            try? Self.keychain.set(data, key: Self.importServicesKey)
        }
    }
    
    /// Re-create mirrored import services that are missing from the (purged) local Realm.
    func restoreImportServicesIfNeeded() {
        guard currentMode == .local,
              let data = try? Self.keychain.getData(Self.importServicesKey),
              let snapshots = try? JSONDecoder().decode([ImportServiceSnapshot].self, from: data) else { return }
        let realm = Database.realm
        let missing = snapshots.filter { realm.object(ofType: ImportService.self, forPrimaryKey: $0.id) == nil }
        guard !missing.isEmpty else { return }
        try? realm.write {
            for snapshot in missing {
                realm.add(snapshot.makeService())
            }
        }
    }
}

/// Codable copy of an `ImportService`, used only for the Keychain mirror.
private struct ImportServiceSnapshot: Codable {
    let id: Int
    let type: Int
    let extras: String?
    let detail: String?
    let token: String?
    let refreshToken: String?
    let scheme: String?
    let host: String?
    let port: Int?
    let path: String?
    let user: String?
    let password: String?
    
    init(service: ImportService) {
        id = service.id
        type = service.type.rawValue
        extras = service.extras
        detail = service.detail
        token = service.token
        refreshToken = service.refreshToken
        scheme = service.scheme
        host = service.host
        port = service.port
        path = service.path
        user = service.user
        password = service.password
    }
    
    func makeService() -> ImportService {
        let service = ImportService()
        service.id = id
        service.type = ImportServiceType(rawValue: type) ?? .samba
        service.extras = extras
        service.detail = detail
        service.token = token
        service.refreshToken = refreshToken
        service.scheme = scheme
        service.host = host
        service.port = port
        service.path = path
        service.user = user
        service.password = password
        return service
    }
}
