//
//  WatchSyncContract.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import CryptoKit
import Foundation
import os

/// File kinds carried by `WCSession.transferFile`.
enum WatchSyncKind: String {
    case rom
    case cover
    case bios
    case save
    case screenshot
}

/// One game the phone has marked Play on Apple Watch, or that the watch currently has.
struct WatchSyncGame: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var system: String
    var romHash: String
    var coverHash: String
    var saveHash: String
    var biosHash: String
    var dominantHex: String
    var romExtension: String
    var saveExtension: String
    /// Hash the receiver refused. The sender must not offer that file again.
    var rejectedSaveHash: String
    var playing: Bool

    init(id: String,
         title: String,
         system: String,
         romHash: String = "",
         coverHash: String = "",
         saveHash: String = "",
         biosHash: String = "",
         dominantHex: String = "",
         romExtension: String = "",
         saveExtension: String = "",
         rejectedSaveHash: String = "",
         playing: Bool = false) {
        self.id = id
        self.title = title
        self.system = system
        self.romHash = romHash
        self.coverHash = coverHash
        self.saveHash = saveHash
        self.biosHash = biosHash
        self.dominantHex = dominantHex
        self.romExtension = romExtension
        self.saveExtension = saveExtension
        self.rejectedSaveHash = rejectedSaveHash
        self.playing = playing
    }
}

/// Latest directory each side publishes through `updateApplicationContext`.
struct WatchSyncCatalog: Codable, Equatable {
    var accentHex: String
    var playingGameId: String
    var games: [WatchSyncGame]
    // Explicit removals and their receipts. Missing catalog entries are not deletions.
    var removedVMUs: [String]? = nil
    var removeVMUBIOS: Bool? = nil
    var pendingVMUs: [String: String]? = nil

    static let empty = WatchSyncCatalog(accentHex: "", playingGameId: "", games: [])
}

/// Transport completion does not confirm installation. Retry only unacknowledged revisions.
final class VMUTransferRetries {
    private var attempts: [String: (hash: String, count: Int)] = [:]

    func schedule(id: String, kind: String, hash: String, acknowledged: @escaping () -> Bool,
                  retry: @escaping () -> Void) {
        let key = id + "/" + kind
        let previous = attempts[key]
        let count = previous?.hash == hash ? (previous?.count ?? 0) + 1 : 1
        guard count <= 3 else { return }
        attempts[key] = (hash, count)
        DispatchQueue.main.asyncAfter(deadline: .now() + [10.0, 30.0, 90.0][count - 1]) { [weak self] in
            guard let self, let current = self.attempts[key], current.hash == hash, current.count == count else { return }
            if acknowledged() { self.attempts.removeValue(forKey: key) }
            else { retry() }
        }
    }
}

enum WatchSyncSystems {
    static let supported: Set<String> = [
        "gb", "gbc", "gba", "snes", "nes", "fds", "sg1000", "ms", "md", "gg", "ngp", "ngpc"
    ]

    static func saveExtension(for system: String) -> String {
        switch system {
        case "vmu": return "bin"
        case "gb", "gbc", "gba", "fds":
            return "sav"
        case "ngp", "ngpc":
            return "flash"
        default:
            return "srm"
        }
    }

    /// Firmware file sent to the watch when one has been imported. Missing GB, GBC, and GBA files are fine.
    static func biosFileName(for system: String) -> String? {
        switch system {
        case "gb":
            return "gb_bios.bin"
        case "gbc":
            return "gbc_bios.bin"
        case "gba":
            return "gba_bios.bin"
        case "vmu": return VMUImage.firmwareName
        case "fds":
            return "disksys.rom"
        case "ngp":
            return "ngp_bios.bin"
        case "ngpc":
            return "ngpc_bios.bin"
        default:
            return nil
        }
    }

    /// NGP, NGPC, and FDS cannot be enabled for the watch until this file exists.
    static func requiresBIOS(_ system: String) -> Bool {
        system == "ngp" || system == "ngpc" || system == "fds"
    }

    static func displayName(for system: String) -> String {
        switch system {
        case "walker": return "Pokéwalker"
        case "dc", "vmu": return "Dreamcast"
        case "gb": return "Game Boy"
        case "gbc": return "Game Boy Color"
        case "gba": return "Game Boy Advance"
        case "snes": return "SNES"
        case "nes": return "NES"
        case "fds": return "Famicom Disk System"
        case "sg1000": return "SG-1000"
        case "ms": return "Master System"
        case "md": return "Mega Drive"
        case "gg": return "Game Gear"
        case "ngp": return "Neo Geo Pocket"
        case "ngpc": return "Neo Geo Pocket Color"
        default: return system
        }
    }

