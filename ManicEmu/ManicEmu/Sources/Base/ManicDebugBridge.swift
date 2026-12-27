// SPDX-License-Identifier: AGPL-3.0-or-later
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
import Foundation
#if os(watchOS)
import WatchKit
#else
import UIKit
import DeltaCore
import Darwin
#if os(iOS)
import GCDWebServer
#endif
#endif

@MainActor
final class ManicDebugBridge: NSObject {
    static let shared = ManicDebugBridge()
    // Keep the wire name visible to the binary isolation check in optimized builds.
    private static let skinOperation: StaticString = "manicDebugSkin"
    private typealias Reply = [String: Any]

    private struct Step: Decodable {
        let keys: [String: Double]
        let ms: Int
    }

    private struct Request: Decodable {
        let token: String
        let id: UUID
        let deadline: Double
        let op: String
        let session: String?
        let steps: [Step]?
        let frames: [UInt32]?
        let vision: [UInt32]?
        let checkpoint: UInt32?
        let actions: [ManicDebugUI.Step]?
        let job: String?
        let query: String?
        let inlineResult: Bool?
#if !os(watchOS)
        let skin: ManicDebugSkin.Command?
#endif
    }

#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
    private let pad = ManicChecklistPad()
    private var routingPad = false
#endif
#if !os(watchOS)
    private let skin = ManicDebugSkin()
    private var previewing: Bool { skin.presented }
#else
    private var previewing: Bool { false }
#endif
    private let ui = ManicDebugUI.shared
    private let tmp = FileManager.default.temporaryDirectory
    private var token: String?
    private var timer: Timer?
    private var seen = Set<UUID>()
    private var expires: TimeInterval = 0
    private var mailbox = false
    private var pendingReply: (id: String, isUI: Bool, until: TimeInterval, receipt: Reply)?
    private var session = UUID().uuidString
    private var sequence = UUID()
    private var sequenceState = "idle"
    private var held = [String: Double]()
    private var visionPending = false
    private var receivedAt = 0.0
    private var appliedAt = 0.0
    private var ownsPause = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

#if os(iOS)
    private var server: GCDWebServer?
#endif
#if os(watchOS)
    private weak var player: WatchPlaySession?
    private var gameID = ""
    private var system = ""
    private var snapshot: Data?
    private var checkpoint: UInt32 = 0
    private var stateResult = "idle"
    private var active: Bool { WKApplication.shared().applicationState == .active }
    private var allowed: Bool { active && player?.debugReady == true }
    private var paused: Bool { player?.debugPaused ?? true }
    private let keys = ["up", "down", "left", "right", "a", "b", "x", "y", "l", "r", "select", "start", "c"]
#else
    private weak var player: PlayViewController?
    private weak var receiver: EmulatorCore?
    private var inputs: [String: AnyInput] = [:]
    private var keys: [String] { inputs.keys.sorted() }
    private var active: Bool { UIApplication.shared.applicationState == .active }
    private var paused: Bool {
        guard let game = PlayViewController.currentGame, !game.isInvalidated else { return true }
        return player?.isPaused ?? true
    }
    private var allowed: Bool {
        guard active, let player, player.viewIfLoaded?.window != nil,
              player.presentedViewController == nil,
              let game = PlayViewController.currentGame, !game.isInvalidated,
              !LibretroNetplaySession.shared.isNetplay,
              !PlayViewController.isWFCConnect, !PlayViewController.isHardcoreMode else { return false }
#if os(iOS)
        if WalkerStore.shared.busy { return false }
#endif
        return !game.isLibretroType || LibretroCore.sharedInstance().isCoreRunning()
    }
#endif

