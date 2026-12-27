//
//  FilesSyncPolicy.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/9/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import CoreFoundation
import RealmSwift

struct FilesSyncROMExclusion {
    var files: Set<String> = []
    var prefixes: Set<String> = []
    /// Every game's ROM paths, regardless of their sync flag. Lets ROM-only transfer
    /// limits apply without touching saves, skins and other small data.
    var romFiles: Set<String> = []
    var romPrefixes: Set<String> = []
    var folderSizes: [String: Int64] = [:]
    var activeFolderParts: Set<String> = []
    var vitaSizes = [String: Int64]()
    var vitaEnabled = Set<String>()
    var vitaHashes = [String: String]()
    var indexedRoots = Set<String>()

    mutating func include(_ title: PSVTitle, enabled: Bool) {
        let size = title.hash == nil ? title.legacySize() : title.size
        for root in title.roots {
            if enabled {
                vitaSizes[root] = vitaEnabled.contains(root) ? min(vitaSizes[root] ?? size, size) : size
                vitaEnabled.insert(root)
            } else if vitaSizes[root] == nil {
                vitaSizes[root] = size
            }
        }
        if let hash = title.hash {
            vitaHashes[title.manifest] = hash
            indexedRoots.formUnion(title.roots)
            if let files = try? title.inventory() {
                for file in files where enabled || vitaHashes[file.path] == nil {
                    vitaHashes[file.path] = file.sha256
                }
            }
        }
    }

    func transferSize(_ path: String, fallback: Int64) -> Int64 {
        if let root = PSVTitle.root(of: path) { return vitaSizes[root] ?? Int64.max }
        guard let root = FolderROM.rootPath(containing: path) else { return fallback }
        return folderSizes[root] ?? Int64.max
    }
    
    /// ROM sync is off for this path, so uploads and downloads are skipped.
    func contains(_ relativePath: String) -> Bool {
        if let root = PSVTitle.root(of: relativePath) {
            return !vitaEnabled.contains(root) || (indexedRoots.contains(root) && vitaHashes[relativePath] == nil)
        }
        // The file inventory and game metadata arrive independently. Orphans must not be restored.
        if let root = FolderROM.rootPath(containing: relativePath), folderSizes[root] == nil { return true }
        return Self.matches(relativePath, files: files, prefixes: prefixes)
    }
    
    /// The path belongs to a game's ROM payload rather than to small app data.
    func isROM(_ relativePath: String) -> Bool {
        if PSVTitle.root(of: relativePath) != nil { return true }
        if FilesSyncPolicy.isROMContentTree(relativePath: relativePath) { return true }
        return Self.matches(relativePath, files: romFiles, prefixes: romPrefixes)
    }
    
    /// The path is a ROM of a game that is still in the library (not deleted).
    func belongsToLiveGame(_ relativePath: String) -> Bool {
        if let root = PSVTitle.root(of: relativePath) { return vitaSizes[root] != nil }
        if let root = FolderROM.rootPath(containing: relativePath) {
            // A TV cache eviction keeps the game and role. Removing an add-on drops only that role.
            let role = relativePath.dropFirst(root.count + 1).prefix { $0 != "/" }
            return activeFolderParts.contains(root + "/" + String(role))
        }
        return Self.matches(relativePath, files: romFiles, prefixes: romPrefixes)
    }

    private static func matches(_ relativePath: String, files: Set<String>, prefixes: Set<String>) -> Bool {
        if files.contains(relativePath) { return true }
        for prefix in prefixes {
            if relativePath == prefix || relativePath.hasPrefix(prefix + "/") {
                return true
            }
        }
        return false
    }
}

/// ROM-only transfer limits, snapshotted so the engine avoids per-path Realm reads.
struct FilesSyncROMTransferLimits {
    var wifiOnly: Bool = false
    var sizeLimit: Int64 = 0
    
    /// ROM exceeds the configured ceiling, so it must not reach iCloud.
    func exceedsSize(_ bytes: Int64) -> Bool {
        sizeLimit > 0 && bytes > sizeLimit
    }
}

enum FilesSyncPolicy {
    /// How an exclusion rule matches a Documents-relative path.
    private enum ExclusionRule {
        /// The path itself.
        case exact(String)
        /// The path or anything below it.
        case prefix(String)
        /// The last path component ends with this.
        case suffix(String)
    }
    
