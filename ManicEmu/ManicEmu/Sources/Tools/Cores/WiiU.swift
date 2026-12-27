//
//  WiiU.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/10/26.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
#if !SIMULATOR
import cemu
#if os(iOS)
import CoreMotion
#endif
#endif

extension GameType {
    static let wiiu = GameType("public.aoshuang.game.wiiu")
}

/// Digital raw values match CemuButton. Stick directions are independent analog inputs.
@objc enum WiiUGameInput: Int, Input, CaseIterable {
    case a, b, x, y, l1, r1, l2, r2, select, start, l3, r3
    case up = 16, down, left, right
    case leftThumbstickUp, leftThumbstickDown, leftThumbstickLeft, leftThumbstickRight
    case rightThumbstickUp, rightThumbstickDown, rightThumbstickLeft, rightThumbstickRight
    case flex, menu

    var type: InputType { .game(.wiiu) }

    var isContinuous: Bool {
        switch self {
        case .leftThumbstickUp, .leftThumbstickDown, .leftThumbstickLeft, .leftThumbstickRight,
             .rightThumbstickUp, .rightThumbstickDown, .rightThumbstickLeft, .rightThumbstickRight: return true
        default: return false
        }
    }
}

struct WiiU: DeltaCoreProtocol {
    static let core = WiiU()
    static let discKeysFileName = "keys.txt"

    /// The core can create a template in its working directory. Only use BIOS imports.
    static func importedFile(named name: String) -> URL? {
        for folder in [R.Path.System, R.Path.BIOS] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isReadable == true, (values.fileSize ?? 0) > 0 else { continue }
            return url
        }
        return nil
    }

    var name: String { "WiiU" }
    var identifier: String { "com.aoshuang.WiiUCore" }
    var version: String? { "1.0.0" }
    var gameType: GameType { .wiiu }
    var gameInputType: Input.Type { WiiUGameInput.self }
    var allInputs: [Input] { WiiUGameInput.allCases }
    var gameSaveFileExtension: String { "srm" }
    let videoFormat = VideoFormat(format: .bitmap(.bgra8), dimensions: CGSize(width: 640, height: 360))
    var supportedCheatFormats: Set<CheatFormat> { [] }
    var emulatorBridge: EmulatorBridging { WiiUEmulatorBridge.shared }
}

final class WiiUEmulatorBridge: EmulatorBridgeBase {
    static let shared = WiiUEmulatorBridge()
    private(set) var isPaused = false
#if !SIMULATOR
    private let core = CemuCore.shared
    private var titleIDs = [String: UInt64]()

    func titleID(for game: Game) -> UInt64 {
        if let rom = game.folderROM { return UInt64(rom.titleID, radix: 16) ?? 0 }
        if let cached = titleIDs[game.id] { return cached }
        do {
            if !core.isSetUp {
                try prepareFiles()
                try core.setup()
            }
            let id = core.titleId(forGamePath: game.romUrl.path)
            if id != 0 { titleIDs[game.id] = id }
            return id
        } catch {
            Log.debug("[Figures] Could not read Wii U title ID \(error)")
            return 0
        }
    }

    private func prepareFigures(for game: Game, config: CemuConfigWrapper) {
        let family = game.figureFamily
        config.emulateSkylanderPortal = family == .skylanders
        config.emulateInfinityBase = family == .infinity
        config.emulateDimensionsToypad = family == .dimensions
        guard let family, let device = family.cafeDevice else { return }
        for (slot, url) in game.figureFiles(for: family).sorted(by: { $0.key < $1.key }) {
            let error = CemuEmulatedUSBDevices.load(device, slot: slot, path: url.path)
            Log.debug("[Figures] Wii U slot \(slot) preload \(error ?? "OK")")
            if error != nil { UIView.makeToast(message: R.string.localizable.figureFailed()) }
        }
    }

    private var settings: WiiUCoreSettings?
    private var installedFixes = Set<String>()
    private var controllers = [CemuControllerType]()
    private var sidewaysRemote = false
    private var sticks = [[WiiUGameInput: Float]]()
#if os(iOS)
    private let motion = CMMotionManager()
#endif
#endif

    func makeView() -> UIView {
#if !SIMULATOR
        return CemuMetalView(frame: .zero)
#else
        return UIView()
#endif
    }