    func start() {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["MANIC_DEBUG_SESSION"], UUID(uuidString: key) != nil, token == nil else { return }
        token = key
        expires = now + 1800
        mailbox = env["MANIC_DEBUG_TRANSPORT"] == "files"
#if os(iOS)
        if !mailbox {
            let server = GCDWebServer()
            server.addHandler(forMethod: "POST", path: "/control", request: GCDWebServerDataRequest.self) { request, complete in
                guard let request = request as? GCDWebServerDataRequest else {
                    return complete(GCDWebServerResponse(statusCode: 400))
                }
                DispatchQueue.main.async {
                    guard let data = Self.shared.receive(request.data) else {
                        return complete(GCDWebServerResponse(statusCode: 403))
                    }
                    complete(GCDWebServerDataResponse(data: data, contentType: "application/json"))
                }
            }
            do {
                try server.start(options: [GCDWebServerOption_Port: 49381,
                                           GCDWebServerOption_BindToLocalhost: true])
                self.server = server
            } catch {
                token = nil
                return
            }
        }
#else
        guard mailbox else { token = nil; return }
#endif
#if !os(watchOS)
        NotificationCenter.default.addObserver(self, selector: #selector(resigning(_:)),
                                               name: UIApplication.willResignActiveNotification, object: nil)
#endif
#if os(watchOS)
        ui.watchEnabled = true
#endif
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            DispatchQueue.main.async { Self.shared.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

#if !os(watchOS)
    @objc private func resigning(_ notification: Notification) {
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
        pad.disconnect()
#endif
        ui.cancel()
        cancel()
    }
#else
    func watchInactive() {
        guard token != nil else { return }
        ui.cancel()
        cancel()
    }
#endif

    private func tick() {
        guard token != nil else { return }
        if now >= expires { stop(); return }
        refresh()
        if (sequenceState == "running" || frameBusy) && (!allowed || paused) { cancel() }
#if !os(watchOS)
        if visionPending && ExternalInputDispatch.sink != .gameplay { cancel() }
#endif
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
        if pad.state != "disconnected" {
            pad.tick(playing: allowed && !paused && ExternalInputDispatch.sink == .gameplay)
            if !active || LibretroNetplaySession.shared.isNetplay || PlayViewController.isWFCConnect || PlayViewController.isHardcoreMode {
                pad.disconnect()
            }
        }
#endif
#if !os(watchOS)
        skin.tick()
#endif
        ui.tick(active: active)
        guard mailbox else { return }
        let output = tmp.appendingPathComponent("manic-reply.json")
        // Complete short jobs in one file exchange. Keep the run loop free during long ones.
        if let pending = pendingReply {
            let busy = pending.isUI ? ui.running : sequenceState == "running" || frameBusy
            if !busy || now >= pending.until {
                var result = pending.receipt
                if !busy {
                    result["latest"] = status()
                    if pending.isUI { result["finished"] = ui.result(pending.id) }
                }
                if let data = try? JSONSerialization.data(withJSONObject: result) {
                    try? data.write(to: output, options: .atomic)
                }
                pendingReply = nil
            }
        }
        let path = tmp.appendingPathComponent("manic-command.json")
        guard FileManager.default.fileExists(atPath: path.path),
              let size = try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 65536, let data = try? Data(contentsOf: path),
              let reply = receive(data) else { return }
        try? FileManager.default.removeItem(at: path)
        if !reply.isEmpty { try? reply.write(to: output, options: .atomic) }
    }

    private func stop() {
        pendingReply = nil
        ui.clear()
        cancel()
        if ownsPause && paused && allowed { setPause(false) }
        token = nil
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
        pad.disconnect()
#endif
        timer?.invalidate()
        timer = nil
#if os(iOS)
        let oldServer = server
        server = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { oldServer?.stop() }
#endif
#if os(watchOS)
        ui.watchEnabled = false
        snapshot = nil
#else
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        _ = control?(9, nil, 0)
#endif
    }

    private func receive(_ data: Data) -> Data? {
        guard data.count <= 65536, let token, now < expires,
              let request = try? JSONDecoder().decode(Request.self, from: data),
              request.token == token, seen.count < 10000, seen.insert(request.id).inserted else { return nil }
        let ingress = now
        refresh()
        let remaining = request.deadline - Date().timeIntervalSince1970
        var result: Reply
        if remaining < 0 || remaining > 30 {
            result = ["error": "Expired request or clock mismatch"]
        } else if request.op == "stop" {
            stop()
            result = ["stopped": true]
        } else if request.op == "status" {
            result = status()
        } else if request.op == "uiResult" {
            result = ui.result(request.job)
        } else if request.op == "uiSnapshot" {
            result = active ? ui.snapshot(query: request.query) : ["error": "Application inactive"]
        } else if request.op == "uiRun" {
            guard active, !previewing, sequenceState != "running", !frameBusy, !ownsPause, request.session == session else {
                return reject(request, "Inactive, skin preview open, paused by debugger, busy or changed game")
            }
            result = ui.run(request.actions ?? [], id: request.id.uuidString)
        } else if request.session != session {
            result = ["error": "Game session changed"]
        } else if request.op == "cancel" {
            ui.cancel()
            cancel()
            result = status()
        } else if ui.running {
            result = ["error": "UI batch running"]
        } else if request.op == Self.skinOperation.description {
#if !os(watchOS)
            guard active, player == nil, PlayViewController.currentGame == nil, !frameBusy,
                  !ownsPause, sequenceState != "running", let command = request.skin else {
                return reject(request, "Open the game library and stop gameplay before inspecting skins")
            }
            result = skin.handle(command)
#else
            result = ["error": "Skin preview unavailable"]
#endif
        } else if previewing {
            result = ["error": "Close the skin preview first"]
        } else if request.op == "manicChecklistPad" {
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
            result = handlePad(request)
#else
            result = ["error": "Unavailable"]
#endif
        } else if !allowed {
            result = ["error": "Requires an active offline game without hardcore mode or a modal"]
        } else {
            result = perform(request)
        }
        result["id"] = request.id.uuidString
        result["handlerUS"] = Int((now - ingress) * 1e6)
        if mailbox, request.inlineResult == true, result["error"] == nil,
           request.op == "uiRun" || result["accepted"] as? Bool == true {
            pendingReply = (request.id.uuidString, request.op == "uiRun", now + 2, result)
            return Data()
        }
        if mailbox, request.inlineResult == true, request.op == "uiSnapshot" || request.op == "uiResult" {
            result["latest"] = status()
        }
        return try? JSONSerialization.data(withJSONObject: result)
    }

    private func reject(_ request: Request, _ reason: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["id": request.id.uuidString, "error": reason])
    }

    private func status() -> Reply {
        var reply: Reply = ["uiRunning": ui.running, "session": session, "allowed": allowed, "paused": paused, "held": held,
                            "sequence": sequenceState, "ownsPause": ownsPause, "keys": keys]
#if MANIC_SIDE_CHECKLIST
        reply["configuration"] = "SideloadReleaseChecklist"
#elseif MANIC_CHECKLIST
        reply["configuration"] = "ReleaseChecklist"
#else
        reply["configuration"] = "Debug"
#endif
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
        reply["gamepad"] = pad.info
#endif
        reply["version"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        reply["build"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
#if os(watchOS)
        reply["game"] = gameID
        reply["system"] = system
        if player != nil { reply["backend"] = system == "gba" ? "mGBA" : "Ares" }
        reply["checkpoint"] = checkpoint
        reply["state"] = stateResult
        reply["frameControl"] = false
        reply["supportsState"] = player?.debugReady == true
        reply["analogKeys"] = [String]()
#else
        if let game = PlayViewController.currentGame, !game.isInvalidated {
            reply["game"] = game.id
            reply["system"] = game.gameType.rawValue
            reply["core"] = game.activeCoreIndex
            if game.isLibretroType { reply["backend"] = "Libretro" }
            else if game.isJGenesisCore { reply["backend"] = "JGenesis" }
            else if game.isJ2MECore { reply["backend"] = "J2ME" }
            else if game.isRuffleCore { reply["backend"] = "Ruffle" }
            else if game.isCitra3DS { reply["backend"] = "Citra" }
            else if game.isPCSX2Core { reply["backend"] = "PCSX2" }
            else if game.isPSVCore { reply["backend"] = "Vita3K" }
            else if game.isMeloCafeCore { reply["backend"] = "MeloCafe" }
            reply["inputs"] = player?.controllerView?.activatedInputs.keys.map(\.stringValue) ?? []
            reply["supportsState"] = game.supportSaveState && frameAvailable
        }
        reply["frameControl"] = frameAvailable
        reply["analogKeys"] = keys.filter { inputs[$0]?.isContinuous == true }
        if frameAvailable {
            let state = readCore()
            reply["frame"] = state[0]
            reply["operation"] = state[1]
            reply["position"] = state[2]
            reply["recorded"] = state[3]
            reply["checkpoint"] = state[4]
            reply["result"] = state[1] == 0 && state[5] == 0 ? "idle" : ["pending", "completed", "failed", "cancelled"][Int(state[5])]
            reply["mask"] = state[6]
            reply["polls"] = state[7]
            reply["generation"] = state[8]
            reply["length"] = state[9]
            reply["fps"] = fps
        }
#endif
        if visionPending && !frameBusy {
#if os(watchOS)
            reply["vision"] = player?.debugVision.result()
#else
            var values = [UInt32](repeating: 0, count: 3612)
            if control?(11, &values, 3612) == 3612 {
                let names = ["samples", "matched", "polled", "difference100", "computeUS", "inputUS",
                             "decisionUS", "width", "height", "sampleUS", "matchUS", "mask"]
                var data: Reply = [:]
                for (i, name) in names.enumerated() { data[name] = values[i] }
                data["gray"] = values.withUnsafeBytes { Data($0.dropFirst(48)).base64EncodedString() }
                data["completed"] = readCore()[5] == 1 && (values[11] == 0 || values[2] != 0)
                reply["vision"] = data
            } else {
                reply["vision"] = ["completed": false]
            }
#endif
            visionPending = false
        }
        reply["visionBusy"] = visionPending
#if !os(watchOS)
        reply["skinPreview"] = previewing
#endif
        reply["capabilities"] = [
            "skin": reply["skinPreview"] != nil,
            "vision": reply["frameControl"] as? Bool == true || reply["backend"] as? String == "Ares" || reply["backend"] as? String == "mGBA",
            "input": player != nil && !keys.isEmpty, "pause": player != nil,
            "checkpoint": reply["supportsState"] as? Bool ?? false,
            "frameInput": reply["frameControl"] as? Bool ?? false,
            "recordReplay": reply["frameControl"] as? Bool == true && reply["supportsState"] as? Bool == true,
            "ui": true
        ]
        return reply
    }

#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
    private func handlePad(_ request: Request) -> Reply {
        if request.query == "disconnect" {
            if routingPad { cancel() }
            pad.disconnect()
            return pad.info
        }
#if os(iOS)
        if request.query == "bind" {
            // Mapping pauses gameplay. Only send one button while the editor is listening.
            guard active, ControllerMappingViewController.isCapturingInput,
                  !LibretroNetplaySession.shared.isNetplay, !PlayViewController.isWFCConnect,
                  !PlayViewController.isHardcoreMode, !WalkerStore.shared.busy,
                  !frameBusy, !ownsPause, sequenceState != "running", pad.ready, pad.values.isEmpty,
                  let steps = request.steps, steps.count == 1, steps[0].keys.count == 1,
                  steps[0].keys.values.first == 1, pad.accepts(steps[0].keys) else {
                return ["error": "Select a mapping for the connected offline test pad first"]
            }
            pad.set(steps[0].keys)
            // The next paused tick releases the button, even if the editor closes.
            return pad.info
        }
#endif
        guard allowed, !paused, !frameBusy, !ownsPause, sequenceState != "running",
              ExternalInputDispatch.sink == .gameplay else { return ["error": "Offline gameplay required"] }
        if request.query == "connect" {
            pad.connect()
            return pad.info
        }
        guard pad.ready, let steps = request.steps, (1...256).contains(steps.count),
              steps.allSatisfy({ (1...10000).contains($0.ms) && pad.accepts($0.keys) }),
              steps.reduce(0, { $0 + $1.ms }) <= 60000 else { return ["error": "Check pad registration and steps"] }
        if request.query == "set", steps.count == 1 {
            pad.set(steps[0].keys)
            return pad.info
        }
        guard request.query == "sequence", pad.values.isEmpty else { return ["error": "Release held buttons first"] }
        routingPad = true
        sequence = UUID()
        sequenceState = "running"
        advance(steps, 0, .now(), sequence)
        return ["accepted": true]
    }
#endif
    private func perform(_ request: Request) -> Reply {
        if request.op == "pause" {
            guard !paused else { return ["error": "Already paused"] }
            cancel()
            setPause(true)
            return ["accepted": true]
        }
        if request.op == "resume" {
            guard ownsPause else { return ["error": "Pause belongs to the game UI"] }
            setPause(false)
            return ["accepted": true]
        }
        guard !paused, sequenceState != "running", !frameBusy else { return ["error": "Paused or busy"] }
        if request.op == "vision" {
            guard let v = request.vision, v.count == 10,
                  v[0] < 160, v[1] < 90, v[2] > 0, v[2] <= 160 - v[0],
                  v[3] > 0, v[3] <= 90 - v[1], v[4] <= 255,
                  v[6] > 0, v[6] <= 120, v[7] <= 1, v[8] > 0, v[8] <= 10,
                  v[9] > 0, v[9] <= 30 else { return ["error": "Invalid vision rule"] }
#if os(watchOS)
            guard let player, v[5] < 1 << keys.count else { return ["error": "Invalid buttons"] }
            player.debugVision.arm(v)
#else
            guard frameAvailable, let control, v[5] <= 65535,
                  ExternalInputDispatch.sink == .gameplay,
                  player?.controllerView?.activatedInputs.isEmpty != false else {
                return ["error": "Requires offline Libretro gameplay"]
            }
            var words = v
            guard control(10, &words, 10) == 0 else { return ["error": "Core busy"] }
#endif
            visionPending = true
            return ["accepted": true]
        }
        if request.op == "sequence" {
            guard let steps = request.steps, (1...256).contains(steps.count),
                  steps.allSatisfy({ step in
                      (1...10000).contains(step.ms) && step.keys.count <= 12 &&
                      step.keys.allSatisfy { keys.contains($0.key) && $0.value > 0 && $0.value <= 1 }
                  }), steps.reduce(0, { $0 + $1.ms }) <= 60000 else { return ["error": "Invalid steps"] }
#if !os(watchOS)
            guard receiver != nil, ExternalInputDispatch.sink == .gameplay,
                  player?.controllerView?.activatedInputs.isEmpty != false else {
                return ["error": "Gameplay input unavailable"]
            }
            for step in steps {
                for (key, value) in step.keys where value != 1 && inputs[key]?.isContinuous != true {
                    return ["error": "Strength requires an analog input"]
                }
            }
#else
            guard steps.allSatisfy({ $0.keys.values.allSatisfy { $0 == 1 } }) else {
                return ["error": "Watch buttons are digital"]
            }
#endif
            sequence = UUID()
            sequenceState = "running"
            receivedAt = now
            appliedAt = 0
            advance(steps, 0, .now(), sequence)
            return ["accepted": true, "dispatchUS": Int((appliedAt - receivedAt) * 1e6)]
        }
        return handleCore(request)
    }

    private func advance(_ steps: [Step], _ index: Int, _ deadline: DispatchTime, _ ticket: UUID) {
        guard ticket == sequence else { return }
#if !os(watchOS)
        guard player === PlayViewController.currentPlayViewController,
              receiver === player?.emulatorCore, ExternalInputDispatch.sink == .gameplay else { cancel(); return }
#endif
        guard allowed, !paused, now < expires else { cancel(); return }
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
        if routingPad && !pad.ready { cancel(); return }
#endif
        guard index < steps.count else {
            apply([:])
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
            routingPad = false
#endif
            sequenceState = "completed"
            return
        }
        let next = deadline + .milliseconds(steps[index].ms)
        guard next > .now() else { cancel(); return }
        apply(steps[index].keys)
        if index == 0 { appliedAt = now }
        DispatchQueue.main.asyncAfter(deadline: next) { self.advance(steps, index + 1, next, ticket) }
    }

    private func cancel() {
#if !os(watchOS)
        skin.close()
#endif
        visionPending = false
#if os(watchOS)
        if player?.debugVision.busy == true { player?.setDebugMask(0) }
        player?.debugVision.cancel()
#endif
        sequence = UUID()
        if sequenceState == "running" { sequenceState = "cancelled" }
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
        if routingPad { held.removeAll() }
        routingPad = false
        pad.tick(playing: false)
#endif
        if !held.isEmpty { apply([:]) }
#if !os(watchOS)
        if control != nil && readCore()[1] != 0 { _ = control?(1, nil, 0) }
#endif
    }

    private func setPause(_ value: Bool) {
        ownsPause = value
#if os(watchOS)
        player?.setPaused(value)
#else
        if value { PlayViewController.pauseEmulationIfNeed() }
        else { PlayViewController.resumeEmulationAndHandleAudio() }
#endif
    }

#if os(watchOS)
    private var frameBusy: Bool { stateResult == "pending" || player?.debugVision.busy == true }

    func attach(_ next: WatchPlaySession?, game: String = "", system: String = "") {
        guard token != nil else { return }
        cancel()
        session = UUID().uuidString
        sequenceState = "idle"
        player = next
        gameID = game
        self.system = system
        stateResult = "idle"
        ownsPause = false
        checkpoint = 0
        snapshot = nil
    }

    private func refresh() {
        if player == nil && !gameID.isEmpty { attach(nil) }
    }

    private func apply(_ values: [String: Double]) {
        held = values
        var mask: UInt32 = 0
        for (index, key) in keys.enumerated() where values[key] != nil { mask |= 1 << index }
        player?.setDebugMask(mask)
    }

    private func handleCore(_ request: Request) -> Reply {
        guard let player else { return ["error": "No player"] }
        if request.op == "save" {
            stateResult = "pending"
            player.captureState { [weak self] data in
                guard let self, self.token != nil, self.session == request.session else { return }
                guard let data, !data.isEmpty, data.count <= 16 * 1024 * 1024 else {
                    self.stateResult = "failed"
                    return
                }
                self.checkpoint += 1
                self.snapshot = data
                self.stateResult = "completed"
            }
        } else if request.op == "load", let snapshot, request.checkpoint == checkpoint {
            stateResult = "pending"
            player.debugRestore(snapshot) { [weak self] ok in
                guard let self, self.session == request.session else { return }
                self.stateResult = ok ? "completed" : "failed"
            }
        } else {
            return ["error": "Unsupported command or missing checkpoint"]
        }
        return ["accepted": true]
    }
#else
    // Fixed ABI shared with manic_debug_bridge.h. A missing export disables only frame commands.
    private typealias Control = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>?, UInt32) -> Int32
    private let control: Control? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "manic_debug_control") else { return nil }
        return unsafeBitCast(symbol, to: Control.self)
    }()
    private var fps = 0.0
    private var lastFrame: UInt32 = 0
    private var lastTime = 0.0
    private var identity = ""
    private var frameAvailable: Bool {
        guard let game = PlayViewController.currentGame, !game.isInvalidated else { return false }
        return control != nil && game.isLibretroType
    }
    private var frameBusy: Bool { frameAvailable && readCore()[1] != 0 }