    /// Files that must never reach the cloud. Add an entry here to exclude a file or folder.
    private static let exclusionRules: [ExclusionRule] = [
        // Sync bookkeeping and stray Realm asset folders.
        .prefix(".manic-sync"),
        .prefix("cream_assets"),
        .prefix("IceCream"),
        .prefix("IceCreamAssets"),
        .prefix("cream"),
        // Web view and runtime scratch.
        .prefix("wpkdata"),
        .prefix("3DS/states"),
        // Copied from the app bundle on every update; each device restores its own copy.
        .exact("3DS/sysdata/seeddb.bin"),
        .exact("3DS/sysdata/shared_font.bin"),
        .exact("3DS/sysdata/shared_font_tw.bin"),
        .exact("3DS/sysdata/shared_font_kr.bin"),
        .exact("PPSSPP/PSP/NAND/flash0/font/jpn0.pgf"),
        // Shipped with the EKA2L1 core.
        .prefix("EKA2L1/compat"),
        .prefix("EKA2L1/patch"),
        // MeloCafe restores these copies from BIOS imports and the app bundle.
        .exact("MeloCafe/keys.txt"),
        .exact("MeloCafe/otp.bin"),
        .exact("MeloCafe/seeprom.bin"),
        .prefix("MeloCafe/graphicPacks/ManicEMU"),
        // GPU caches and logs are device specific and rebuilt on demand.
        .prefix("MeloCafe/shaderCache"),
        .prefix("MeloCafe/dump"),
        .exact("MeloCafe/title_list_cache.xml"),
        .exact("MeloCafe/title_list_cache.xml__tmp"),
        .exact("MeloCafe/log.txt"),
        .prefix("Vita3K/cache"),
        .prefix("Vita3K/shaderlog"),
        .prefix("Vita3K/texturelog"),
        .prefix("Vita3K/logs"),
        .exact("Vita3K/vita3k.log"),
        .prefix("SYSTEM/CACHE"),
        .prefix("PPSSPP/PSP/SYSTEM/CACHE"),
        .prefix("dolphin-emu/User/Cache"),
        .prefix("dolphin-emu/User/ShaderCache"),
        .prefix("dolphin-emu/User/Logs"),
        .suffix(".vkshadercache"),
        .suffix(".vkch")
    ]
    
    /// Longest path a cloud record may carry; anything longer is treated as corrupt.
    private static let maxCloudPathLength = 1024
    
    static func documentsRelativePath(from url: URL) -> String? {
        documentsRelativePath(from: url.path)
    }
    
    /// Roots that belong to the tvOS runtime layout, not to the iOS Documents tree.
    private static let misrootedPrefixes = ["Runtime", "Caches", "Modes", "Library", "Shared"]
    
    static func documentsRelativePath(from path: String) -> String? {
        let standardized = (path as NSString).standardizingPath
        let document = (R.Path.Document as NSString).standardizingPath
        let relative: String
        let prefix = document + "/"
        if standardized == document {
            return nil
        } else if standardized.hasPrefix(prefix) {
            relative = String(standardized.dropFirst(prefix.count))
        } else if let range = standardized.range(of: "/Documents/") {
            // Ubiquity container URLs are not under the local Documents root. The container's
            // Documents folder is still the same relative tree iOS uploads.
            relative = String(standardized[range.upperBound...])
        } else {
            return nil
        }
        guard !relative.isEmpty, !isMisrooted(relative) else {
            if !relative.isEmpty {
                Log.debug("[iCloud Sync] rejected mis-rooted relative path: \(relative)")
            }
            return nil
        }
        return relative
    }
    
    /// A tvOS runtime prefix must not become a cloud path. iOS would never see that tree.
    private static func isMisrooted(_ relative: String) -> Bool {
        for root in misrootedPrefixes {
            if relative == root || relative.hasPrefix(root + "/") {
                return true
            }
        }
        return false
    }
    
    static func localURL(relativePath: String) -> URL {
        URL(fileURLWithPath: R.Path.Document.appendingPathComponent(relativePath))
    }
    
    /// Path inside the legacy iCloud Drive container.
    static func cloudRootPath(relativePath: String) -> String {
        "Documents/\(relativePath)"
    }
    
