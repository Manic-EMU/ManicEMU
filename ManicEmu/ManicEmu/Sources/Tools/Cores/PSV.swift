//
//  PSV.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/29.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import AVFoundation
import UIKit
import ZIPFoundation
#if !SIMULATOR
import vita3K
#endif

extension GameType
{
    static let psv = GameType("public.aoshuang.game.psv")
}

@objc enum PSVGameInput: Int, Input, CaseIterable {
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
        return .game(.psv)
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

struct PSV: DeltaCoreProtocol {
    static let core = PSV()
    
    var name: String { "PSV" }
    var identifier: String { "com.aoshuang.PSVCore" }
    var version: String? { "1.0.0" }
    
    var gameType: GameType { GameType.psv }
    var gameInputType: Input.Type { PSVGameInput.self }
    var allInputs: [Input] { PSVGameInput.allCases }
    var gameSaveFileExtension: String { "srm" }
    
    
    let videoFormat = VideoFormat(format: .bitmap(.bgra8), dimensions: CGSize(width: 960, height: 544))
    
    var supportedCheatFormats: Set<CheatFormat> {
        return []
    }
    
    var emulatorBridge: EmulatorBridging { PSVEmulatorBridge.shared }
    
    private init() {}
}


#if !SIMULATOR
/// Forwards touches on the game picture. `rearTouchEnabled` sends them to the rear touchpad.
final class PSVMetalView: Vita3KMetalView {
    private var fingerIDs: [ObjectIdentifier: UInt] = [:]
    private var nextFingerID: UInt = 1
    
    override init(frame: CGRect) {
        super.init(frame: frame)
#if !os(tvOS)
        isMultipleTouchEnabled = true
#endif
        isUserInteractionEnabled = true
        backgroundColor = .black
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
#if !os(tvOS)
        isMultipleTouchEnabled = true
#endif
        isUserInteractionEnabled = true
        backgroundColor = .black
    }
    
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: .began)
    }
    
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: .moved)
    }
    
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: .ended)
    }
    
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: .cancelled)
    }
    
    private func send(_ touches: Set<UITouch>, phase: Vita3KTouchPhase) {
        for touch in touches {
            let key = ObjectIdentifier(touch)
            let identifier: UInt
            switch phase {
            case .began:
                identifier = nextFingerID
                nextFingerID &+= 1
                if nextFingerID == 0 { nextFingerID = 1 }
                fingerIDs[key] = identifier
            case .ended, .cancelled:
                identifier = fingerIDs[key] ?? 0
                fingerIDs[key] = nil
            default:
                identifier = fingerIDs[key] ?? 0
            }
            Vita3KCore.shared.touch(with: phase,
                                    identifier: identifier,
                                    point: touch.location(in: self),
                                    in: self,
                                    rear: PSVEmulatorBridge.shared.rearTouchEnabled)
        }
    }
}
#endif

/// One game's trophies, summed across its trophy sets. Host code stays off the Vita core types.
struct PSVTrophyList {
    struct Trophy {
        /// 1 platinum, 2 gold, 3 silver, 4 bronze.
        let grade: Int
        let name: String
        let detail: String
        let unlocked: Bool
        let icon: UIImage?
    }
    
    let total: Int
    let unlocked: Int
    let platinum: Int
    let gold: Int
    let silver: Int
    let bronze: Int
    let trophies: [Trophy]
    
    static let empty = PSVTrophyList(total: 0, unlocked: 0, platinum: 0, gold: 0, silver: 0, bronze: 0, trophies: [])
}

/// A title reported after a package install. Host code stays off the Vita core types.
struct PSVInstalledApp {
    let titleID: String
    let title: String
    let iconPath: String?
}

class PSVEmulatorBridge : EmulatorBridgeBase {
    static let shared = PSVEmulatorBridge()
    
    /// When true, game-picture touches go to the rear touchpad. Default is the front screen.
    var rearTouchEnabled = false
    
    /// One stick vector per controller player index (0...3). Vita3K exposes a single stick pair, so only port 0 is forwarded.
    private static let portCount = 4
    private var leftThumbstickPositions = [CGPoint](repeating: .zero, count: PSVEmulatorBridge.portCount)
    private var rightThumbstickPositions = [CGPoint](repeating: .zero, count: PSVEmulatorBridge.portCount)
    /// Host gain kept while muted. `core.volume` is forced to 0 for that time.
    private var listeningVolume: Float = 1
    private var textInputDismiss: (() -> Void)?
    private var textInputVisible = false
    
#if !SIMULATOR
    private let core = Vita3KCore.shared
#endif
    
    /// Creates the Vita file-system root before any firmware or install call.
    static func prepare() {
#if !SIMULATOR
        let path = R.Path.Vita3K
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        Vita3KCore.shared.dataDirectory = path
#endif
    }
    
    static var firmwareInstalled: Bool {
#if !SIMULATOR
        prepare()
        return Vita3KCore.shared.firmwareInstalled
#else
        return false
#endif
    }
    
    static var fontPackageInstalled: Bool {
#if !SIMULATOR
        prepare()
        return Vita3KCore.shared.fontPackageInstalled
#else
        return false
#endif
    }
    