    private func readCore() -> [UInt32] {
        var state = [UInt32](repeating: 0, count: 10)
        _ = control?(0, &state, 10)
        return state
    }

    private func refresh() {
        let current = PlayViewController.currentPlayViewController
        var key = ""
        if let game = PlayViewController.currentGame, !game.isInvalidated {
            key = "\(game.id)/\(game.activeCoreIndex)"
        }
        if player !== current || key != identity || receiver !== current?.emulatorCore {
            cancel()
            sequenceState = "idle"
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
            pad.disconnect()
#endif
            player = current
            receiver = current?.emulatorCore
            inputs.removeAll()
            if let core = receiver?.deltaCore, !key.isEmpty {
                let type = core.gameType
                for input in core.allInputs where input.intValue != nil {
                    let name = input.stringValue
                    guard !["flex", "menu", "home", "pause", "reset", "quit"].contains(name.lowercased()),
                          input.type == .game(type) else { continue }
                    inputs[name] = AnyInput(input)
                }
            }
            identity = key
            ownsPause = false
            session = UUID().uuidString
            lastTime = 0
            lastFrame = 0
            fps = 0
        }
        if frameAvailable && now - lastTime >= 0.5 {
            let frame = readCore()[0]
            if frame < lastFrame { session = UUID().uuidString }
            fps = lastTime > 0 && frame >= lastFrame ? Double(frame - lastFrame) / (now - lastTime) : 0
            lastTime = now
            lastFrame = frame
        }
    }