    static func shouldNeverSync(relativePath: String) -> Bool {
        // Hidden anywhere in the path, not only the last component.
        if relativePath.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            return true
        }
        // Only portable snapshots belong here, even if a working directory is copied into Documents.
        if relativePath.hasPrefix("Pokewalker/") {
            let file = relativePath.dropFirst("Pokewalker/".count)
            return !file.hasSuffix(".plist") || UUID(uuidString: String(file.dropLast(6))) == nil
        }
        let last = (relativePath as NSString).lastPathComponent
        for rule in exclusionRules {
            switch rule {
            case .exact(let path):
                if relativePath == path { return true }
            case .prefix(let prefix):
                if relativePath == prefix || relativePath.hasPrefix(prefix + "/") { return true }
            case .suffix(let suffix):
                if last.hasSuffix(suffix) { return true }
            }
        }
        return false
    }
    
    /// Validates a path that came from a cloud record before it is turned into a local URL.
    /// Rejects anything that could escape Documents or land somewhere we never sync.
    static func isAcceptableCloudPath(_ relativePath: String) -> Bool {
        guard !relativePath.isEmpty,
              relativePath.count <= maxCloudPathLength,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\0"),
              !relativePath.contains("\\") else { return false }
        for component in relativePath.split(separator: "/", omittingEmptySubsequences: false) {
            if component.isEmpty || component == "." || component == ".." { return false }
        }
        if isMisrooted(relativePath) { return false }
        return !shouldNeverSync(relativePath: relativePath)
    }
    
    /// Pokéwalker is managed by the iOS companion.
    static func pullScopeAllows(relativePath: String) -> Bool {
#if os(tvOS)
        if relativePath.hasPrefix("Pokewalker/") { return false }
#endif
        return true
    }
    
    static func isROMContentTree(relativePath: String) -> Bool {
        relativePath == "Datas" || relativePath.hasPrefix("Datas/")
    }
    
    static func isImmutableResource(relativePath: String) -> Bool {
        isROMContentTree(relativePath: relativePath) || relativePath == "BIOS" || relativePath.hasPrefix("BIOS/")
    }
    
    /// Save-only scans skip cartridge ROMs. Installed 3DS title trees stay in the scan
    /// because they also hold save data.
    static func shouldSkipOnSaveScan(relativePath: String) -> Bool {
        isROMContentTree(relativePath: relativePath) || PSVTitle.root(of: relativePath) != nil
    }
    
    static func configurableROMGameTypes() -> [GameType] {
        System.allGameTypes.filter { $0 != .symbian && !$0.externalType }
    }
    
    /// Settings for the calling thread. `Settings.defalut` is confined to the thread that first loaded it.
    private static func threadLocalSettings() -> Settings? {
        Database.realm.object(ofType: Settings.self, forPrimaryKey: Settings.defaultName)
    }
    
    /// Documents file sync is on and the user can use it.
    static var isDriveSyncAvailable: Bool {
#if SIDE_LOAD
        return false
#else
        return Settings.iCloudSyncEnableValue && PurchaseManager.isMember
#endif
    }
    
    static func isPlatformROMSyncEnabled(_ gameType: GameType) -> Bool {
#if SIDE_LOAD
        return false
#else
        if gameType == .unknown || gameType == .notSupport { return false }
        #if os(tvOS)
        // Apple TV only plays `System.tvEnabled`; other platforms' ROMs stay in iCloud.
        if !System.allGameTypes.contains(gameType) { return false }
        #endif
        if gameType == .symbian { return true }
        let key = gameType.localizedShortName
        guard let raw = threadLocalSettings()?.getExtra(key: ExtraKey.iCloudSyncROMPlatforms.rawValue) else {
            return true
        }
        if let dict = raw as? [String: Bool] {
            return dict[key] ?? true
        }
        if let dict = raw as? [String: Any] {
            if let value = dict[key] as? Bool { return value }
            if let number = dict[key] as? NSNumber { return number.boolValue }
        }
        return true
#endif
    }
    
    static func setPlatformROMSyncEnabled(_ gameType: GameType, enabled: Bool) {
#if SIDE_LOAD
        return
#else
        guard let settings = threadLocalSettings() else { return }
        var map: [String: Bool] = [:]
        if let raw = settings.getExtra(key: ExtraKey.iCloudSyncROMPlatforms.rawValue) as? [String: Bool] {
            map = raw
        } else if let raw = settings.getExtra(key: ExtraKey.iCloudSyncROMPlatforms.rawValue) as? [String: Any] {
            for (key, value) in raw {
                if let flag = value as? Bool {
                    map[key] = flag
                } else if let number = value as? NSNumber {
                    map[key] = number.boolValue
                }
            }
        }
        map[gameType.localizedShortName] = enabled
        settings.updateExtra(key: ExtraKey.iCloudSyncROMPlatforms.rawValue, value: map)
#endif
    }
    
    static func shouldSyncROM(_ game: Game) -> Bool {
#if SIDE_LOAD
        return false
#else
        if game.gameType == .unknown || game.gameType == .notSupport { return false }
        #if os(tvOS)
        // The iPhone may have opted this game in, but Apple TV cannot run it.
        if !System.allGameTypes.contains(game.gameType) { return false }
        #endif
        if game.isUrlGame { return false }
        if game.gameType == .symbian { return true }
        if game.isAzaharArticBase { return false }
        if let explicit = explicitROMSyncFlag(game) {
            return explicit
        }
        return isPlatformROMSyncEnabled(game.gameType)
#endif
    }
    
    static func explicitROMSyncFlag(_ game: Game) -> Bool? {
        if let explicit = game.getExtraBool(key: ExtraKey.iCloudSyncROM.rawValue) {
            return explicit
        }
        if let number = game.getExtra(key: ExtraKey.iCloudSyncROM.rawValue) as? NSNumber {
            return number.boolValue
        }
        return nil
    }
    
    static func setGameROMSyncEnabled(_ game: Game, enabled: Bool) {
        if let extras = game.extras,
           let data = Game.updateExtra(extras: extras, key: ExtraKey.iCloudSyncROM.rawValue, value: enabled) {
            game.extras = data
        } else {
            game.extras = [ExtraKey.iCloudSyncROM.rawValue: enabled].jsonData()
        }
    }
    
    static func applyDefaultROMSyncFlag(to game: Game) {
        setGameROMSyncEnabled(game, enabled: isPlatformROMSyncEnabled(game.gameType))
    }
    
    static func isROMExcluded(relativePath: String) -> Bool {
        romExclusionSnapshot().contains(relativePath)
    }
    
    /// Opens Realm on the calling thread and copies ROM paths into a value type.
    static func romExclusionSnapshot() -> FilesSyncROMExclusion {
        var snapshot = FilesSyncROMExclusion()
#if SIDE_LOAD
        return snapshot
#else
        let games = Database.realm.objects(Game.self).where { !$0.isDeleted }
        for game in games {
            if game.gameType == .psv {
                if let title = PSVTitle(game: game) { snapshot.include(title, enabled: shouldSyncROM(game)) }
                continue
            }
            if let folder = game.folderROM {
                snapshot.folderSizes[folder.relativePath] = folder.size
                for part in folder.parts { snapshot.activeFolderParts.insert(folder.relativePath + "/" + part.role.rawValue) }
                for role in FolderROM.Role.allCases where folder.part(role) == nil {
                    snapshot.prefixes.insert(folder.relativePath + "/" + role.rawValue)
                }
            }
            collectROMPaths(game: game, files: &snapshot.romFiles, prefixes: &snapshot.romPrefixes)
            guard !shouldSyncROM(game) else { continue }
            collectROMPaths(game: game, files: &snapshot.files, prefixes: &snapshot.prefixes)
        }
        Log.debug("[iCloud Sync] ROM exclusion snapshot games=\(games.count) files=\(snapshot.files.count) prefixes=\(snapshot.prefixes.count) romFiles=\(snapshot.romFiles.count) romPrefixes=\(snapshot.romPrefixes.count)")
        return snapshot
#endif
    }
    
    // MARK: - ROM Transfer Limits
    
    /// Selectable ceilings for a single ROM reaching iCloud. 0 means no limit.
    static let romSizeLimitOptions: [Int64] = [
        100 * 1024 * 1024,
        200 * 1024 * 1024,
        500 * 1024 * 1024,
        1024 * 1024 * 1024,
        0
    ]
    
    static let defaultROMSizeLimit: Int64 = 1024 * 1024 * 1024
    
    /// Transfer ROM payloads only on unmetered networks. Off by default so ROM sync
    /// works out of the box; saves and other small data ignore this entirely.
    static var isROMWiFiOnly: Bool {
#if SIDE_LOAD
        return false
#else
        guard let raw = threadLocalSettings()?.getExtra(key: ExtraKey.iCloudSyncROMWiFiOnly.rawValue) else {
            return false
        }
        if let flag = raw as? Bool { return flag }
        if let number = raw as? NSNumber { return number.boolValue }
        return false
#endif
    }
    
    static func setROMWiFiOnly(_ enabled: Bool) {
#if SIDE_LOAD
        return
#else
        threadLocalSettings()?.updateExtra(key: ExtraKey.iCloudSyncROMWiFiOnly.rawValue, value: enabled)
#endif
    }
    
    /// Largest ROM allowed to reach iCloud, in bytes. 0 means no limit.
    static var romSizeLimit: Int64 {
#if SIDE_LOAD
        return 0
#else
        guard let raw = threadLocalSettings()?.getExtra(key: ExtraKey.iCloudSyncROMSizeLimit.rawValue) else {
            return defaultROMSizeLimit
        }
        return extraInt64(raw) ?? defaultROMSizeLimit
#endif
    }
    
    static func setROMSizeLimit(_ bytes: Int64) {
#if SIDE_LOAD
        return
#else
        // Persist as NSNumber so JSON 0 (No Limit) does not disappear or become a Bool.
        threadLocalSettings()?.updateExtra(key: ExtraKey.iCloudSyncROMSizeLimit.rawValue, value: NSNumber(value: bytes))
#endif
    }
    
    /// JSON extras type-erase numbers. NSNumber 0 also bridges to `false`, which must
    /// still mean "No Limit" rather than falling back to the 1 GB default.
    private static func extraInt64(_ raw: Any) -> Int64? {
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? 1 : 0
            }
            return number.int64Value
        }
        if let value = raw as? Int64 { return value }
        if let value = raw as? Int { return Int64(value) }
        if let value = raw as? Double { return Int64(value) }
        if let value = raw as? String { return Int64(value) }
        if let value = raw as? Bool { return value ? 1 : 0 }
        return nil
    }
    
    /// Snapshot of both ROM limits, so the engine reads Realm once per scan.
    static func romTransferLimits() -> FilesSyncROMTransferLimits {
        FilesSyncROMTransferLimits(wifiOnly: isROMWiFiOnly, sizeLimit: romSizeLimit)
    }
    
    static func ownsFolderFile(_ relative: String, folder: FolderROM) -> Bool {
        guard relative.hasPrefix(folder.relativePath + "/"),
              let game = Database.realm.object(ofType: Game.self, forPrimaryKey: folder.id),
              !game.isDeleted, game.folderROM == folder else { return false }
        return folder.parts.contains { relative.hasPrefix(folder.relativePath + "/" + $0.role.rawValue + "/") }
    }

    static func collectROMPaths(game: Game, files: inout Set<String>, prefixes: inout Set<String>) {
        for url in game.iCloudROMFileURLs {
            guard let relative = documentsRelativePath(from: url) else { continue }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                prefixes.insert(relative)
            } else if url.hasDirectoryPath {
                prefixes.insert(relative)
            } else {
                files.insert(relative)
            }
        }
    }
}

