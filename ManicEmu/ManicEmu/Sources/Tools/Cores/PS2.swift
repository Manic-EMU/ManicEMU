//
//  PS2.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/27.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import AVFoundation
#if !SIMULATOR
import PCSX2
// ARMSX2 is deferred beyond 2.1.1.
// import ARMSX2

protocol PS2Backend: AnyObject {
    var dataDirectory: String { get set }
    var biosDirectory: String { get set }
    var biosFileName: String { get set }
    var jitAvailable: Bool { get set }
    var fastInterpreter: Bool { get set }
    var isMuted: Bool { get set }
    var speedMultiplier: Float { get set }
    var upscaleMultiplier: Int { get set }
    var isRunning: Bool { get }
    var achievementEventHandler: (([String: Any]) -> Void)? { get set }
    var errorHandler: ((String) -> Void)? { get set }
    func setSettingValues(_ values: [String: String])
    func setSettingValue(_ value: String?, section: String, key: String)
    func gameCRC(forPath path: String) -> UInt32
    func changeDisc(atPath path: String, completion: @escaping @Sendable (Bool) -> Void)
    func applyCheatsEnabled(_ enabled: Bool, names: [String])
    func pause()
    func resume()
    func reset()
    func stop()
    func saveState(toPath path: String) -> Bool
    func loadState(fromPath path: String) -> Bool
    func setButton(_ button: PCSX2Button, pressed: Bool, port: Int)
    func setLeftStickX(_ x: Float, y: Float, port: Int)
    func setRightStickX(_ x: Float, y: Float, port: Int)
}

extension PCSX2Core: PS2Backend {}

extension PS2Backend {
    // ARMSX2 reads CUE sheets itself. PCSX2 needs the same image path for boot and CRC lookup.
    func imageURL(for url: URL) -> URL? {
        guard self is PCSX2Core, url.pathExtension.lowercased() == "cue" else { return url }
        guard let sheet = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              sheet.isRegularFile == true, let size = sheet.fileSize, size <= 65536,
              let text = try? String(contentsOf: url, encoding: .utf8), !text.contains("\0") else { return nil }

        // A flat image cannot represent multiple tracks, gaps or a nonzero start.
        let lines = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.prefix(while: { !$0.isWhitespace }).uppercased() != "REM" else { return nil }
            return trimmed
        }
        guard lines.count == 3 else { return nil }
        let track = lines[1].uppercased().split(whereSeparator: \.isWhitespace)
        let index = lines[2].uppercased().split(whereSeparator: \.isWhitespace)
        guard index == ["INDEX", "01", "00:00:00"] else { return nil }
        let sectorSize: Int
        if track == ["TRACK", "01", "MODE2/2352"] {
            sectorSize = 2352
        } else if track == ["TRACK", "01", "MODE1/2048"] {
            sectorSize = 2048
        } else {
            return nil
        }

        let file = lines[0] as NSString
        let pattern = #"^FILE[ \t]+(?:"([^"]+)"|'([^']+)'|(\S+))[ \t]+BINARY$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: lines[0], range: NSRange(location: 0, length: file.length)),
              let range = (1...3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { return nil }
        let name = file.substring(with: range)
        guard name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:\"")) == nil else { return nil }
        let image = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
        guard ["bin", "iso"].contains(image.pathExtension.lowercased()),
              let values = try? image.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let bytes = values.fileSize, bytes >= 17 * sectorSize, bytes % sectorSize == 0 else { return nil }
        return image
    }

    func gameCRC(for game: Game) -> UInt32 {
        var url = game.romUrl
        if game.isPS2Playlist {
            let playlist = PS2EmulatorBridge.shared.playlist(for: game) ?? PS2Playlist(game: game)
            guard let disc = playlist?.current else { return 0 }
            url = disc
        }
        guard let image = imageURL(for: url) else { return 0 }
        return gameCRC(forPath: image.path)
    }
}

/*
extension ARMSX2Core: PS2Backend {
    func setButton(_ button: PCSX2Button, pressed: Bool, port: Int) {
        // Both frameworks use the DualShock 2 bind indices.
        guard let bind = ARMSX2Button(rawValue: button.rawValue) else { return }
        setButton(bind, pressed: pressed, port: port)
    }
}
*/
#endif

extension GameType
{
    static let ps2 = GameType("public.aoshuang.game.ps2")
}