    private func apply(_ values: [String: Double]) {
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
        if routingPad {
            pad.set(values)
            held = values
            return
        }
#endif
        // Send game-native P1 edges through the active core, independent of HID routing.
        guard let bridge = receiver?.deltaCore.emulatorBridge else { held.removeAll(); return }
        for key in held.keys where values[key] == nil {
            if let id = inputs[key]?.intValue { bridge.deactivateInput(id, playerIndex: 0) }
        }
        for (key, value) in values where held[key] != value {
            if let id = inputs[key]?.intValue { bridge.activateInput(id, value: value, playerIndex: 0) }
        }
        held = values
    }

    private func handleCore(_ request: Request) -> Reply {
        guard frameAvailable, let control else { return ["error": "Requires Debug Libretro"] }
        guard ExternalInputDispatch.sink == .gameplay else { return ["error": "Gameplay does not have focus"] }
        let ops: [String: UInt32] = ["save": 2, "load": 3, "frames": 4, "record": 5,
                                     "replay": 6, "export": 7, "capture": 8]
        guard let op = ops[request.op] else { return ["error": "Unknown command"] }
        if [2, 3, 5, 6].contains(op), PlayViewController.currentGame?.supportSaveState != true {
            return ["error": "Save states unsupported"]
        }
        let state = readCore()
        if (op == 3 || op == 6) && (state[4] == 0 || state[4] != request.checkpoint) {
            return ["error": "Checkpoint missing or replaced"]
        }
        if op == 7 {
            var data = [UInt32](repeating: 0, count: 3600)
            let count = control(op, &data, 3600)
            guard count > 0 else { return ["error": "No recording"] }
            return ["frames": Array(data.prefix(Int(count)))]
        }
        var data: [UInt32] = (op == 2 || op == 3) ? [0] : request.frames ?? []
        guard (1...3600).contains(data.count), data.allSatisfy({ $0 <= 65535 }) else {
            return ["error": "Expected 1..3600 P1 joypad masks"]
        }
        let count = UInt32(data.count)
        guard control(op, &data, count) == 0 else { return ["error": "Core busy"] }
        return ["accepted": true, "generation": state[8] &+ 1]
    }
#endif
}
#if MANIC_CHECKLIST && (os(iOS) || os(tvOS))
import GameController