    func setVisible(tv: Bool, pad: Bool) {
#if !SIMULATOR
        core.setVisibleOutputsTV(tv, gamePad: pad)
#endif
    }

#if os(tvOS)
    func setGamePadTouch(_ point: CGPoint, pressed: Bool) {
#if !SIMULATOR
        core.setGamePadTouch(point, pressed: pressed)
#endif
    }
#endif

    func start(game: Game, tv: UIView, pad: UIView, onStarted: @escaping () -> Void, onError: @escaping (String) -> Void) {
#if !SIMULATOR
        let options = WiiUCoreSettings(game: game)
        let folder = game.folderROM
        let launchURL = folder.flatMap { rom in rom.part(.base).map { rom.launchURL($0) } } ?? game.romUrl
        gameURL = launchURL
        settings = options
        isPaused = false
        core.errorHandler = { title, message in onError("\(title)\n\(message)") }
        core.stateHandler = { state in
            if state == .running { onStarted() }
        }
        do {
            try prepareFiles()
            try core.setup()
            let config = CemuConfigWrapper.shared()
            configureFixes(mode: options[.fixes], mlcPath: config.mlcPath)
            config.logFlag = 0
            config.advancedPPCLogging = false
            config.consoleLanguage = ObjCCafeConsoleLanguage(rawValue: options[.language]) ?? .EN
            config.playBootSound = options[.bootSound] != 0
            config.tvChannels = ObjCAudioChannels(rawValue: options[.channels]) ?? .stereo
            config.fullscreenScaling = ObjCFullscreenScaling(rawValue: options[.scaling]) ?? .keepAspectRatio
            config.userDisplayGamma = Float(options[.gamma]) / 10
            config.overlayPosition = ObjCScreenPosition(rawValue: options[.overlay]) ?? .disabled
            config.overlayFPS = options[.fps] != 0
            config.overlayCPUMode = options[.cpuMode] != 0
            config.overlayCPUUsage = options[.cpuUsage] != 0
            config.overlayCPUPerCoreUsage = false
            config.overlayRAMUsage = options[.ram] != 0
            config.overlayVRAMUsage = false
            config.overlayDrawcalls = options[.drawCalls] != 0
            config.overlayDebug = false
            // Cemu draws notifications independently of the performance overlay.
            config.notificationPosition = options[.shaderProgress] != 0 ? .topLeft : .disabled
            config.notificationControllerProfiles = false
            config.notificationControllerBattery = false
            config.notificationFriends = false
            config.notificationShaderCompiling = options[.shaderProgress] != 0
            config.framebufferFetch = options[.fetch] != 0
            config.upscaleFilter = ObjCUpscalingFilter(rawValue: options[.upscale]) ?? .bicubic
            config.downscaleFilter = ObjCUpscalingFilter(rawValue: options[.downscale]) ?? .linear
            config.padAudioEnabled = options[.padVolume] != 0
            config.disableMotion = options[.motion] == 0
            core.jitAvailable = game.jit && !game.safeMode && LibretroCore.jitAvailable()
            core.useGameProfileCPU = options[.cpu] == -1
            let cpu = (core.useGameProfileCPU ? 1 : options[.cpu]) + (core.jitAvailable ? 3 : 0)
            core.cpuMode = CemuCPUMode(rawValue: cpu) ?? .twoCoreInterpreter
            core.asyncShaderCompile = options[.asyncShaders] != 0
            core.memoryGovernorEnabled = options[.governor] != 0
            core.bufferCacheSizeOverride = UInt64(options[.cache]) * 1024 * 1024
            core.tvView = tv as? CemuMetalView
            core.gamePadView = pad as? CemuMetalView
            core.tvView?.renderScale = CGFloat(options[.scale]) / 100
            core.gamePadView?.renderScale = CGFloat(options[.scale]) / 100
            setMute(!game.volume)
            let players = options[.players]
            sticks = Array(repeating: [:], count: players)
            let first = CemuControllerType(rawValue: options[.firstController]) ?? .gamePad
            let extra = CemuControllerType(rawValue: options[.controller]) ?? .pro
            controllers = [first] + Array(repeating: extra, count: players - 1)
            if first == .wiimote {
                // Keep the GamePad touchscreen available. Cemu supports at most seven WPADs.
                controllers = Array(controllers.prefix(7)) + [.gamePad]
            }
            if controllers.contains(.wiimote) {
                // New Super Mario Bros. U and New Super Luigi U expect a sideways remote.
                switch titleID(for: game) {
                case 0x00050000_10101C00, 0x00050000_10101D00, 0x00050000_10101E00,
                     0x00050000_10142200, 0x00050000_10142300, 0x00050000_10142400,
                     0x00050000_1014B700, 0x00050000_1014B800:
                    sidewaysRemote = true
                default:
                    sidewaysRemote = false
                }
            }
            for (port, controller) in controllers.enumerated() {
                core.connectController(atPort: port, type: controller)
            }
#if os(iOS)
            core.rumbleHandler = { port, active in
                if active, port == PlayViewController.skinControllerPlayerIndex,
                   Settings.defalut.getExtraBool(key: ExtraKey.rumble.rawValue) == true {
                    UIDevice.generateHaptic()
                }
            }
#endif
            prepareFigures(for: game, config: config)
            if let folder {
                // Register only this edition. A path launch by itself won't discover sibling packages.
                let expected = UInt64(folder.titleID, radix: 16) ?? 0
                for part in folder.parts {
                    guard expected != 0, core.titleId(forGamePath: folder.launchURL(part).path) == expected else {
                        throw FolderROM.Failure.invalid
                    }
                }
            }
            try core.start(withGamePath: launchURL.path)
            startMotion()
        } catch {
            stop()
            onError(error.localizedDescription)
        }
#else
        onError(R.string.localizable.ps2ViewNotReady())
#endif
    }

#if !SIMULATOR
    /// Refresh imported files before each launch, including retries in the same process.
    private func prepareFiles() throws {
        let root = URL(fileURLWithPath: R.Path.MeloCafe, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: root.appendingPathComponent("mlc01"), withIntermediateDirectories: true)
        for item in R.BIOS.WiiUFiles {
            guard let url = WiiU.importedFile(named: item.fileName) else { continue }
            let destination = root.appendingPathComponent(item.fileName)
            if !manager.contentsEqual(atPath: url.path, andPath: destination.path) {
                try FileManager.safeCopyItem(at: url, to: destination, shouldReplace: true)
            }
        }
        guard !core.isSetUp else { return }
        core.dataDirectory = root.path
        // Cemu scans graphic packs once. Keep bundled fixes separate from user packs.
        installedFixes.removeAll()
        let bundled = URL(fileURLWithPath: R.Path.Resource).appendingPathComponent("MeloCafe")
        let installed = root.appendingPathComponent("graphicPacks/ManicEMU")
        guard let packs = try? manager.contentsOfDirectory(at: bundled, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            Log.debug("[MeloCafe] Bundled fixes unavailable")
            return
        }
        for pack in packs where manager.fileExists(atPath: pack.appendingPathComponent("rules.txt").path) {
            let destination = installed.appendingPathComponent(pack.lastPathComponent)
            do {
                if !manager.contentsEqual(atPath: pack.path, andPath: destination.path) {
                    try FileManager.safeCopyItem(at: pack, to: destination, shouldReplace: true)
                }
                installedFixes.insert(pack.lastPathComponent)
            } catch {
                Log.debug("[MeloCafe] Skipping fix \(pack.lastPathComponent): \(error)")
            }
        }
    }