    /// Installs every `.pup`. File names are not checked; the core reports which partitions landed.
    static func installFirmware(at urls: [URL]) -> [String] {
#if !SIMULATOR
        prepare()
        var errors: [String] = []
        for url in urls where url.pathExtension.lowercased() == "pup" {
            do {
                _ = try Vita3KCore.shared.installFile(atPath: url.path, zRIF: nil, progress: nil)
                for partition in PSVTitle.firmware {
                    FilesSyncManager.shared.noteLocalChange(at: PSVTitle.directory(partition))
                }
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        return errors
#else
        return []
#endif
    }
    
    /// Trophy sets written for this game. Empty until the game has been started once.
    static func trophies(for titleID: String) -> PSVTrophyList {
#if !SIMULATOR
        prepare()
        let sets = Vita3KCore.shared.trophyCollections(forTitleID: titleID)
        var trophies = [PSVTrophyList.Trophy]()
        trophies.reserveCapacity(sets.reduce(0) { $0 + $1.trophies.count })
        for set in sets {
            for trophy in set.trophies {
                trophies.append(PSVTrophyList.Trophy(grade: trophy.grade.rawValue,
                                                     name: trophy.name,
                                                     detail: trophy.detail,
                                                     unlocked: trophy.isUnlocked,
                                                     icon: trophy.icon.flatMap { UIImage(data: $0) }))
            }
        }
        return PSVTrophyList(total: sets.reduce(0) { $0 + $1.totalCount },
                             unlocked: sets.reduce(0) { $0 + $1.unlockedCount },
                             platinum: sets.reduce(0) { $0 + $1.platinumUnlockedCount },
                             gold: sets.reduce(0) { $0 + $1.goldUnlockedCount },
                             silver: sets.reduce(0) { $0 + $1.silverUnlockedCount },
                             bronze: sets.reduce(0) { $0 + $1.bronzeUnlockedCount },
                             trophies: trophies)
#else
        return .empty
#endif
    }
    
    static let installationLock = NSRecursiveLock()

    static func deleteApps(_ titleIDs: [String]) -> Bool {
#if !SIMULATOR
        prepare()
        installationLock.lock()
        defer { installationLock.unlock() }
        let core = Vita3KCore.shared
        guard core.state == .stopped else { return false }
        core.refreshInstalledApps()
        for titleID in Set(titleIDs) where !titleID.isEmpty {
            if !core.deleteApp(withTitleID: titleID),
               FileManager.default.fileExists(atPath: vitaRoot.appendingPathComponent("ux0/app/").appendingPathComponent(titleID).path) {
                return false
            }
        }
#endif
        return true
    }
    
    /// A .pkg that already has a license, or is a theme and does not need one.
    static func packageHasLicense(at url: URL) -> Bool {
#if !SIMULATOR
        prepare()
        return Vita3KCore.shared.packageHasLicense(atPath: url.path)
#else
        return true
#endif
    }
    
    /// Copies a work.bin or .rif into the Vita license folder. Call off the main thread.
    static func installLicense(at url: URL) throws {
#if !SIMULATOR
        prepare()
        try Vita3KCore.shared.installLicense(atPath: url.path)
#endif
    }
    
    /// Installs a package or a staged Vita content folder.
    static func installFile(at url: URL, zrif: String?) throws -> [PSVInstalledApp] {
#if !SIMULATOR
        prepare()
        installationLock.lock()
        defer { installationLock.unlock() }
        let apps = try Vita3KCore.shared.installFile(atPath: url.path, zRIF: zrif, progress: nil)
        return apps.map { PSVInstalledApp(titleID: $0.titleID, title: $0.title, iconPath: $0.iconPath) }
#else
        return []
#endif
    }
    
    func makeGameView() -> UIView {
#if !SIMULATOR
        return PSVMetalView(frame: .zero)
#else
        return UIView()
#endif
    }
    
    /// Boots an installed title. `view` must already be in a window. Callbacks run on the main queue.
    @discardableResult
    func start(titleID: String,
               view: UIView,
               mute: Bool,
               jit: Bool,
               simulatePSNSignIn: Bool,
               onStarted: @escaping () -> Void,
               onError: @escaping (String) -> Void) -> Bool {
#if !SIMULATOR
        guard Self.installationLock.try() else {
            onError(FolderROM.Failure.busy.localizedDescription)
            return false
        }
        defer { Self.installationLock.unlock() }
        guard let metalView = view as? Vita3KMetalView else {
            onError(R.string.localizable.psvViewNotReady())
            return false
        }
#if DEBUG
        core.enableLog = true
#else
        core.enableLog = false
#endif
        Self.prepare()
        core.refreshInstalledApps()
        Self.applyRuntimeSettings()
        // Vita3K persists this integer globally, so reset it even for games with no override.
        _ = core.setSettingValue(simulatePSNSignIn ? "1" : "0", forKey: "psn-signed-in")
        resetInputs()
        core.cpuBackend = jit ? .JIT : .interpreter
        listeningVolume = Self.outputVolume()
        core.isMuted = mute
        core.volume = mute ? 0 : listeningVolume
        core.imeHandler = { [weak self] active in
            guard let self else { return }
            if active {
                self.presentGameTextInput()
            } else {
                self.dismissGameTextInput()
            }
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
            try core.start(withTitleID: titleID, view: metalView)
            return true
        } catch {
            core.imeHandler = nil
            onError(error.localizedDescription)
            return false
        }
#else
        onError(R.string.localizable.psvViewNotReady())
        return false
#endif
    }
    
    override func stop() {
        dismissGameTextInput()
#if !SIMULATOR
        core.imeHandler = nil
        core.errorHandler = nil
        core.stateHandler = nil
        core.stop()
#endif
        resetInputs()
    }
    
    override func pause() {
#if !SIMULATOR
        core.pause()
#endif
    }
    
    override func resume() {
#if !SIMULATOR
        core.resume()
#endif
    }
    
    var isPaused: Bool {
#if !SIMULATOR
        return core.isPaused
#else
        return false
#endif
    }
    
    func setMute(_ mute: Bool) {
#if !SIMULATOR
        if mute {
            if core.volume > 0 {
                listeningVolume = core.volume
            }
            core.volume = 0
        } else {
            if listeningVolume <= 0 {
                listeningVolume = Self.outputVolume()
            }
            core.volume = listeningVolume
        }
        core.isMuted = mute
#endif
    }
    
    /// The Vita core blocks the guest until `imeSubmit` or `imeCancel`.
    private func presentGameTextInput() {
        guard !textInputVisible else { return }
        textInputVisible = true
        LimitedTextInputView.show(title: R.string.localizable.psvTextInputTitle(),
                                  detail: R.string.localizable.psvTextInputDetail(),
                                  limitedType: .normal(maxTextSize: 1024, emptyEnable: true),
                                  confirmAction: { [weak self] result in
            guard let self else { return }
            self.textInputVisible = false
            self.textInputDismiss = nil
            let text = result as? String ?? ""
#if !SIMULATOR
            guard self.core.isIMEActive else { return }
            self.core.imeInsertText(text)
            self.core.imeSubmit()
#endif
        }, cancelAction: { [weak self] in
            guard let self else { return }
            self.textInputVisible = false
            self.textInputDismiss = nil
#if !SIMULATOR
            guard self.core.isIMEActive else { return }
            self.core.imeCancel()
#endif
        }, externalDismiss: { [weak self] dismiss in
            guard let self, self.textInputVisible else {
                // The alert is pushed after this callback. Pop on the next turn so it does not stay up.
                DispatchQueue.main.async { dismiss() }
                return
            }
            self.textInputDismiss = dismiss
        })
    }
    
    private func dismissGameTextInput() {
        textInputVisible = false
        let dismiss = textInputDismiss
        textInputDismiss = nil
        dismiss?()
    }
    
    override func activateInput(_ input: Int, value: Double, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        if input == PSVGameInput.leftThumbstickUp.rawValue || input == PSVGameInput.leftThumbstickDown.rawValue {
            leftThumbstickPositions[playerIndex].y = input == PSVGameInput.leftThumbstickUp.rawValue ? value : -value
            updateLeftStick(port: playerIndex)
        } else if input == PSVGameInput.leftThumbstickLeft.rawValue || input == PSVGameInput.leftThumbstickRight.rawValue {
            leftThumbstickPositions[playerIndex].x = input == PSVGameInput.leftThumbstickRight.rawValue ? value : -value
            updateLeftStick(port: playerIndex)
        } else if input == PSVGameInput.rightThumbstickUp.rawValue || input == PSVGameInput.rightThumbstickDown.rawValue {
            rightThumbstickPositions[playerIndex].y = input == PSVGameInput.rightThumbstickUp.rawValue ? value : -value
            updateRightStick(port: playerIndex)
        } else if input == PSVGameInput.rightThumbstickLeft.rawValue || input == PSVGameInput.rightThumbstickRight.rawValue {
            rightThumbstickPositions[playerIndex].x = input == PSVGameInput.rightThumbstickRight.rawValue ? value : -value
            updateRightStick(port: playerIndex)
        } else if playerIndex == 0, let gameInput = PSVGameInput(rawValue: input) {
            setCoreButton(gameInput, pressed: true)
        }
    }
    
    override func deactivateInput(_ input: Int, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        if input == PSVGameInput.leftThumbstickUp.rawValue || input == PSVGameInput.leftThumbstickDown.rawValue {
            leftThumbstickPositions[playerIndex].y = 0
            updateLeftStick(port: playerIndex)
        } else if input == PSVGameInput.leftThumbstickLeft.rawValue || input == PSVGameInput.leftThumbstickRight.rawValue {
            leftThumbstickPositions[playerIndex].x = 0
            updateLeftStick(port: playerIndex)
        } else if input == PSVGameInput.rightThumbstickUp.rawValue || input == PSVGameInput.rightThumbstickDown.rawValue {
            rightThumbstickPositions[playerIndex].y = 0
            updateRightStick(port: playerIndex)
        } else if input == PSVGameInput.rightThumbstickLeft.rawValue || input == PSVGameInput.rightThumbstickRight.rawValue {
            rightThumbstickPositions[playerIndex].x = 0
            updateRightStick(port: playerIndex)
        } else if playerIndex == 0, let gameInput = PSVGameInput(rawValue: input) {
            setCoreButton(gameInput, pressed: false)
        }
    }
    
    private func updateLeftStick(port: Int) {
        guard port == 0 else { return }
#if !SIMULATOR
        let position = leftThumbstickPositions[port]
        core.setLeftStickX(Float(position.x), y: Float(position.y))
#endif
    }
    
    private func updateRightStick(port: Int) {
        guard port == 0 else { return }
#if !SIMULATOR
        let position = rightThumbstickPositions[port]
        core.setRightStickX(Float(position.x), y: Float(position.y))
#endif
    }
    
    override func resetInputs() {
        for port in 0..<Self.portCount {
            leftThumbstickPositions[port] = .zero
            rightThumbstickPositions[port] = .zero
        }
        updateLeftStick(port: 0)
        updateRightStick(port: 0)
    }
    
    /// Skin buttons follow the libretro RetroPad layout: A = Circle, B = Cross, X = Triangle, Y = Square.
    private func setCoreButton(_ gameInput: PSVGameInput, pressed: Bool) {
#if !SIMULATOR
        let button: Vita3KButton?
        switch gameInput {
        case .a: button = .circle
        case .b: button = .cross
        case .x: button = .triangle
        case .y: button = .square
        case .up: button = .up
        case .down: button = .down
        case .left: button = .left
        case .right: button = .right
        case .l1: button = .L1
        case .l2: button = .L2
        case .l3: button = .L3
        case .r1: button = .R1
        case .r2: button = .R2
        case .r3: button = .R3
        case .start: button = .start
        case .select: button = .select
        default: button = nil
        }
        if let button {
            core.setButton(button, pressed: pressed)
        }
#endif
    }
}

// MARK: - Patches, cheats, mods, saves and shared settings

struct PSVCommunityUpdate {
    let patches: Int
    let games: Int
    let cheatFiles: Int
}

struct PSVPatchItem {
    let key: String
    let name: String
    let note: String
    let appVersion: String
    /// False when the installed game version does not match the patch.
    let versionMatches: Bool
    let enabled: Bool
}

struct PSVCheatItem {
    let key: String
    let name: String
    let enabled: Bool
}

enum PSVContentError: Error {
    case downloadFailed
    case invalidPackage
    case noSave
    case encryptedSave
    case wrongSave
    case io
}

extension PSVEmulatorBridge {
    private static let patchZipURLs = [
        URL(string: "https://codeload.github.com/Vita3K/vita3k-patches/zip/refs/heads/main")!,
        URL(string: "https://github.com/Vita3K/vita3k-patches/archive/refs/heads/main.zip")!
    ]
    private static let fastCPUKey = "psv.fastCPU"
    private static let keepCoolKey = "psv.keepCool"
    private static let nativeTexturesKey = "psv.nativePVRTC"
    
    static var storageRoot: URL { URL(fileURLWithPath: R.Path.Vita3K, isDirectory: true) }
    static var patchDirectory: URL { storageRoot.appendingPathComponent("patch", isDirectory: true) }
    static var vitaRoot: URL { storageRoot.appendingPathComponent("vita", isDirectory: true) }
    
    /// Persists the settings the framework does not write into config.yml, then pushes them to the core.
    static func applyRuntimeSettings() {
        let fast = storedBool(fastCPUKey, default: false)
        let cool = storedBool(keepCoolKey, default: true)
        let native = storedBool(nativeTexturesKey, default: true)
        UserDefaults.standard.set(fast, forKey: fastCPUKey)
        UserDefaults.standard.set(cool, forKey: keepCoolKey)
        UserDefaults.standard.set(native, forKey: nativeTexturesKey)
#if !SIMULATOR
        prepare()
        let core = Vita3KCore.shared
        core.fastCPU = fast
        core.keepCool = cool
        _ = core.setSettingValue(native ? "true" : "false", forKey: "native-pvrtc")
#endif
    }
    
    /// `audio-volume` is 0...100. The core's host gain is 0...1.
    static func outputVolume() -> Float {
        let raw = setting("audio-volume", default: "100")
        guard let percent = Float(raw) else { return 1 }
        return min(max(percent / 100, 0), 1)
    }
    
    static func setting(_ key: String, default defaultValue: String) -> String {
        switch key {
        case "fast-cpu":
            return storedBool(fastCPUKey, default: false) ? "true" : "false"
        case "keep-cool":
            return storedBool(keepCoolKey, default: true) ? "true" : "false"
        case "native-pvrtc":
            return storedBool(nativeTexturesKey, default: true) ? "true" : "false"
        default:
            break
        }
#if !SIMULATOR
        prepare()
        if let value = Vita3KCore.shared.settingValue(forKey: key), !value.isEmpty {
            return value
        }
#endif
        return defaultValue
    }
    
    static func setSetting(_ key: String, _ value: String) {
        switch key {
        case "fast-cpu":
            UserDefaults.standard.set(boolValue(value), forKey: fastCPUKey)
        case "keep-cool":
            UserDefaults.standard.set(boolValue(value), forKey: keepCoolKey)
        case "native-pvrtc":
            UserDefaults.standard.set(boolValue(value), forKey: nativeTexturesKey)
        default:
            break
        }
        applyRuntimeSettings()
        guard key != "fast-cpu", key != "keep-cool", key != "native-pvrtc" else { return }
#if !SIMULATOR
        _ = Vita3KCore.shared.setSettingValue(value, forKey: key)
#endif
    }
    
    static func clearShaderCaches() {
        let shaders = storageRoot.appendingPathComponent("cache/shaders", isDirectory: true)
        try? FileManager.default.removeItem(at: shaders)
    }
    
    static func updateCommunityContent(completion: @escaping (Result<PSVCommunityUpdate, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<PSVCommunityUpdate, Error>
            do {
                result = .success(try updateCommunityContentSync())
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    
    static func patches(for titleID: String) -> [PSVPatchItem] {
        let installed = appVersion(titleID: titleID)
        let enabled = enabledPatchKeys()
        return patchEntries().filter { entry in
            entry.titleIDs.contains { $0.caseInsensitiveCompare(titleID) == .orderedSame }
        }.map { entry in
            let key = entry.key(for: titleID)
            let matches = entry.appVersion.isEmpty || installed.isEmpty || versionsEqual(entry.appVersion, installed)
            return PSVPatchItem(key: key,
                                name: entry.name.isEmpty ? entry.title : entry.name,
                                note: entry.note,
                                appVersion: entry.appVersion,
                                versionMatches: matches,
                                enabled: enabled.contains(key))
        }
    }
    
    static func patchesDownloaded() -> Bool {
        FileManager.default.fileExists(atPath: patchDirectory.appendingPathComponent("patchlist.xml").path)
    }
    
    static func setPatchEnabled(_ key: String, enabled: Bool) {
        var keys = enabledPatchKeys()
        if enabled {
            keys.insert(key)
        } else {
            keys.remove(key)
        }
        saveEnabledPatchKeys(keys)
    }
    
    static func importedPatchFiles(titleID: String) -> [URL] {
        let id = titleID.uppercased()
        guard let files = try? FileManager.default.contentsOfDirectory(at: patchDirectory, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { url in
            let name = url.lastPathComponent.uppercased()
            return name.hasSuffix(".TXT") && name.contains(id) && name != "PATCHLIST.TXT"
        }
    }
    
    @discardableResult
    static func importPatchFile(titleID: String, from url: URL) throws -> URL {
        guard url.pathExtension.lowercased() == "txt" else { throw PSVContentError.invalidPackage }
        try FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: true)
        let destination = patchDirectory.appendingPathComponent(titledName(titleID: titleID, source: url, extension: "txt"))
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: url, to: destination)
        return destination
    }
    
    static func deleteImportedPatches(titleID: String) {
        for url in importedPatchFiles(titleID: titleID) {
            try? FileManager.default.removeItem(at: url)
        }
    }
    
    static func cheats(for titleID: String) -> [PSVCheatItem] {
        let enabled = enabledCheatKeys(titleID: titleID)
        var items = [PSVCheatItem]()
        for url in cheatFiles(titleID: titleID) {
            let fileName = url.lastPathComponent
            for (index, name) in cheatNames(in: url).enumerated() {
                let key = "\(fileName)|\(index)|\(name)"
                items.append(PSVCheatItem(key: key, name: name, enabled: enabled.contains(key)))
            }
        }
        return items
    }
    
    static func setCheatEnabled(titleID: String, key: String, enabled: Bool) {
        let file = patchDirectory.appendingPathComponent("cheats_enabled.txt")
        var lines = (try? String(contentsOf: file, encoding: .utf8))?.components(separatedBy: .newlines) ?? []
        let entry = "\(titleID)\t\(key)"
        lines.removeAll { $0 == entry || $0.isEmpty }
        if enabled {
            lines.append(entry)
        }
        try? FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").appending("\n").write(to: file, atomically: true, encoding: .utf8)
    }
    
    @discardableResult
    static func importCheatFile(titleID: String, from url: URL) throws -> URL {
        guard url.pathExtension.lowercased() == "psv" else { throw PSVContentError.invalidPackage }
        let directory = patchDirectory.appendingPathComponent("cheats/imported", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(titledName(titleID: titleID, source: url, extension: "psv"))
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: url, to: destination)
        return destination
    }
    
    static func modInstalled(titleID: String) -> Bool {
        directoryHasFile(rePatchDirectory(titleID: titleID, enabled: true))
    }
    
    @discardableResult
    static func installMod(titleID: String, from url: URL) throws -> Int {
        let target = rePatchDirectory(titleID: titleID, enabled: true)
        let disabled = rePatchDirectory(titleID: titleID, enabled: false)
        if !FileManager.default.fileExists(atPath: target.path),
           FileManager.default.fileExists(atPath: disabled.path) {
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: disabled, to: target)
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw PSVContentError.invalidPackage }
        let written: Int
        if isDirectory.boolValue {
            written = try copyModFolder(url, titleID: titleID, to: target)
        } else {
            written = try copyModArchive(url, titleID: titleID, to: target)
        }
        guard written > 0 else { throw PSVContentError.invalidPackage }
        return written
    }
    
    static func deleteMod(titleID: String) {
        try? FileManager.default.removeItem(at: rePatchDirectory(titleID: titleID, enabled: true))
        try? FileManager.default.removeItem(at: rePatchDirectory(titleID: titleID, enabled: false))
    }
    
    static func savedataID(titleID: String) -> String {
        PSVTitle(id: titleID)?.savedata ?? titleID
    }
    
    static func exportSave(titleID: String) throws -> URL {
        let folder = saveDirectory(titleID: titleID)
        guard directoryHasFile(folder) else { throw PSVContentError.noSave }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("\(titleID)-save.zip")
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        guard let archive = ZIPFoundation.Archive(url: destination, accessMode: .create) else { throw PSVContentError.io }
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { throw PSVContentError.io }
        for case let file as URL in enumerator {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let relative = file.path.replacingOccurrences(of: folder.path + "/", with: "")
            guard !relative.isEmpty else { continue }
            try archive.addEntry(with: relative, fileURL: file, compressionMethod: .deflate)
        }
        return destination
    }
    
    static func importSave(titleID: String, from url: URL) throws {
        let savedata = savedataID(titleID: titleID)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("psv-save-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let source: URL
        if isDirectory.boolValue {
            source = url
        } else {
            let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
            try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
            guard let archive = ZIPFoundation.Archive(url: url, accessMode: .read) else { throw PSVContentError.invalidPackage }
            var packed: [(entry: ZIPFoundation.Entry, path: String)] = []
            for entry in archive {
                let name = normalizedSaveEntryPath(entry.path)
                guard entry.type == .file, isSafeRelativePath(name) else { continue }
                packed.append((entry, name))
            }
            let names = saveEntryPathsStrippingGluedPrivateFolder(packed.map(\.path))
            for (offset, item) in packed.enumerated() {
                let out = unpacked.appendingPathComponent(names[offset])
                try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try archive.extract(item.entry, to: out)
            }
            source = unpacked
        }
        guard let root = findSaveRoot(in: source, names: [savedata, titleID]) else { throw PSVContentError.wrongSave }
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("sce_pfs").path)
            || FileManager.default.fileExists(atPath: root.appendingPathComponent("sce_sys/sealedkey").path) {
            throw PSVContentError.encryptedSave
        }
        guard directoryHasFile(root) else { throw PSVContentError.wrongSave }
        let target = saveDirectory(titleID: titleID)
        if directoryHasFile(target) {
            let backups = storageRoot.appendingPathComponent("Save Backups", isDirectory: true)
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            try FileManager.default.copyItem(at: target, to: backups.appendingPathComponent("\(titleID) before import \(stamp)"))
        }
        let incoming = target.deletingLastPathComponent().appendingPathComponent(savedata + ".importing")
        try? FileManager.default.removeItem(at: incoming)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        if let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for child in children where !isJunkName(child.lastPathComponent) {
                try FileManager.default.copyItem(at: child, to: incoming.appendingPathComponent(child.lastPathComponent))
            }
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: incoming, to: target)
    }
    
    static func appVersion(titleID: String) -> String {
        sfoValue("APP_VER", titleID: titleID, preferPatch: true)
    }
}

private struct PSVPatchDraft {
    var titleIDs: [String] = []
    var title = ""
    var name = ""
    var note = ""
    var appVersion = ""
    var appElf = "eboot.bin"
    var nid = ""
    
    /// The core matches an enabled patch by this game's title ID, not the first ID in the list.
    func key(for titleID: String) -> String {
        let id = titleIDs.first { $0.caseInsensitiveCompare(titleID) == .orderedSame } ?? titleID
        return [id, appVersion, appElf, nid, name].joined(separator: "|")
    }
}

private extension PSVEmulatorBridge {
    static func updateCommunityContentSync() throws -> PSVCommunityUpdate {
        var data: Data?
        for url in patchZipURLs {
            data = try? downloadData(url)
            if data != nil { break }
        }
        guard let data, data.starts(with: [0x50, 0x4B]) else { throw PSVContentError.downloadFailed }
        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent("vita3k-patches-\(UUID().uuidString).zip")
        try data.write(to: zipURL)
        defer { try? FileManager.default.removeItem(at: zipURL) }
        guard let archive = ZIPFoundation.Archive(url: zipURL, accessMode: .read) else { throw PSVContentError.invalidPackage }
        
        var xml: Data?
        var cheatEntries: [ZIPFoundation.Entry] = []
        for entry in archive {
            let path = entry.path.lowercased()
            if path.hasSuffix("/patch/patchlist.xml") || path.hasSuffix("patch/patchlist.xml") {
                xml = Data()
                _ = try archive.extract(entry) { xml?.append($0) }
            } else if path.contains("/cheat/"), path.hasSuffix(".psv") {
                cheatEntries.append(entry)
            }
        }
        guard let xml, !xml.isEmpty else { throw PSVContentError.invalidPackage }
        try FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: true)
        try xml.write(to: patchDirectory.appendingPathComponent("patchlist.xml"))
        
        let cheatDirectory = patchDirectory.appendingPathComponent("cheats/vita3k-patches", isDirectory: true)
        try? FileManager.default.removeItem(at: cheatDirectory)
        try FileManager.default.createDirectory(at: cheatDirectory, withIntermediateDirectories: true)
        var cheatFiles = 0
        for entry in cheatEntries {
            let name = (entry.path as NSString).lastPathComponent
            guard !name.isEmpty else { continue }
            let out = cheatDirectory.appendingPathComponent(name)
            _ = try archive.extract(entry, to: out)
            cheatFiles += 1
        }
        let entries = patchEntries()
        let games = Set(entries.map { $0.title.isEmpty ? ($0.titleIDs.first ?? "") : $0.title }).filter { !$0.isEmpty }
        return PSVCommunityUpdate(patches: entries.count, games: games.count, cheatFiles: cheatFiles)
    }
    
    static func downloadData(_ url: URL) throws -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        var payload: Data?
        var failed = false
        URLSession.shared.dataTask(with: url) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            if error != nil || !(200..<300).contains(status) || data?.isEmpty != false {
                failed = true
            } else {
                payload = data
            }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        if failed || payload == nil { throw PSVContentError.downloadFailed }
        return payload!
    }
    