@MainActor
private final class ManicChecklistPad {
    private(set) var state = "disconnected"
    private(set) var values = [String: Double]()
    private var deadline = 0.0
    private let buttons = ["a": GCInputButtonA, "b": GCInputButtonB, "x": GCInputButtonX, "y": GCInputButtonY,
                           "leftShoulder": GCInputLeftShoulder, "rightShoulder": GCInputRightShoulder,
                           "leftTrigger": GCInputLeftTrigger, "rightTrigger": GCInputRightTrigger]
    private let axes = [("left", "right", "down", "up", GCInputDirectionPad),
                        ("leftThumbstickLeft", "leftThumbstickRight", "leftThumbstickDown", "leftThumbstickUp", GCInputLeftThumbstick),
                        ("rightThumbstickLeft", "rightThumbstickRight", "rightThumbstickDown", "rightThumbstickUp", GCInputRightThumbstick)]
#if os(iOS)
    private var virtual: AnyObject?
    private var pad: MFiGameController? {
        guard #available(iOS 17, *), let gc = (virtual as? GCVirtualController)?.controller else { return nil }
        return ExternalGameControllerManager.shared.connectedControllers.compactMap { $0 as? MFiGameController }
            .first { $0.controller === gc }
    }
#else
    private var pad: MFiGameController?
#endif

