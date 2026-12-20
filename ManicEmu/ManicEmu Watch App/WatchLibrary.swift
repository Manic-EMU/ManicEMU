//
//  WatchLibrary.swift
//  ManicEmu Watch App
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Combine
import Foundation

struct WatchStoredGame: Codable, Identifiable, Equatable {
    var record: WatchSyncGame
    var lastPlayed: Date?
    var volume: Double
    var fastForward: Int
    /// Hash already agreed with the phone. Nil in meta written before this field existed.
    var agreedSaveHash: String?

    var id: String { record.id }
}

struct WatchSaveStateItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var date: Date
}

/// JSON catalog plus the ROM, cover, save, and state files for games sent from iPhone.
final class WatchLibrary: ObservableObject {
    static let shared = WatchLibrary()

    @Published private(set) var games: [WatchStoredGame] = []
    @Published var accentHex = "#FF3B30"
    /// Shared output level, 0...5. Five is full volume, the previous mixer gain of 0.8.
    @Published var outputLevel = 5
    @Published var excludedSystems: Set<String> = []
    @Published var crownUpButton = "A"
    @Published var crownDownButton = "A"
    @Published var sawStickGuide = false
    @Published var toast: String?
    @Published var loading: String?
    @Published var pendingSaveGameId: String?
    @Published var playingGameId = ""

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        loadSettings()
        reloadGames()
    }

    static let walkerID = "pokewalker-library"
    @Published var walkerSelection: UUID?
    @Published var showWalker = false
    var walkers: [WalkerUnit] {
        WalkerStore.shared.units.filter { $0.record.watch || $0.record.phase == .sending }
            .sorted { $0.record.lastUsed > $1.record.lastUsed }
    }

    static let vmuID = "vmu-library"
    static let mirrorID = "vmu-display"
    @Published var mirrorTitle: String?
    @Published var showMirror = false

    var cards: [WatchStoredGame] {
        games.filter { $0.record.system == "vmu" && !$0.record.saveHash.isEmpty &&
            FileManager.default.fileExists(atPath: saveURL(for: $0).path) }
            .sorted { $0.record.title < $1.record.title }
    }

    var displayGames: [WatchStoredGame] {
        var result = games.filter { $0.record.system != "vmu" }
        func entry(_ id: String, _ title: String, _ date: Date?) -> WatchStoredGame {
            WatchStoredGame(record: WatchSyncGame(id: id, title: title, system: "dc", dominantHex: "#ED6336"),
                            lastPlayed: date, volume: 1, fastForward: 1)
        }
        if let walker = walkers.first {
            let entry = WatchSyncGame(id: Self.walkerID, title: "Pokéwalker", system: "walker", dominantHex: "#E83935")
            result.append(WatchStoredGame(record: entry, lastPlayed: walker.record.lastUsed, volume: 1, fastForward: 1))
        }
        let installed = cards
        if !installed.isEmpty {
            result.append(entry(Self.vmuID, "Dreamcast VMU", installed.compactMap(\.lastPlayed).max()))
        }
        if let mirrorTitle { result.append(entry(Self.mirrorID, mirrorTitle, .distantFuture)) }
        return result
    }

    var visibleGames: [WatchStoredGame] {
        displayGames.filter { !excludedSystems.contains($0.record.system) }
            .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
    }

    var systemsInLibrary: [String] {
        Array(Set(displayGames.map(\.record.system))).sorted()
    }

    func game(_ id: String) -> WatchStoredGame? {
        games.first { $0.id == id }
    }

    func showToast(_ message: String) {
        toast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.toast == message { self?.toast = nil }
        }
    }

    // MARK: - Paths

    var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("WatchLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var firmwareDirectory: URL {
        let url = root.appendingPathComponent("Firmware", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func directory(for id: String) -> URL {
        let url = root.appendingPathComponent("games", isDirectory: true).appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func romURL(for game: WatchStoredGame) -> URL {
        directory(for: game.id).appendingPathComponent("game.\(game.record.romExtension)")
    }

    func saveURL(for game: WatchStoredGame) -> URL {
        directory(for: game.id).appendingPathComponent("game.\(game.record.saveExtension)")
    }

    func coverURL(for id: String) -> URL {
        directory(for: id).appendingPathComponent("cover.jpg")
    }

    func pendingSaveURL(for id: String) -> URL {
        directory(for: id).appendingPathComponent("pending-save")
    }

    private func statesDirectory(for id: String) -> URL {
        let url = directory(for: id).appendingPathComponent("states", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Settings

    private var settingsURL: URL { root.appendingPathComponent("library.json") }

    private struct Settings: Codable {
        var accentHex: String
        var excludedSystems: [String]
        /// Missing on older settings files. Nil keeps full volume.
        var outputLevel: Int?
        /// 5 means `outputLevel` is already on the five-step scale. Nil is the old 0...10 value.
        var volumeScale: Int?
        /// Previous single mapping. Kept so an older settings file still decodes.
        var crownButton: String
        var crownUpButton: String?
        var crownDownButton: String?
        var sawStickGuide: Bool
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? decoder.decode(Settings.self, from: data) else { return }
        accentHex = settings.accentHex.isEmpty ? accentHex : settings.accentHex
        outputLevel = Self.migratedOutputLevel(settings.outputLevel ?? 10, scale: settings.volumeScale)
        excludedSystems = Set(settings.excludedSystems)
        let legacy = settings.crownButton.isEmpty ? "A" : settings.crownButton
        crownUpButton = settings.crownUpButton ?? legacy
        crownDownButton = settings.crownDownButton ?? legacy
        sawStickGuide = settings.sawStickGuide
    }

    func saveSettings() {
        let settings = Settings(accentHex: accentHex,
                                excludedSystems: Array(excludedSystems),
                                outputLevel: outputLevel,
                                volumeScale: 5,
                                crownButton: crownUpButton,
                                crownUpButton: crownUpButton,
                                crownDownButton: crownDownButton,
                                sawStickGuide: sawStickGuide)
        if let data = try? encoder.encode(settings) {
            try? data.write(to: settingsURL, options: .atomic)
        }
    }

    func setExcluded(_ systems: Set<String>) {
        excludedSystems = systems
        saveSettings()
    }

    func setCrown(up: Bool, _ button: String) {
        if up {
            crownUpButton = button
        } else {
            crownDownButton = button
        }
        saveSettings()
    }

    func markGuideSeen() {
        sawStickGuide = true
        saveSettings()
    }

    func setAccent(_ hex: String) {
        guard !hex.isEmpty, hex != accentHex else { return }
        accentHex = hex
        saveSettings()
    }

    /// Shared output level, 0...5. Five is full volume.
    func setOutputLevel(_ level: Int) {
        let clamped = min(max(level, 0), 5)
        guard clamped != outputLevel else { return }
        outputLevel = clamped
        saveSettings()
    }

    /// Old files stored 0...10. Fold that onto 0...5 once; a later save records the new scale.
    private static func migratedOutputLevel(_ stored: Int, scale: Int?) -> Int {
        if scale == 5 { return min(max(stored, 0), 5) }
        let legacy = min(max(stored, 0), 10)
        return Int((Double(legacy) * 5.0 / 10.0).rounded(.toNearestOrAwayFromZero))
    }

    // MARK: - Games

    private func reloadGames() {
        let folder = root.appendingPathComponent("games", isDirectory: true)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        games = ids.compactMap { id in
            let meta = folder.appendingPathComponent(id).appendingPathComponent("meta.json")
            guard let data = try? Data(contentsOf: meta) else { return nil }
            return try? decoder.decode(WatchStoredGame.self, from: data)
        }
    }

    private func write(_ game: WatchStoredGame) {
        let url = directory(for: game.id).appendingPathComponent("meta.json")
        if let data = try? encoder.encode(game) {
            try? data.write(to: url, options: .atomic)
        }
        if let index = games.firstIndex(where: { $0.id == game.id }) {
            games[index] = game
        } else {
            games.append(game)
        }
    }

    func deleteGame(_ id: String) {
        try? FileManager.default.removeItem(at: directory(for: id))
        games.removeAll { $0.id == id }
        if pendingSaveGameId == id { pendingSaveGameId = nil }
    }

    func ensureGame(from record: WatchSyncGame) -> WatchStoredGame {
        var stored: WatchStoredGame
        if var existing = game(record.id) {
            existing.record.title = record.title
            existing.record.system = record.system
            existing.record.romExtension = record.romExtension
            existing.record.saveExtension = record.saveExtension
            if !record.dominantHex.isEmpty { existing.record.dominantHex = record.dominantHex }
            stored = existing
        } else {
            stored = WatchStoredGame(record: record, lastPlayed: nil, volume: 1, fastForward: 1)
        }
        // The phone catalog already carries file hashes. Keep them empty until the bytes are on disk,
        // or the cover task sees the same id before and after the JPEG arrives and never reloads.
        if !FileManager.default.fileExists(atPath: romURL(for: stored).path) {
            stored.record.romHash = ""
        }
        if !FileManager.default.fileExists(atPath: coverURL(for: stored.id).path) {
            stored.record.coverHash = ""
        }
        if !FileManager.default.fileExists(atPath: saveURL(for: stored).path) {
            stored.record.saveHash = ""
        }
        if record.system == "vmu" { stored.record.biosHash = biosHash(for: "vmu") }
        write(stored)
        return stored
    }

    func update(_ id: String, _ change: (inout WatchStoredGame) -> Void) {
        guard var game = game(id) else { return }
        change(&game)
        write(game)
    }

    func notePlayed(_ id: String) {
        update(id) { $0.lastPlayed = Date() }
    }

    func catalog() -> WatchSyncCatalog {
        let records = games.map { game -> WatchSyncGame in
            var record = game.record
            record.romHash = hash(of: romURL(for: game))
            record.coverHash = hash(of: coverURL(for: game.id))
            record.saveHash = hash(of: saveURL(for: game))
            record.biosHash = biosHash(for: record.system)
            record.playing = playingGameId == game.id
            return record
        }
        return WatchSyncCatalog(accentHex: accentHex, playingGameId: playingGameId, games: records)
    }

    func hash(of url: URL) -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return ""
        }
        // mGBA creates game.sav on open, before any battery data exists. A zero-byte file is not a save.
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { return "" }
        return WatchSyncHash.sha256(of: url)
    }

    private func biosHash(for system: String) -> String {
        guard let name = WatchSyncSystems.biosFileName(for: system) else { return "" }
        return hash(of: firmwareDirectory.appendingPathComponent(name))
    }

    @discardableResult
    func storeFile(_ source: URL, to destination: URL) -> Bool {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            try? FileManager.default.removeItem(at: source)
            return true
        } catch {
            return false
        }
    }

    func states(for id: String) -> [WatchSaveStateItem] {
        let folder = statesDirectory(for: id)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.compactMap { name in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            return try? decoder.decode(WatchSaveStateItem.self, from: data)
        }.sorted { $0.date > $1.date }
    }

    func addState(for id: String, data: Data, thumbnail: Data?) -> WatchSaveStateItem? {
        let item = WatchSaveStateItem(id: UUID().uuidString,
                                      title: String(format: String(localized: "WatchStateName"), states(for: id).count + 1),
                                      date: Date())
        let folder = statesDirectory(for: id)
        do {
            try data.write(to: folder.appendingPathComponent("\(item.id).state"), options: .atomic)
            if let thumbnail {
                try thumbnail.write(to: folder.appendingPathComponent("\(item.id).jpg"), options: .atomic)
            }
            if let meta = try? encoder.encode(item) {
                try meta.write(to: folder.appendingPathComponent("\(item.id).json"), options: .atomic)
            }
            return item
        } catch {
            return nil
        }
    }

    func stateData(_ id: String, gameId: String) -> Data? {
        try? Data(contentsOf: statesDirectory(for: gameId).appendingPathComponent("\(id).state"))
    }

    func stateThumbnail(_ id: String, gameId: String) -> URL {
        statesDirectory(for: gameId).appendingPathComponent("\(id).jpg")
    }

    func deleteState(_ id: String, gameId: String) {
        let folder = statesDirectory(for: gameId)
        for suffix in ["state", "png", "jpg", "json"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).\(suffix)"))
        }
        objectWillChange.send()
    }

    func debugSnapshot() -> String {
        if games.isEmpty { return "empty" }
        return games.map { game in
            let rom = FileManager.default.fileExists(atPath: romURL(for: game).path)
            let cover = FileManager.default.fileExists(atPath: coverURL(for: game.id).path)
            let save = FileManager.default.fileExists(atPath: saveURL(for: game).path)
            let color = game.record.dominantHex.isEmpty ? "-" : game.record.dominantHex
            return "\(game.record.title) system=\(game.record.system) color=\(color) rom=\(rom) cover=\(cover) save=\(save) ext=\(game.record.romExtension)/\(game.record.saveExtension)"
        }.joined(separator: " | ")
    }
}