    static func patchEntries() -> [PSVPatchDraft] {
        let url = patchDirectory.appendingPathComponent("patchlist.xml")
        guard let parser = XMLParser(contentsOf: url) else { return [] }
        let delegate = PatchListParser()
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }
    
    static func enabledPatchKeys() -> Set<String> {
        let url = patchDirectory.appendingPathComponent("patch_config.xml")
        guard let parser = XMLParser(contentsOf: url) else { return [] }
        let delegate = EnabledPatchParser()
        parser.delegate = delegate
        parser.parse()
        return delegate.keys
    }
    
    static func saveEnabledPatchKeys(_ keys: Set<String>) {
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<PatchConfig>\n"
        for key in keys.sorted() {
            xml += "<Enabled Key=\"\(xmlAttribute(key))\"/>\n"
        }
        xml += "</PatchConfig>\n"
        try? FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: true)
        try? xml.write(to: patchDirectory.appendingPathComponent("patch_config.xml"), atomically: true, encoding: .utf8)
    }
    
    static func cheatFiles(titleID: String) -> [URL] {
        let root = patchDirectory.appendingPathComponent("cheats", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var files = [URL]()
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            guard url.pathExtension.lowercased() == "psv", name.hasPrefix(titleID) else { continue }
            files.append(url)
        }
        return files.sorted { $0.path < $1.path }
    }
    
    static func cheatNames(in url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) ?? String(contentsOf: url, encoding: .isoLatin1) else { return [] }
        var names = [String]()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("_V") else { continue }
            let name = line.drop { $0 != " " && $0 != "\t" }.trimmingCharacters(in: .whitespacesAndNewlines)
            names.append(name.isEmpty ? "Cheat" : name)
        }
        return names
    }
    
    static func enabledCheatKeys(titleID: String) -> Set<String> {
        let file = patchDirectory.appendingPathComponent("cheats_enabled.txt")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        var keys = Set<String>()
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            if parts.count == 2, parts[0] == titleID {
                keys.insert(parts[1])
            }
        }
        return keys
    }
    
    static func titledName(titleID: String, source: URL, extension ext: String) -> String {
        let stem = source.deletingPathExtension().lastPathComponent
        let name = stem.uppercased().hasPrefix(titleID.uppercased()) ? stem : "\(titleID)_\(stem)"
        return name + "." + ext
    }
    
    static func rePatchDirectory(titleID: String, enabled: Bool) -> URL {
        vitaRoot.appendingPathComponent("ux0/\(enabled ? "rePatch" : "rePatch-disabled")/\(titleID)", isDirectory: true)
    }
    
    static func copyModFolder(_ source: URL, titleID: String, to target: URL) throws -> Int {
        guard let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey]) else { return 0 }
        var written = 0
        for case let file as URL in enumerator {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let relative = file.path.replacingOccurrences(of: source.path + "/", with: "")
            if try writeModFile(from: file, relative: relative, titleID: titleID, to: target) {
                written += 1
            }
        }
        return written
    }
    
    static func copyModArchive(_ url: URL, titleID: String, to target: URL) throws -> Int {
        guard let archive = ZIPFoundation.Archive(url: url, accessMode: .read) else { throw PSVContentError.invalidPackage }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("psv-mod-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var written = 0
        for entry in archive where entry.type == .file {
            let extracted = staging.appendingPathComponent((entry.path as NSString).lastPathComponent)
            _ = try archive.extract(entry, to: extracted)
            if try writeModFile(from: extracted, relative: entry.path, titleID: titleID, to: target) {
                written += 1
            }
        }
        return written
    }
    
    static func writeModFile(from file: URL, relative: String, titleID: String, to target: URL) throws -> Bool {
        let name = strippedModPath(relative, titleID: titleID)
        let fileName = (name as NSString).lastPathComponent
        guard isSafeRelativePath(name), !name.hasPrefix("__MACOSX"), fileName != ".DS_Store" else { return false }
        let out = target.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: out.path) {
            try FileManager.default.removeItem(at: out)
        }
        try FileManager.default.copyItem(at: file, to: out)
        return true
    }
    
    static func strippedModPath(_ raw: String, titleID: String) -> String {
        var name = raw.replacingOccurrences(of: "\\", with: "/")
        let prefixes = ["ux0/", "rePatch/", "repatch/", "\(titleID)/"]
        var progressed = true
        while progressed {
            progressed = false
            for prefix in prefixes {
                if name.hasPrefix(prefix) {
                    name.removeFirst(prefix.count)
                    progressed = true
                } else if let range = name.range(of: "/" + prefix) {
                    name = String(name[range.upperBound...])
                    progressed = true
                }
            }
        }
        return name
    }
    
    static func saveDirectory(titleID: String) -> URL {
        vitaRoot.appendingPathComponent("ux0/user/00/savedata/\(savedataID(titleID: titleID))", isDirectory: true)
    }
    
    static func findSaveRoot(in source: URL, names: [String]) -> URL? {
        let wanted = Set(names.map { $0.lowercased() })
        var queue: [(URL, Int)] = [(source, 0)]
        var index = 0
        while index < queue.count {
            let (folder, depth) = queue[index]
            index += 1
            guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for child in children where isDirectory(child) && !isJunkName(child.lastPathComponent) {
                if wanted.contains(child.lastPathComponent.lowercased()) {
                    return child
                }
                if depth < 6 {
                    queue.append((child, depth + 1))
                }
            }
        }
        var root = source
        for _ in 0..<6 {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("sce_sys").path) {
                return root
            }
            guard let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
            let useful = children.filter { !isJunkName($0.lastPathComponent) }
            let dirs = useful.filter(isDirectory)
            if useful.contains(where: { !isDirectory($0) }) || dirs.count != 1 {
                return root
            }
            root = dirs[0]
        }
        return root
    }
    
    static func sfoValue(_ key: String, titleID: String, preferPatch: Bool) -> String {
        let names = preferPatch
            ? ["ux0/patch/\(titleID)/sce_sys/param.sfo", "ux0/app/\(titleID)/sce_sys/param.sfo"]
            : ["ux0/app/\(titleID)/sce_sys/param.sfo", "ux0/patch/\(titleID)/sce_sys/param.sfo"]
        for name in names {
            if let value = sfoValue(key, in: vitaRoot.appendingPathComponent(name)), !value.isEmpty {
                return value
            }
        }
        return ""
    }
    
    static func sfoValue(_ key: String, in url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return sfoValue(key, in: data)
    }
}