    /// Apply only the current game's policy. Cemu matches title IDs and module checksums.
    private func configureFixes(mode: Int, mlcPath: String) {
        guard let manager = GraphicPackManager.shared(), let packs = manager.allPacks() else { return }
        let prefix = "graphicPacks/ManicEMU/"
        let customPaths = Set(packs.filter { $0.enabled && !$0.normalizedPath.hasPrefix(prefix) }.compactMap(\.virtualPath))
        let mlc = mlcPath.isEmpty ? R.Path.MeloCafe.appendingPathComponent("mlc01") : mlcPath
        let content = mlc.appendingPathComponent("sys/title/0005001b/10056000/content")
        let hasMiiData = ["High", "HighLG", "Middle", "MiddleLG"].allSatisfy {
            FileManager.default.fileExists(atPath: content.appendingPathComponent("FFLRes\($0).dat"))
        }
        for pack in packs where pack.normalizedPath.hasPrefix(prefix) {
            let folder = URL(fileURLWithPath: pack.normalizedPath).deletingLastPathComponent().lastPathComponent
            let replacesMiiData = folder == "NSMBU_CrashFix" || folder == "Minecraft_CrashFix"
            let recommended = pack.defaultEnabled && !(replacesMiiData && hasMiiData)
            // Older installs may still contain fixes removed from the bundle.
            let enabled = installedFixes.contains(folder) && (mode == 2 || (mode == 1 && recommended))
                && !customPaths.contains(pack.virtualPath)
            if pack.enabled != enabled {
                manager.setSessionEnabled(enabled, forPack: pack.normalizedPath)
            }
        }
    }

