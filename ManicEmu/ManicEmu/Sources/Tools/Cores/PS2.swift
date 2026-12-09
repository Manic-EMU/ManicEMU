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


class PS2EmulatorBridge : EmulatorBridgeBase {
    static let shared = PS2EmulatorBridge()
    
    /// PCSX2 emulates two DualShock 2 ports.
    private static let portCount = 2
    
    private var leftThumbstickPositions = [CGPoint](repeating: .zero, count: PS2EmulatorBridge.portCount)
    private var rightThumbstickPositions = [CGPoint](repeating: .zero, count: PS2EmulatorBridge.portCount)
    
#if !SIMULATOR
    private let core = PCSX2Core.shared
#endif
    /// The core applies pause on its CPU thread a frame later. UI reads this flag, which updates in the same call.
    private var paused = false
    
    /// Render target for PCSX2. PlayViewController pins it to the skin's game view.
    func makeGameView() -> UIView {
#if !SIMULATOR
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
        guard let metalView = view as? PCSX2MetalView else {
            onError(R.string.localizable.ps2ViewNotReady())
            return false
        }
        self.gameURL = gameURL
        paused = false
        resetInputs()
        core.dataDirectory = R.Path.PCSX2
        core.biosDirectory = R.Path.System
        core.biosFileName = R.BIOS.PS2Bios[0].fileName
        // JIT memory only speeds up the VIF unpack and software rasterizer; the EE/VU run on the fast interpreter.
        core.jitAvailable = jit
        core.fastInterpreter = true
        core.isMuted = mute
        core.speedMultiplier = speed
        core.achievementEventHandler = { event in
            Self.postAchievementEvent(event)
        }
        var didStart = false
        core.stateHandler = { state in
            guard state == .running, !didStart else { return }
            didStart = true
            onStarted()
        }
        core.errorHandler = { message in
            onError(message)
        }
        do {
            try core.start(withGamePath: Self.bootPath(for: gameURL), view: metalView)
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
#if !SIMULATOR
        core.errorHandler = nil
        core.stateHandler = nil
        core.achievementEventHandler = nil
        core.stop()
#endif
    }

    /// Writes the signed-in RetroAchievements account into PCSX2 before the next start.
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

    /// Live hardcore switch. PCSX2 applies `ChallengeMode` on the CPU thread and can disable it without a reset.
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
        core.resume()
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
        core.setButton(.analog, pressed: true, port: 0)
        DispatchQueue.main.asyncAfter(delay: 0.1, execute: {
            self.core.setButton(.analog, pressed: false, port: 0)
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
    
    /// Restores a save state off the main thread. `completion` runs on the main queue.
    func loadState(from url: URL, completion: @escaping (Bool) -> Void) {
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

    /// Turns a PCSX2 achievement payload into the objects PlayViewController already observes.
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
        case "serverError":
            object = (event["message"] as? String) ?? "RetroAchievements Server Error"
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