extension PSVEmulatorBridge {
    static func sfoValue(_ key: String, in data: Data) -> String? {
        guard data.count >= 20 else { return nil }
        func le32(_ offset: Int) -> Int? {
            guard data.count >= offset + 4 else { return nil }
            return Int(data.subdata(in: offset..<(offset + 4)).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
        }
        func le16(_ offset: Int) -> Int? {
            guard data.count >= offset + 2 else { return nil }
            return Int(data.subdata(in: offset..<(offset + 2)).withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self)) })
        }
        guard le32(0) == 0x46535000, let keyTable = le32(8), let dataTable = le32(12), let count = le32(16),
              count <= (data.count - 20) / 16, keyTable >= 20 + count * 16, keyTable <= dataTable,
              dataTable <= data.count else { return nil }
        for entry in 0..<count {
            let base = 20 + entry * 16
            guard let keyOffset = le16(base), let length = le32(base + 4), let valueOffset = le32(base + 12) else { return nil }
            let keyStart = keyTable + keyOffset
            guard keyStart < data.count else { continue }
            let keyEnd = data[keyStart...].firstIndex(of: 0) ?? data.endIndex
            guard String(data: data[keyStart..<keyEnd], encoding: .utf8) == key else { continue }
            let valueStart = dataTable + valueOffset
            let valueEnd = min(valueStart + length, data.count)
            guard valueStart < valueEnd else { return nil }
            let raw = String(data: data[valueStart..<valueEnd], encoding: .utf8) ?? ""
            return raw.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        }
        return nil
    }
    
}