@objc enum PS2GameInput: Int, Input, CaseIterable {
    case a
    case b
    case x
    case y
    case up
    case down
    case left
    case right
    case l1
    case l2
    case l3
    case r1
    case r2
    case r3
    case leftThumbstickUp
    case leftThumbstickDown
    case leftThumbstickLeft
    case leftThumbstickRight
    case rightThumbstickUp
    case rightThumbstickDown
    case rightThumbstickLeft
    case rightThumbstickRight
    case start
    case select
    case flex
    case menu

    var type: InputType {
        return .game(.ps2)
    }
    
    var isContinuous: Bool {
        switch self
        {
        case .leftThumbstickUp, .leftThumbstickDown, .leftThumbstickLeft, .leftThumbstickRight: return true
        case .rightThumbstickUp, .rightThumbstickDown, .rightThumbstickLeft, .rightThumbstickRight: return true
        default: return false
        }
    }
    
    init?(stringValue: String) {
        if stringValue == "a" { self = .a }
        else if stringValue == "b" { self = .b }
        else if stringValue == "x" { self = .x }
        else if stringValue == "y" { self = .y }
        else if stringValue == "up" { self = .up }
        else if stringValue == "down" { self = .down }
        else if stringValue == "left" { self = .left }
        else if stringValue == "right" { self = .right }
        else if stringValue == "l1" { self = .l1 }
        else if stringValue == "l2" { self = .l2 }
        else if stringValue == "l3" { self = .l3 }
        else if stringValue == "r1" { self = .r1 }
        else if stringValue == "r2" { self = .r2 }
        else if stringValue == "r3" { self = .r3 }
        else if stringValue == "leftThumbstickUp" { self = .leftThumbstickUp }
        else if stringValue == "leftThumbstickDown" { self = .leftThumbstickDown }
        else if stringValue == "leftThumbstickLeft" { self = .leftThumbstickLeft }
        else if stringValue == "leftThumbstickRight" { self = .leftThumbstickRight }
        else if stringValue == "rightThumbstickUp" { self = .rightThumbstickUp }
        else if stringValue == "rightThumbstickDown" { self = .rightThumbstickDown }
        else if stringValue == "rightThumbstickLeft" { self = .rightThumbstickLeft }
        else if stringValue == "rightThumbstickRight" { self = .rightThumbstickRight }
        else if stringValue == "menu" { self = .menu }
        else if stringValue == "flex" { self = .flex }
        else if stringValue == "start" { self = .start }
        else if stringValue == "select" { self = .select }
        else { return nil }
    }
}

struct PS2: DeltaCoreProtocol {
    static let core = PS2()
    
    var name: String { "PS2" }
    var identifier: String { "com.aoshuang.PS2Core" }
    var version: String? { "1.0.0" }
    
    var gameType: GameType { GameType.ps2 }
    var gameInputType: Input.Type { PS2GameInput.self }
    var allInputs: [Input] { PS2GameInput.allCases }
    var gameSaveFileExtension: String { "srm" }
    
    
    let videoFormat = VideoFormat(format: .bitmap(.bgra8), dimensions: CGSize(width: 640, height: 480))
    
    var supportedCheatFormats: Set<CheatFormat> {
        return []
    }
    
    var emulatorBridge: EmulatorBridging { PS2EmulatorBridge.shared }
    
    private init() {}
}


/// Keep the M3U as the library identity. Only the mounted image goes to the VM.
final class PS2Playlist {
    let url: URL
    let discs: [URL]
    private(set) var index: Int
    private(set) var changing = false
    var current: URL { discs[index] }

    init?(game: Game, preferredDisc: String? = nil) {
        guard game.isPS2Playlist else { return nil }
        let playlist = game.romUrl
        guard let info = try? playlist.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, size <= 65536,
              let text = try? String(contentsOf: playlist, encoding: .utf8) else { return nil }
        let names = FilesImporter.playlistEntries(in: text)
        guard !names.isEmpty else { return nil }
        var images = [URL]()
        for name in names {
            // The importer stores each image alongside the playlist. Never follow external paths.
            guard name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:\0")) == nil else { return nil }
            let disc = playlist.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
            guard Self.isDisc(disc) else { return nil }
            images.append(disc)
        }
        url = playlist
        discs = images
        let selected = preferredDisc ?? game.getExtraString(key: ExtraKey.ps2DiscName.rawValue)
        index = names.firstIndex(where: { $0 == selected }) ?? 0
    }