    private func startMotion() {
#if os(iOS)
        guard settings?[.motion] == 1, motion.isDeviceMotionAvailable,
              let port = controllers.firstIndex(of: .gamePad) else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
            guard let self, let sample else { return }
            let gravity = sample.gravity
            let a = sample.userAcceleration
            let g = sample.rotationRate
            self.core.setMotionAccelerationX(Float(a.x + gravity.x), y: Float(a.y + gravity.y), z: Float(a.z + gravity.z),
                                             rotationRateX: Float(g.x), y: Float(g.y), z: Float(g.z),
                                             timestamp: sample.timestamp, port: port)
        }
#endif
    }
#endif

    func setMute(_ muted: Bool) {
#if !SIMULATOR
        guard let settings else { return }
        core.tvVolume = muted ? 0 : settings[.tvVolume]
        core.gamePadVolume = muted ? 0 : settings[.padVolume]
#endif
    }

    func trimMemory() {
#if !SIMULATOR
        core.requestMemoryTrim()
#endif
    }

    override func pause() {
        guard !isPaused else { return }
        isPaused = true
#if !SIMULATOR
#if os(iOS)
        motion.stopDeviceMotionUpdates()
#endif
        core.pause()
        resetInputs()
#endif
    }

    override func resume() {
        guard isPaused else { return }
        isPaused = false
#if !SIMULATOR
        core.resume()
        startMotion()
#endif
    }

    override func stop() {
        isPaused = false
#if !SIMULATOR
#if os(iOS)
        motion.stopDeviceMotionUpdates()
#endif
        core.stateHandler = nil
        core.errorHandler = nil
        core.rumbleHandler = nil
        core.stop()
        // Remove transient path registrations before another edition or a changed DLC is launched.
        if core.isSetUp { core.refreshGameList() }
        CemuEmulatedUSBDevices.endSession()
        for port in controllers.indices { core.disconnectController(atPort: port) }
        controllers.removeAll()
        sidewaysRemote = false
        sticks.removeAll()
        settings = nil
        core.tvView = nil
        core.gamePadView = nil
#endif
        gameURL = nil
    }

    override func activateInput(_ input: Int, value: Double, playerIndex: Int) {
#if !SIMULATOR
        guard sticks.indices.contains(playerIndex), let key = WiiUGameInput(rawValue: input) else { return }
        if key.isContinuous {
            sticks[playerIndex][key] = Float(value)
            let axis = sticks[playerIndex]
            core.setLeftStickX(axis[.leftThumbstickRight, default: 0] - axis[.leftThumbstickLeft, default: 0],
                               y: axis[.leftThumbstickUp, default: 0] - axis[.leftThumbstickDown, default: 0], port: playerIndex)
            core.setRightStickX(axis[.rightThumbstickRight, default: 0] - axis[.rightThumbstickLeft, default: 0],
                                y: axis[.rightThumbstickUp, default: 0] - axis[.rightThumbstickDown, default: 0], port: playerIndex)
        } else if var button = CemuButton(rawValue: input) {
            if sidewaysRemote, controllers[playerIndex] == .wiimote {
                switch key {
                case .up: button = .right
                case .down: button = .left
                case .left: button = .up
                case .right: button = .down
                default: break
                }
            }
            core.setButton(button, pressed: value > 0, port: playerIndex)
        }
#endif
    }

    override func deactivateInput(_ input: Int, playerIndex: Int) {
        activateInput(input, value: 0, playerIndex: playerIndex)
    }

    override func resetInputs() {
#if !SIMULATOR
        for port in sticks.indices {
            for input in WiiUGameInput.allCases { deactivateInput(input.rawValue, playerIndex: port) }
        }
#endif
    }
}