private extension PSVEmulatorBridge {
    static func versionsEqual(_ a: String, _ b: String) -> Bool {
        func parts(_ version: String) -> [Int]? {
            var values = [Int]()
            for piece in version.split(separator: ".") {
                guard let value = Int(piece) else { return nil }
                values.append(value)
            }
            while values.count > 1, values.last == 0 { values.removeLast() }
            return values
        }
        guard let left = parts(a), let right = parts(b) else { return a == b }
        return left == right
    }
    
    static func directoryHasFile(_ url: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
        for case let file as URL in enumerator {
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return true
            }
        }
        return false
    }
    
    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    
    static func isJunkName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "__macosx" || lower.hasPrefix("._") || lower == ".ds_store" || lower == "thumbs.db" || lower == "desktop.ini"
    }
    
    static func isSafeRelativePath(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("..") && !name.hasPrefix("/")
    }

    /// Some zips store `/SlotParam_0.bin`. Drop the leading slash so the entry stays inside the staging folder.
    static func normalizedSaveEntryPath(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "\\", with: "/")
        while name.hasPrefix("/") {
            name.removeFirst()
        }
        return name
    }

    /// A `private` folder is sometimes concatenated onto every file (`privateSlotParam_0.bin`). Vita3K reads `SlotParam_0.bin`.
    static func saveEntryPathsStrippingGluedPrivateFolder(_ paths: [String]) -> [String] {
        let prefix = "private"
        let glued = !paths.isEmpty && paths.allSatisfy { path in
            guard !path.contains("/"), path.hasPrefix(prefix) else { return false }
            let rest = path.dropFirst(prefix.count)
            return rest.contains(".") && !rest.hasPrefix(".")
        }
        guard glued else { return paths }
        return paths.map { String($0.dropFirst(prefix.count)) }
    }
    
    static func xmlAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }
    
    static func boolValue(_ value: String) -> Bool {
        ["true", "yes", "on", "1"].contains(value.lowercased())
    }
    
    static func storedBool(_ key: String, default defaultValue: Bool) -> Bool {
        guard UserDefaults.standard.object(forKey: key) != nil else { return defaultValue }
        return UserDefaults.standard.bool(forKey: key)
    }
}