extension Game {
    /// Local ROM files/directories that belong to this game for iCloud include/exclude.
    var iCloudROMFileURLs: [URL] {
        if gameType == .psv { return PSVTitle(game: self)?.urls ?? [] }
        if isFolderROM { return folderROM.map { [$0.root] } ?? [] }
        if isUrlGame || isAzaharArticBase || gameType == .symbian {
            return []
        }
        let url = romUrl
        guard url.isFileURL else { return [] }
        
        if gameType == ._3ds, fileExtension.lowercased() == "app", let range = url.path.range(of: "/content/") {
            let gamePath = String(url.path[...range.lowerBound])
            let updatePath = gamePath.replacingOccurrences(of: "/00040000/", with: "/0004000e/")
            let dlcPath = gamePath.replacingOccurrences(of: "/00040000/", with: "/0004008c/")
            return [gamePath, updatePath, dlcPath].map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        
        if isPSPPBPGame {
            return [URL(fileURLWithPath: url.deletingLastPathComponent().path, isDirectory: true)]
        }
        
        if isMultiFileGame {
            let parsed = Self.parseMultiFileROMURLs(playlist: url)
            if parsed.isEmpty {
                Log.debug("[iCloud Sync] Failed to parse multi-file ROM playlist, falling back to parent directory: \(url.lastPathComponent)")
                return [url.deletingLastPathComponent()]
            }
            return parsed
        }
        
        if gameType == .ps1, fileExtension.lowercased() == "bin" {
            let binUrl = URL(fileURLWithPath: R.Path.Data.appendingPathComponent(fileName))
            let cueUrl = binUrl.deletingPathExtension().appendingPathExtension("cue")
            var urls = [binUrl]
            if FileManager.default.fileExists(atPath: cueUrl.path) {
                urls.append(cueUrl)
            }
            return urls
        }
        
        return [url]
    }
    
    private static func parseMultiFileROMURLs(playlist: URL) -> [URL] {
        let directory = playlist.deletingLastPathComponent()
        guard let text = try? String(contentsOf: playlist, encoding: .utf8) else {
            return []
        }
        let ext = playlist.pathExtension.lowercased()
        var names: [String] = []
        if ext == "m3u" {
            names = text.components(separatedBy: .newlines).compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { return nil }
                return trimmed
            }
        } else if ext == "cue" {
            names = cueFileNames(in: text)
        } else if ext == "gdi" {
            names = gdiFileNames(in: text)
        }
        
        var urls: [URL] = [playlist]
        var seen = Set([playlist.lastPathComponent.lowercased()])
        for name in names {
            let fileURL = directory.appendingPathComponent(name)
            let key = fileURL.lastPathComponent.lowercased()
            if seen.insert(key).inserted {
                urls.append(fileURL)
            }
            if fileURL.pathExtension.lowercased() == "cue" || fileURL.pathExtension.lowercased() == "gdi",
               fileURL != playlist,
               let nested = try? String(contentsOf: fileURL, encoding: .utf8) {
                let nestedNames = fileURL.pathExtension.lowercased() == "cue" ? cueFileNames(in: nested) : gdiFileNames(in: nested)
                for nestedName in nestedNames {
                    let nestedURL = fileURL.deletingLastPathComponent().appendingPathComponent(nestedName)
                    let nestedKey = nestedURL.lastPathComponent.lowercased()
                    if seen.insert(nestedKey).inserted {
                        urls.append(nestedURL)
                    }
                }
            }
        }
        return urls
    }
    