    private static func isDisc(_ url: URL) -> Bool {
        guard ["iso", "chd", "cue", "bin", "img", "cso", "zso", "gz"].contains(url.pathExtension.lowercased()),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink == false && (values.fileSize ?? 0) > 0
    }

    var diskInfo: LibretroDisk {
        let info = LibretroDisk()
        info.diskCount = discs.count
        info.currentDiskIndex = index
        info.diskPaths = discs.map(\.path)
        info.diskLabels = discs.map(\.lastPathComponent)
        return info
    }

    func change(to next: Int, game: Game, completion: @escaping (Bool) -> Void) {
#if !SIMULATOR
        let bridge = PS2EmulatorBridge.shared
        guard !changing, discs.indices.contains(next), !game.isInvalidated, !game.isDeleted,
              bridge.playlist(for: game) === self, bridge.core.isRunning,
              Self.isDisc(discs[next]), let image = bridge.core.imageURL(for: discs[next]) else {
            completion(false)
            return
        }
        let finish: @MainActor (Bool) -> Void = { [weak self] success in
            guard let self else { return }
            self.changing = false
            guard !game.isInvalidated, !game.isDeleted, bridge.playlist(for: game) === self else { return }
            if success {
                self.index = next
                if game.getExtraString(key: ExtraKey.ps2DiscName.rawValue) != self.current.lastPathComponent {
                    game.updateExtra(key: ExtraKey.ps2DiscName.rawValue, value: self.current.lastPathComponent)
                }
            }
            completion(success)
        }
        guard next != index else {
            MainActor.assumeIsolated { finish(true) }
            return
        }
        changing = true
        bridge.core.changeDisc(atPath: image.path) { success in
            MainActor.assumeIsolated { finish(success) }
        }
#else
        completion(false)
#endif
    }
}

class PS2EmulatorBridge : EmulatorBridgeBase {
    static let shared = PS2EmulatorBridge()
    
    /// PCSX2 emulates two DualShock 2 ports.
    private static let portCount = 2
    
    private var leftThumbstickPositions = [CGPoint](repeating: .zero, count: PS2EmulatorBridge.portCount)
    private var rightThumbstickPositions = [CGPoint](repeating: .zero, count: PS2EmulatorBridge.portCount)
    
#if !SIMULATOR
    static func backend(armsx2: Bool) -> PS2Backend {
        // if armsx2 { return ARMSX2Core.shared }
        return PCSX2Core.shared
    }

    private(set) var core: PS2Backend = PCSX2Core.shared
#endif

    private var playlist: PS2Playlist?

    func playlist(for game: Game) -> PS2Playlist? {
        guard game.isPS2Playlist, playlist?.url == game.romUrl else { return nil }
        return playlist
    }

    func selectCore(for game: Game, preferredDisc: String?) {
#if !SIMULATOR
        playlist = PS2Playlist(game: game, preferredDisc: preferredDisc)
        core = Self.backend(armsx2: game.isARMSX2Core)
        core.dataDirectory = game.ps2DataDirectory
#endif
    }

    /// The core applies pause on its CPU thread a frame later. UI reads this flag, which updates in the same call.
    private var paused = false
    
    /// Render target for the selected PS2 core. PlayViewController pins it to the skin's game view.
    func makeGameView() -> UIView {
#if !SIMULATOR
        // if core is ARMSX2Core { return ARMSX2MetalView(frame: .zero) }
        return PCSX2MetalView(frame: .zero)
#else
        return UIView()
#endif
    }
    