    var ready: Bool { state == "connected" && pad != nil }
    var info: [String: Any] {
        var result: [String: Any] = ["state": state, "registered": pad != nil, "values": values]
        if let pad {
            result["player"] = pad.playerIndex ?? -1
            result["snapshot"] = pad.controller.isSnapshot
            result["deadZone"] = pad.deadZone
        }
        return result
    }

    func connect() {
        guard state == "disconnected" else { return }
#if os(iOS)
        guard #available(iOS 17, *) else { state = "unsupported"; return }
        let config = GCVirtualController.Configuration()
        config.isHidden = true
        config.elements = Set(Array(buttons.values) + axes.map { $0.4 })
        let device = GCVirtualController(configuration: config)
        virtual = device
        state = "connecting"
        Task { [weak self] in
            do {
                try await device.connect()
                guard let self, self.virtual === device else { device.disconnect(); return }
                self.state = "connected"
            } catch {
                if self?.virtual === device { self?.state = "failed" }
            }
        }
#else
        pad = ExternalGameControllerManager.shared.connectRemoteGamepad(name: "ManicChecklistPad")
        state = "connected"
#endif
    }

    func accepts(_ keys: [String: Double]) -> Bool {
        keys.allSatisfy { key, value in
            (0...1).contains(value) && (buttons[key] != nil || axes.contains {
                $0.0 == key || $0.1 == key || $0.2 == key || $0.3 == key
            })
        } && axes.allSatisfy { keys[$0.0] == nil || keys[$0.1] == nil }
          && axes.allSatisfy { keys[$0.2] == nil || keys[$0.3] == nil }
    }