    private static func cueFileNames(in text: String) -> [String] {
        var names: [String] = []
        let quoted = try? NSRegularExpression(pattern: #"FILE\s+"([^"]+)""#, options: [.caseInsensitive])
        let unquoted = try? NSRegularExpression(pattern: #"FILE\s+(\S+)"#, options: [.caseInsensitive])
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        quoted?.matches(in: text, range: range).forEach { match in
            if match.numberOfRanges > 1 {
                names.append(nsText.substring(with: match.range(at: 1)))
            }
        }
        if names.isEmpty {
            unquoted?.matches(in: text, range: range).forEach { match in
                if match.numberOfRanges > 1 {
                    names.append(nsText.substring(with: match.range(at: 1)))
                }
            }
        }
        return names
    }
    
    private static func gdiFileNames(in text: String) -> [String] {
        var names: [String] = []
        let quoted = try? NSRegularExpression(pattern: #""([^"]+)""#)
        let nsText = text as NSString
        quoted?.matches(in: text, range: NSRange(location: 0, length: nsText.length)).forEach { match in
            if match.numberOfRanges > 1 {
                names.append(nsText.substring(with: match.range(at: 1)))
            }
        }
        if !names.isEmpty {
            return names
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        for line in lines.dropFirst() {
            let components = line.split(separator: " ", omittingEmptySubsequences: true)
            if components.count >= 5 {
                names.append(String(components[components.count - 2]))
            }
        }
        return names
    }
}