    /// Path string PCSX2 compares with the realpath of `host:`.
    /// `URL.resolvingSymlinksInPath` leaves `/var` unchanged; PCSX2 resolves that symlink to `/private/var`.
    private static func bootPath(for gameURL: URL) -> String {
        let path = gameURL.path
        guard gameURL.pathExtension.lowercased() == "elf" else { return path }
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Boots `gameURL` into `view`, which must already be laid out in a window.
    /// `onStarted` fires once the VM first runs; both callbacks run on the main queue.
    @discardableResult
    func start(withGameURL gameURL: URL,
               view: UIView,
               mute: Bool,
               speed: Float,
               jit: Bool,
               onStarted: @escaping () -> Void,
               onError: @escaping (String) -> Void) -> Bool {
#if !SIMULATOR
        self.gameURL = gameURL
        paused = false
        resetInputs()
        core.biosDirectory = R.Path.System
        core.biosFileName = R.BIOS.PS2Bios[0].fileName
        core.jitAvailable = jit
        core.fastInterpreter = true
        core.isMuted = mute
        core.speedMultiplier = speed
        var didStart = false
        let started = {
            guard !didStart else { return }
            didStart = true
            onStarted()
        }
        core.errorHandler = onError
        core.achievementEventHandler = Self.postAchievementEvent
        do {
            if gameURL.pathExtension.lowercased() == "m3u", playlist?.url != gameURL {
                onError(R.string.localizable.ps2InvalidPlaylist())
                return false
            }
            guard let image = core.imageURL(for: playlist?.current ?? gameURL) else {
                onError(R.string.localizable.ps2InvalidCue())
                return false
            }
            let path = Self.bootPath(for: image)
            /*
            if let core = core as? ARMSX2Core, let view = view as? ARMSX2MetalView {
                core.stateHandler = { if $0 == .running { started() } }
                try core.start(withGamePath: path, view: view)
                return true
            }
            */
            guard let core = core as? PCSX2Core, let view = view as? PCSX2MetalView else {
                onError(R.string.localizable.ps2ViewNotReady())
                return false
            }
            activateAudioSession()
            core.stateHandler = { if $0 == .running { started() } }
            try core.start(withGamePath: path, view: view)
            return true
        } catch {
            onError(error.localizedDescription)
            return false
        }
#else
        onError(R.string.localizable.ps2ViewNotReady())
        return false
#endif
    }
    
    override func stop() {
        paused = false
        playlist = nil
#if !SIMULATOR
        core.errorHandler = nil
        (core as? PCSX2Core)?.stateHandler = nil
        core.achievementEventHandler = nil
        // (core as? ARMSX2Core)?.stateHandler = nil
        core.stop()
#endif
    }

    /// Writes the signed-in RetroAchievements account into the selected core before the next start.
    /// The token stays in the core's memory secrets layer. Manic EMU remains the account store.
    func applyRetroAchievements(enabled: Bool, hardcore: Bool, username: String, token: String) {
#if !SIMULATOR
        core.setSettingValue(enabled ? "true" : "false", section: "Achievements", key: "Enabled")
        core.setSettingValue(hardcore ? "true" : "false", section: "Achievements", key: "ChallengeMode")
        core.setSettingValue("false", section: "Achievements", key: "Notifications")
        core.setSettingValue("false", section: "Achievements", key: "LeaderboardNotifications")
        core.setSettingValue("false", section: "Achievements", key: "SoundEffects")
        if enabled {
            core.setSettingValue(username, section: "Achievements", key: "Username")
            core.setSettingValue(token, section: "Achievements", key: "Token")
        } else {
            core.setSettingValue(nil, section: "Achievements", key: "Username")
            core.setSettingValue(nil, section: "Achievements", key: "Token")
        }
#endif
    }

    /// Live hardcore switch. The VM applies `ChallengeMode` on the CPU thread and can disable it without a reset.
    func setRetroAchievementsHardcore(_ enabled: Bool) {
#if !SIMULATOR
        core.setSettingValue(enabled ? "true" : "false", section: "Achievements", key: "ChallengeMode")
#endif
    }
    
    override func pause() {
        paused = true
#if !SIMULATOR
        core.pause()
#endif
    }
    
    override func resume() {
        paused = false
#if !SIMULATOR
        if core.isRunning { activateAudioSession() }
        core.resume()
#endif
    }

    /// PCSX2 leaves the session category to the host when it starts RemoteIO.
    private func activateAudioSession() {
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            if Settings.defalut.respectSilentMode {
                try session.setCategory(.ambient, mode: .default)
            } else {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            }
            try session.setActive(true)
        } catch {
            Log.error("[PS2] Failed to activate audio session: \(error)")
        }
#endif
    }
    
    var isPaused: Bool {
        return paused
    }
    
    func reset() {
#if !SIMULATOR
        core.reset()
#endif
    }
    
    func updateAnalogMode() {
#if !SIMULATOR
        let core = self.core
        core.setButton(.analog, pressed: true, port: 0)
        DispatchQueue.main.asyncAfter(delay: 0.1, execute: {
            core.setButton(.analog, pressed: false, port: 0)
        })
#endif
    }
    