private final class PatchListParser: NSObject, XMLParserDelegate {
    var entries: [PSVPatchDraft] = []
    private var titleIDs: [String] = []
    private var text = ""
    private var readingID = false
    private var current: PSVPatchDraft?
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        if elementName == "TitleID" {
            titleIDs = []
        } else if elementName == "ID" {
            readingID = true
        } else if elementName == "Metadata" {
            var draft = PSVPatchDraft()
            draft.titleIDs = titleIDs
            draft.title = attributeDict["Title"] ?? ""
            draft.name = attributeDict["Name"] ?? ""
            draft.note = attributeDict["Note"] ?? ""
            draft.appVersion = attributeDict["AppVer"] ?? ""
            draft.appElf = attributeDict["AppElf"] ?? "eboot.bin"
            draft.nid = attributeDict["NID"] ?? ""
            current = draft
        }
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readingID { text += string }
    }
    
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "ID" {
            let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty { titleIDs.append(id) }
            readingID = false
        } else if elementName == "Metadata", let current {
            entries.append(current)
            self.current = nil
        }
    }
}

private final class EnabledPatchParser: NSObject, XMLParserDelegate {
    var keys = Set<String>()
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "Enabled", let key = attributeDict["Key"], !key.isEmpty {
            keys.insert(key)
        }
    }
}