    func set(_ next: [String: Double]) {
        let old = values
        values = next
        deadline = ProcessInfo.processInfo.systemUptime + 15
#if os(iOS)
        guard #available(iOS 17, *), let device = virtual as? GCVirtualController else { return }
        for (key, element) in buttons where old[key] != next[key] {
            device.setValue(CGFloat(next[key] ?? 0), forButtonElement: element)
        }
        for (l, r, d, u, element) in axes where old[l] != next[l] || old[r] != next[r] || old[d] != next[d] || old[u] != next[u] {
            let x = (next[r] ?? 0) - (next[l] ?? 0)
            let y = (next[u] ?? 0) - (next[d] ?? 0)
            device.setPosition(CGPoint(x: x, y: y), forDirectionPadElement: element)
        }
#else
        guard let pad else { return }
        ExternalInputDispatch.async {
            for key in Set(old.keys).union(next.keys) where old[key] != next[key] {
                guard let input = MFiGameController.Input(rawValue: key) else { continue }
                let value = next[key] ?? 0
                if value <= (input.isContinuous ? Double(pad.deadZone) : 0) {
                    pad.deactivate(input)
                } else {
                    pad.activate(input, value: input.isContinuous ? value : 1)
                }
            }
        }
#endif
    }

    func tick(playing: Bool) {
        if !values.isEmpty && (!playing || !ready || ProcessInfo.processInfo.systemUptime >= deadline) { set([:]) }
    }

    func disconnect() {
        guard state != "disconnected" else { return }
        set([:])
        state = "disconnected"
#if os(iOS)
        if #available(iOS 17, *) { (virtual as? GCVirtualController)?.disconnect() }
        virtual = nil
#else
        if let pad {
            ExternalInputDispatch.async {
                DispatchQueue.main.async { ExternalGameControllerManager.shared.disconnectRemoteGamepad(pad) }
            }
        }
        pad = nil
#endif
    }
}
#endif
#endif