    /// Writes a save state off the main thread; PCSX2 blocks until the file is on disk. `completion` runs on the main queue.
    func saveState(to url: URL, completion: @escaping (Bool) -> Void) {
#if !SIMULATOR
        let core = self.core
        DispatchQueue.global(qos: .userInitiated).async {
            let success = core.saveState(toPath: url.path)
            DispatchQueue.main.async { completion(success) }
        }
#else
        completion(false)
#endif
    }
    
    func loadState(from url: URL, game: Game, discName: String?, completion: @escaping (Bool) -> Void) {
        guard let playlist = playlist(for: game), let discName else {
            loadState(from: url, completion: completion)
            return
        }
        guard let index = playlist.discs.firstIndex(where: { $0.lastPathComponent == discName }) else {
            completion(false)
            return
        }
        // The VM expects the saved disc to be mounted before restoring the CDVD state.
        playlist.change(to: index, game: game) { success in
            guard success else { completion(false); return }
            self.loadState(from: url, completion: completion)
        }
    }

    /// Restores a save state off the main thread. `completion` runs on the main queue.
    private func loadState(from url: URL, completion: @escaping (Bool) -> Void) {
#if !SIMULATOR
        let core = self.core
        DispatchQueue.global(qos: .userInitiated).async {
            let success = core.loadState(fromPath: url.path)
            DispatchQueue.main.async { completion(success) }
        }
#else
        completion(false)
#endif
    }
    
    func setMute(_ mute: Bool) {
#if !SIMULATOR
        core.isMuted = mute
#endif
    }
    
    func setSpeed(_ speed: Float) {
#if !SIMULATOR
        core.speedMultiplier = speed
#endif
    }
    
    override func resetInputs() {
        for port in 0..<Self.portCount {
            leftThumbstickPositions[port] = .zero
            rightThumbstickPositions[port] = .zero
#if !SIMULATOR
            core.setLeftStickX(0, y: 0, port: port)
            core.setRightStickX(0, y: 0, port: port)
            for button in PS2GameInput.allCases.compactMap({ gameInputToCoreInput(gameInput: $0) }) {
                core.setButton(button, pressed: false, port: port)
            }
#endif
        }
    }
    
    override func activateInput(_ input: Int, value: Double, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        // Stick axes: up and right are positive.
        if input == PS2GameInput.leftThumbstickUp || input == PS2GameInput.leftThumbstickDown {
            leftThumbstickPositions[playerIndex].y = input == PS2GameInput.leftThumbstickUp ? value : -value
            updateLeftStick(port: playerIndex)
        } else if input == PS2GameInput.leftThumbstickLeft || input == PS2GameInput.leftThumbstickRight {
            leftThumbstickPositions[playerIndex].x = input == PS2GameInput.leftThumbstickRight ? value : -value
            updateLeftStick(port: playerIndex)
        } else if input == PS2GameInput.rightThumbstickUp || input == PS2GameInput.rightThumbstickDown {
            rightThumbstickPositions[playerIndex].y = input == PS2GameInput.rightThumbstickUp ? value : -value
            updateRightStick(port: playerIndex)
        } else if input == PS2GameInput.rightThumbstickLeft || input == PS2GameInput.rightThumbstickRight {
            rightThumbstickPositions[playerIndex].x = input == PS2GameInput.rightThumbstickRight ? value : -value
            updateRightStick(port: playerIndex)
        } else {
#if !SIMULATOR
            if let gameInput = PS2GameInput(rawValue: input),
               let button = gameInputToCoreInput(gameInput: gameInput) {
#if DEBUG
                Log.debug("🎮 \(objectInfo(self)) pressed: \(gameInput)")
#endif
                core.setButton(button, pressed: true, port: playerIndex)
            }
#endif
        }
    }
    