    /// Short library title. The filter list still uses `displayName`.
    static func abbreviation(for system: String) -> String {
        switch system {
        case "walker": return "Pokéwalker"
        case "dc", "vmu": return "DC"
        case "gb": return "GB"
        case "gbc": return "GBC"
        case "gba": return "GBA"
        case "snes": return "SNES"
        case "nes": return "NES"
        case "fds": return "FDS"
        case "sg1000": return "SG-1000"
        case "ms": return "MS"
        case "md": return "MD"
        case "gg": return "GG"
        case "ngp": return "NGP"
        case "ngpc": return "NGPC"
        default: return system.uppercased()
        }
    }
}

enum WatchSyncContext {
    static let iosCatalog = "iosCatalog"
    static let watchCatalog = "watchCatalog"
}

enum WatchSyncUserInfo {
    static let op = "op"
    static let delete = "delete"
    static let gameId = "gameId"
}

enum WatchSyncMeta {
    static let gameId = "gameId"
    static let kind = "kind"
    static let sha256 = "sha256"
    static let system = "system"
    static let title = "title"
    static let dominantHex = "dominantHex"
    static let fileName = "fileName"
    static let romExtension = "romExtension"
    static let saveExtension = "saveExtension"

    static func dictionary(game: WatchSyncGame, kind: WatchSyncKind, fileName: String, hash: String) -> [String: Any] {
        [
            gameId: game.id,
            self.kind: kind.rawValue,
            sha256: hash,
            system: game.system,
            title: game.title,
            dominantHex: game.dominantHex,
            self.fileName: fileName,
            romExtension: game.romExtension,
            saveExtension: game.saveExtension
        ]
    }
}

enum WatchSyncCodec {
    static func encode(_ catalog: WatchSyncCatalog) -> String {
        guard let data = try? JSONEncoder().encode(catalog) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func decode(_ string: String) -> WatchSyncCatalog? {
        guard let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WatchSyncCatalog.self, from: data)
    }
}

extension WatchSyncCatalog {
    /// One line describing the catalog. Used by the DEBUG sync log.
    var debugSummary: String {
        let items = games.map { game in
            let id = String(game.id.prefix(8))
            return "\(game.title) id=\(id) system=\(game.system) rom=\(WatchSyncLog.shortHash(game.romHash)) cover=\(WatchSyncLog.shortHash(game.coverHash)) save=\(WatchSyncLog.shortHash(game.saveHash)) bios=\(WatchSyncLog.shortHash(game.biosHash)) ext=\(game.romExtension)/\(game.saveExtension) color=\(game.dominantHex.isEmpty ? "-" : game.dominantHex) playing=\(game.playing)"
        }.joined(separator: " | ")
        let playing = playingGameId.isEmpty ? "-" : String(playingGameId.prefix(8))
        return "accent=\(accentHex.isEmpty ? "-" : accentHex) playing=\(playing) count=\(games.count) [\(items)]"
    }
}

/// DEBUG-only trace of the iPhone ↔ watch transfer. Release builds keep the calls and emit nothing.
enum WatchSyncLog {
    static func iOS(_ message: @autoclosure () -> String) {
        #if DEBUG
        emit("iOS", message())
        #endif
    }

    static func watch(_ message: @autoclosure () -> String) {
        #if DEBUG
        emit("watch", message())
        #endif
    }

    static func shortHash(_ hash: String) -> String {
        hash.isEmpty ? "-" : String(hash.prefix(8))
    }

    static func byteCount(of url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? -1
    }

    #if DEBUG
    private static let iosLogger = Logger(subsystem: "com.aoshuang.manicemu.watchsync", category: "iOS")
    private static let watchLogger = Logger(subsystem: "com.aoshuang.manicemu.watchsync", category: "watch")

    private static func emit(_ side: String, _ message: String) {
        let line = "[WatchSync][\(side)] \(message)"
        let logger = side == "iOS" ? iosLogger : watchLogger
        logger.log("\(line, privacy: .public)")
    }
    #endif
}

enum WatchSyncHash {
    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 1 << 20)) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