    override func deactivateInput(_ input: Int, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        if input == PS2GameInput.leftThumbstickUp || input == PS2GameInput.leftThumbstickDown {
            leftThumbstickPositions[playerIndex].y = 0
            updateLeftStick(port: playerIndex)
        } else if input == PS2GameInput.leftThumbstickLeft || input == PS2GameInput.leftThumbstickRight {
            leftThumbstickPositions[playerIndex].x = 0
            updateLeftStick(port: playerIndex)
        } else if input == PS2GameInput.rightThumbstickUp || input == PS2GameInput.rightThumbstickDown {
            rightThumbstickPositions[playerIndex].y = 0
            updateRightStick(port: playerIndex)
        } else if input == PS2GameInput.rightThumbstickLeft || input == PS2GameInput.rightThumbstickRight {
            rightThumbstickPositions[playerIndex].x = 0
            updateRightStick(port: playerIndex)
        } else {
#if !SIMULATOR
            if let gameInput = PS2GameInput(rawValue: input),
               let button = gameInputToCoreInput(gameInput: gameInput) {
                core.setButton(button, pressed: false, port: playerIndex)
            }
#endif
        }
    }
    
    private func updateLeftStick(port: Int) {
#if !SIMULATOR
        let position = leftThumbstickPositions[port]
        core.setLeftStickX(Float(position.x), y: Float(position.y), port: port)
#endif
    }
    
    private func updateRightStick(port: Int) {
#if !SIMULATOR
        let position = rightThumbstickPositions[port]
        core.setRightStickX(Float(position.x), y: Float(position.y), port: port)
#endif
    }
    
#if !SIMULATOR
    /// Skin buttons follow the libretro RetroPad layout: A = Circle, B = Cross, X = Triangle, Y = Square.
    func gameInputToCoreInput(gameInput: PS2GameInput) -> PCSX2Button? {
        switch gameInput {
        case .a: return .circle
        case .b: return .cross
        case .x: return .triangle
        case .y: return .square
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .l1: return .L1
        case .l2: return .L2
        case .l3: return .L3
        case .r1: return .R1
        case .r2: return .R2
        case .r3: return .R3
        case .start: return .start
        case .select: return .select
        default: return nil
        }
    }

#if os(iOS)
    /// Use the VM's live client when the list belongs to the running disc.
    func achievementSnapshot(for game: Game) -> CheevosGame? {
        /*
        guard game.isARMSX2Core, gameURL?.path == game.romUrl.path,
              let snapshot = (core as? ARMSX2Core)?.achievementSnapshot() else { return nil }
        let info = CheevosGame()
        info._id = Self.intValue(snapshot, "id")
        info.console_id = Self.intValue(snapshot, "console")
        info._hash = snapshot["hash"] as? String
        info.title = snapshot["title"] as? String
        info.badgeName = snapshot["badgeName"] as? String
        info.badgeUrl = snapshot["badgeUrl"] as? String
        info.notSupportHardcore = Self.boolValue(snapshot, "notSupportHardcore")
        let subsets = (snapshot["subsets"] as? [[String: Any]] ?? []).enumerated().map { index, item in
            let subset = CheevosSubset()
            subset._id = Self.intValue(item, "id")
            subset.isCore = index == 0
            subset.title = item["title"] as? String
            subset.badgeName = item["badgeName"] as? String
            subset.badgeUrl = item["badgeUrl"] as? String
            subset.numAchievements = Self.intValue(item, "count")
            return subset
        }
        info.subsets = subsets
        var seen = Set<Int>()
        info.achievements = (snapshot["achievements"] as? [[String: Any]] ?? []).compactMap { item in
            guard seen.insert(Self.intValue(item, "id")).inserted else { return nil }
            let achievement = Self.achievement(from: item, kind: "list")
            let id = Self.intValue(item, "subsetId")
            let subset = id == 0 ? subsets.first : subsets.first { $0._id == id }
            achievement.subsetId = subset?._id ?? id
            achievement.subsetTitle = subset?.title
            return achievement
        }
        return info
        */
        return nil
    }
#endif

    /// Turns a PS2 achievement payload into the objects PlayViewController already observes.
    private static func postAchievementEvent(_ event: [String: Any]) {
        guard let kind = event["kind"] as? String else { return }
        let object: Any
        switch kind {
        case "unlock", "progressShow", "progressHide", "progressUpdate", "challengeShow", "challengeHide":
            object = achievement(from: event, kind: kind)
        case "summary":
            object = summary(from: event)
        case "completion":
            object = CheevosCompletion()
        case "leaderboard":
            object = leaderboard(from: event)
        case "hardcoreDisabled":
            NotificationCenter.default.post(name: R.NotificationName.TurnOffHardcore, object: nil)
            return
        case "trackerShow", "trackerHide", "trackerUpdate":
            object = tracker(from: event, kind: kind)
        case "loginFailed":
            object = R.string.localizable.achievementsLoginFail()
        case "serverError":
            object = (event["message"] as? String) ?? R.string.localizable.achievementsServerError()
        default:
            return
        }
        NotificationCenter.default.post(name: Notification.Name("RetroAchievementsNotification"), object: object)
    }

    private static func achievement(from event: [String: Any], kind: String) -> CheevosAchievement {
        let achievement = CheevosAchievement()
        achievement.title = event["title"] as? String
        achievement._description = event["description"] as? String
        achievement.badgeName = event["badgeName"] as? String
        achievement.measuredProgress = event["measuredProgress"] as? String
        achievement.measuredPercent = CGFloat(doubleValue(event, "measuredPercent"))
        achievement._id = intValue(event, "id")
        achievement.points = intValue(event, "points")
        let unlockTime = doubleValue(event, "unlockTime")
        if unlockTime > 0 {
            achievement.unlockTime = Date(timeIntervalSince1970: unlockTime)
        }
        let state = intValue(event, "state")
        achievement.state = state
        // Libretro stores the unlock state in `category` as well.
        achievement.category = state
        achievement.bucket = intValue(event, "bucket")
        achievement.unlocked = boolValue(event, "unlocked")
        achievement.hardcoreUnlocked = boolValue(event, "hardcoreUnlocked")
        achievement.softcoreUnlocked = boolValue(event, "softcoreUnlocked")
        achievement.isMissable = boolValue(event, "isMissable")
        achievement.isProgression = boolValue(event, "isProgression")
        achievement.rarity = CGFloat(doubleValue(event, "rarity"))
        achievement.rarityHardcore = CGFloat(doubleValue(event, "rarityHardcore"))
        achievement.type = intValue(event, "type")
        achievement.unlockedBadgeUrl = event["unlockedBadgeUrl"] as? String
        achievement.activeBadgeUrl = event["activeBadgeUrl"] as? String
        switch kind {
        case "progressShow", "progressUpdate":
            achievement.isProgressAchievement = true
            achievement.show = true
        case "progressHide":
            achievement.isProgressAchievement = true
            achievement.show = false
        case "challengeShow":
            achievement.isChallengeAchievement = true
            achievement.show = true
        case "challengeHide":
            achievement.isChallengeAchievement = true
            achievement.show = false
        default:
            break
        }
        return achievement
    }

    private static func summary(from event: [String: Any]) -> CheevosSummary {
        let summary = CheevosSummary()
        summary.title = event["title"] as? String
        summary.badgeUrl = event["badgeUrl"] as? String
        summary.coreAchievementsNum = intValue(event, "coreAchievementsNum")
        summary.unofficialAchievementsNum = intValue(event, "unofficialAchievementsNum")
        summary.unlockedAchievementsNum = intValue(event, "unlockedAchievementsNum")
        summary.unsupportedAchievementsNum = intValue(event, "unsupportedAchievementsNum")
        summary.corePoints = intValue(event, "corePoints")
        summary.unlockedPoints = intValue(event, "unlockedPoints")
        return summary
    }

    private static func leaderboard(from event: [String: Any]) -> CheevosLeaderboard {
        let leaderboard = CheevosLeaderboard()
        leaderboard.title = event["title"] as? String
        leaderboard._description = event["description"] as? String
        leaderboard.phase = event["phase"] as? String
        leaderboard.trackerValue = event["trackerValue"] as? String
        return leaderboard
    }

    private static func tracker(from event: [String: Any], kind: String) -> CheevosLeaderboardTracker {
        let tracker = CheevosLeaderboardTracker()
        tracker._id = intValue(event, "id")
        tracker.display = event["display"] as? String
        tracker.show = kind != "trackerHide"
        return tracker
    }

    private static func intValue(_ event: [String: Any], _ key: String) -> Int {
        if let number = event[key] as? NSNumber {
            return number.intValue
        }
        return event[key] as? Int ?? 0
    }

    private static func doubleValue(_ event: [String: Any], _ key: String) -> Double {
        if let number = event[key] as? NSNumber {
            return number.doubleValue
        }
        return event[key] as? Double ?? 0
    }

    private static func boolValue(_ event: [String: Any], _ key: String) -> Bool {
        if let number = event[key] as? NSNumber {
            return number.boolValue
        }
        return event[key] as? Bool ?? false
    }
#endif
}
