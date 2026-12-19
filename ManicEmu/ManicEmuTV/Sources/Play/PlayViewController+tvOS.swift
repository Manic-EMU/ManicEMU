//
//  PlayViewController+tvOS.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import AVKit
import CoreMedia
import GameController

/// Apple TV has no AirPlay external scene. Same-name stand-in for the shared play code.
enum ExternalSceneDelegate {
    static let isAirPlaying = false
    static let externalWindow: UIWindow? = nil
}

extension Notification.Name {
    /// Posted after the running game flushed SRAM; `object` is the game id and `userInfo[tvGameDidExitKey]` is true
    /// when the player left the game. Transfer mode writes the save back to the host.
    static let tvGameSavesDidFlush = Notification.Name("TVGameSavesDidFlush")
}

/// `userInfo` key of `.tvGameSavesDidFlush`.
let tvGameDidExitKey = "didExit"

/// Full-screen, invisible child of the play screen. While it is first responder, controller input stays in the
/// GameController framework (DeltaCore reads it there) instead of moving focus or dismissing the game.
/// Menu/PlayPause never arrive here: `ManicApplication.sendEvent` owns those UIPresses.
private final class TVGameEventViewController: GCEventViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        controllerUserInteractionEnabled = false
        view.backgroundColor = .clear
    }
    
    override var canBecomeFirstResponder: Bool { true }
}

private weak var activeGameEventViewController: GCEventViewController?

extension PlayViewController {
    /// While false, controller edges stay in GameController and never become the UIPresses the system keyboard needs.
    static func setTVGameControllerUserInteractionForTextEntry(_ enabled: Bool) {
        guard let interceptor = activeGameEventViewController else { return }
        interceptor.controllerUserInteractionEnabled = enabled
        // Only take the responder back once a game is actually playing. A sheet still on screen keeps its own.
        if !enabled, ExternalInputDispatch.sink == .gameplay {
            interceptor.becomeFirstResponder()
        }
    }
}

extension PlayViewController {
    /// Keep both Metal layers attached even in single-screen mode.
    func layoutCafeTV(game: Game, picture: UIView, tv: UIView, pad: UIView, second: UIView?) {
        let main = game.swapScreen ? pad : tv
        let inset = game.swapScreen ? tv : pad
        picture.bringSubviewToFront(inset)
        main.isHidden = false
        inset.isHidden = false

        if !game.tvHideSkin, let second {
            main.snp.remakeConstraints { $0.edges.equalToSuperview() }
            inset.snp.remakeConstraints { $0.edges.equalTo(second) }
            return
        }

        // A single-screen skin uses the secondary-screen settings, just like DS.
        let layout: GameOption.AirPlayLayout
        let scale: CGFloat
        if game.tvHideSkin {
            layout = game.tvLayout
            scale = 0.3
        } else {
            scale = game.dualScreenSize.scale
            switch game.dualScreenCorner {
            case .topLeft: layout = .embeddedTopLeft
            case .topRight: layout = .embeddedTopRight
            case .bottomLeft: layout = .embeddedBottomLeft
            case .bottomRight: layout = .embeddedBottomRight
            case .hidden: layout = .singleScreen
            }
        }

        // Both Wii U screens share an aspect ratio. Scale both axes equally.
        switch layout {
        case .singleScreen:
            main.snp.remakeConstraints { $0.edges.equalToSuperview() }
            inset.snp.remakeConstraints { $0.edges.equalToSuperview() }
            inset.isHidden = true
        case .sideBySide, .stacked:
            for output in [main, inset] {
                output.snp.remakeConstraints { make in
                    make.size.equalToSuperview().multipliedBy(0.5)
                    if layout == .sideBySide {
                        make.centerY.equalToSuperview()
                        if output === main { make.left.equalToSuperview() }
                        else { make.right.equalToSuperview() }
                    } else {
                        make.centerX.equalToSuperview()
                        if output === main { make.top.equalToSuperview() }
                        else { make.bottom.equalToSuperview() }
                    }
                }
            }
        case .embeddedTopLeft, .embeddedTopRight, .embeddedBottomLeft, .embeddedBottomRight,
             .largeSmallTopLeft, .largeSmallTopRight, .largeSmallBottomLeft, .largeSmallBottomRight:
            let embedded = [.embeddedTopLeft, .embeddedTopRight, .embeddedBottomLeft, .embeddedBottomRight].contains(layout)
            let left = [.embeddedTopLeft, .embeddedBottomLeft, .largeSmallTopLeft, .largeSmallBottomLeft].contains(layout)
            let top = [.embeddedTopLeft, .embeddedTopRight, .largeSmallTopLeft, .largeSmallTopRight].contains(layout)
            main.snp.remakeConstraints { make in
                if embedded {
                    make.edges.equalToSuperview()
                } else {
                    make.size.equalToSuperview().multipliedBy(1 - scale)
                    make.centerY.equalToSuperview()
                    if left { make.right.equalToSuperview() }
                    else { make.left.equalToSuperview() }
                }
            }
            inset.snp.remakeConstraints { make in
                make.size.equalToSuperview().multipliedBy(scale)
                if left { make.left.equalToSuperview() }
                else { make.right.equalToSuperview() }
                if top { make.top.equalTo(main) }
                else { make.bottom.equalTo(main) }
            }
        }
    }

    /// Called from `viewDidAppear` on Apple TV.
    func tvGameDidAppear(game: Game) {
        installGameEventInterceptor()
        applyDisplayCriteria()
        tvCursorMode.install(on: self)
    }
    
    /// Called from `viewDidDisappear` on Apple TV.
    func tvGameDidDisappear(game: Game) {
        tvCursorMode.uninstall()
        flushGameSaves(game: game, didExit: true)
        if !game.isLibretroType {
            NotificationCenter.default.post(name: .tvGameSavesDidFlush, object: game.id, userInfo: [tvGameDidExitKey: true])
        }
        activeGameEventViewController?.willMove(toParent: nil)
        activeGameEventViewController?.view.removeFromSuperview()
        activeGameEventViewController?.removeFromParent()
        activeGameEventViewController = nil
        view.window?.avDisplayManager.preferredDisplayCriteria = nil
    }
    
    /// Called when the scene deactivates (Home button, screen saver, app switcher). Apple TV can purge or
    /// terminate the app without further notice, so SRAM is written out right away.
    func tvSceneWillDeactivate(game: Game) {
        flushGameSaves(game: game, didExit: false)
    }
    
    private func installGameEventInterceptor() {
        guard activeGameEventViewController == nil else {
            if !TVTextEntry.isActive {
                activeGameEventViewController?.becomeFirstResponder()
            }
            return
        }
        let interceptor = TVGameEventViewController()
        addChild(interceptor)
        view.addSubview(interceptor.view)
        interceptor.view.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        interceptor.didMove(toParent: self)
        if !TVTextEntry.isActive {
            interceptor.becomeFirstResponder()
        }
        activeGameEventViewController = interceptor
    }
    
    /// Ask the TV to switch to a 60 Hz mode when "Match Frame Rate" is on, so NES scrolling stays smooth.
    private func applyDisplayCriteria() {
        guard #available(tvOS 17.0, *), let displayManager = view.window?.avDisplayManager,
              displayManager.isDisplayCriteriaMatchingEnabled else { return }
        var formatDescription: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                    codecType: kCMVideoCodecType_H264,
                                                    width: 1920,
                                                    height: 1080,
                                                    extensions: nil,
                                                    formatDescriptionOut: &formatDescription)
        guard status == noErr, let formatDescription else { return }
        displayManager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: 60, formatDescription: formatDescription)
    }
    
    private func flushGameSaves(game: Game, didExit: Bool) {
        guard game.isLibretroType else { return }
        LibretroCore.sharedInstance().saveFiles()
        NotificationCenter.default.post(name: .tvGameSavesDidFlush, object: game.id, userInfo: [tvGameDidExitKey: didExit])
    }
}

/// Long-press Select on a gamepad moves `TVCursorView` and clicks with A/B/X/Y.
/// Installed only on tvOS. A nil dispatch policy leaves iOS delivery unchanged.
final class TVCursorMode: NSObject {
    /// How long Select must be held before the pointer takes the controller.
    private static let holdDuration: TimeInterval = 0.5
    /// Full tilt crosses the picture in this many seconds.
    private static let crossDuration: CFTimeInterval = 1.2
    
    private let lock = NSLock()
    private weak var owner: PlayViewController?
    private var captureEnabled = false
    private var cursorActive = false
    private var cursorControllerID: ObjectIdentifier?
    /// Controller that was in pointer mode when play paused, if Select never came up.
    private var resumeControllerID: ObjectIdentifier?
    private var wantsResume = false
    
    private var cursorController: GameController?
    private var tracked: [ObjectIdentifier: GameController] = [:]
    private var selectTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var pulseTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
    /// Physical Select press time, so a short tap is only padded up to one frame.
    private var selectDownAt: [ObjectIdentifier: CFTimeInterval] = [:]
    private var displayLink: CADisplayLink?
    private var clickApplied = false
    
    private var dpadUp = false
    private var dpadDown = false
    private var dpadLeft = false
    private var dpadRight = false
    private var dpadX = 0.0
    private var dpadY = 0.0
    private var leftX = 0.0
    private var leftY = 0.0
    private var rightX = 0.0
    private var rightY = 0.0
    private var faces = Set<MFiGameController.Input>()
    
    deinit {
        displayLink?.invalidate()
    }
    
    func install(on owner: PlayViewController) {
        self.owner = owner
        lock.lock()
        captureEnabled = owner.tvCursorView != nil
        lock.unlock()
        ExternalInputDispatch.deliveryPolicy = { [weak self] controller, receiver, physical in
            self?.delivery(controller: controller, receiver: receiver, physical: physical) ?? .deliver
        }
        ExternalInputDispatch.physicalMonitor = { [weak self] controller, physical, pressed, value in
            self?.note(controller: controller, physical: physical, pressed: pressed, value: value)
        }
    }
    
    func uninstall() {
        suspendForInactiveSink()
        wantsResume = false
        resumeControllerID = nil
        ExternalInputDispatch.deliveryPolicy = nil
        ExternalInputDispatch.physicalMonitor = nil
        owner = nil
    }
    
    func setCaptureEnabled(_ enabled: Bool) {
        lock.lock()
        captureEnabled = enabled
        let active = cursorActive
        lock.unlock()
        if !enabled, active {
            endCursor(replaySticks: ExternalInputDispatch.sink == .gameplay)
        }
    }
    
    func owns(_ controller: GameController) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cursorActive && cursorControllerID == identifier(controller)
    }
    
    /// Sink is still `.gameplay`, so a core release here is accepted.
    func suspendForInactiveSink() {
        lock.lock()
        if cursorActive, let cursorControllerID {
            resumeControllerID = cursorControllerID
            wantsResume = true
        }
        lock.unlock()
        let controller = cursorController
        let cursorID = controller.map { identifier($0) }
        cancelSelectTimers()
        for (id, work) in pulseTimers {
            work.cancel()
            // The cursor controller's Select was never sent. Other controllers may still owe a release.
            if let pending = tracked[id], cursorID.map({ $0 == identifier(pending) }) != true {
                ExternalInputDispatch.flushHeldDeactivations(for: pending)
            }
        }
        pulseTimers.removeAll()
        for pending in tracked.values {
            ExternalInputDispatch.discardHeld(for: pending)
        }
        // Keep the gate closed while the core is released, so a stick sample cannot land again.
        if let controller {
            ExternalInputDispatch.cancelPendingAnalog(for: controller)
            releaseCore(controller)
        }
        lock.lock()
        cursorActive = false
        cursorControllerID = nil
        resetAxesLocked()
        lock.unlock()
        stopLink()
        clickApplied = false
        TVCursorView.endActiveTouch()
        if let controller {
            releaseApp(controller)
        }
        cursorController = nil
        tracked.removeAll()
        selectDownAt.removeAll()
    }
    
    /// Called after the sink is `.gameplay` again. Restores only the controller that was already in pointer mode.
    func resumeAfterActiveSink() {
        guard wantsResume, let resumeID = resumeControllerID else {
            wantsResume = false
            resumeControllerID = nil
            return
        }
        wantsResume = false
        resumeControllerID = nil
        guard gateFlags().capture, ExternalInputDispatch.sink == .gameplay else { return }
        for controller in ExternalGameControllerManager.shared.connectedControllers {
            guard identifier(controller) == resumeID else { continue }
            guard let mfi = controller as? MFiGameController, !mfi.isSiriRemote else { return }
            guard controller.activatedInputs.keys.contains(where: { MFiGameController.Input(input: $0) == .select }) else { return }
            beginCursor(controller)
            return
        }
    }
    
    func delivery(controller: GameController, receiver: GameControllerReceiver, physical: Input) -> ExternalInputDelivery {
        lock.lock()
        let capture = captureEnabled
        let active = cursorActive
        let activeID = cursorControllerID
        lock.unlock()
        guard capture, ExternalInputDispatch.sink == .gameplay else { return .deliver }
        guard controller.inputType == .mfi, let pad = controller as? MFiGameController, !pad.isSiriRemote else { return .deliver }
        guard let mfi = MFiGameController.Input(input: physical) else { return .deliver }
        if active, identifier(controller) == activeID {
            return .drop
        }
        // Hold every receiver until the press is known to be short. A remapped menu or
        // fast-forward must not fire during the 0.5s. Other keys keep flowing.
        if mfi == .select, !active {
            return .hold
        }
        return .deliver
    }
    
    private func note(controller: GameController, physical: Input, pressed: Bool, value: Double) {
        guard controller.inputType == .mfi, let pad = controller as? MFiGameController, !pad.isSiriRemote else { return }
        guard let mfi = MFiGameController.Input(input: physical) else { return }
        if mfi == .select {
            ExternalInputDispatch.performOnMain { [weak self] in
                self?.selectChanged(controller, pressed: pressed)
            }
            return
        }
        lock.lock()
        if cursorActive, cursorControllerID == identifier(controller) {
            absorb(mfi, pressed: pressed, value: value)
        }
        lock.unlock()
    }
    
    private func selectChanged(_ controller: GameController, pressed: Bool) {
        if pressed {
            selectPressed(controller)
        } else {
            selectReleased(controller)
        }
    }
    
    private func selectPressed(_ controller: GameController) {
        let id = identifier(controller)
        // Finish the previous tap before this press can be delivered ahead of its release.
        pulseTimers[id]?.cancel()
        pulseTimers[id] = nil
        ExternalInputDispatch.flushHeldDeactivations(for: controller)
        let gate = gateFlags()
        guard gate.capture, ExternalInputDispatch.sink == .gameplay, !gate.active else {
            ExternalInputDispatch.discardHeldActivations(for: controller)
            return
        }
        tracked[id] = controller
        selectDownAt[id] = CACurrentMediaTime()
        selectTimers[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else {
                ExternalInputDispatch.flushHeldDeactivations(for: controller)
                ExternalInputDispatch.discardHeldActivations(for: controller)
                return
            }
            self.selectTimers[id] = nil
            self.selectDownAt[id] = nil
            let gate = self.gateFlags()
            guard ExternalInputDispatch.sink == .gameplay, gate.capture, !gate.active else {
                ExternalInputDispatch.discardHeldActivations(for: controller)
                return
            }
            self.beginCursor(controller)
        }
        selectTimers[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDuration, execute: work)
    }
    
    private func selectReleased(_ controller: GameController) {
        let id = identifier(controller)
        if owns(controller) {
            endCursor(replaySticks: true)
            tracked[id] = nil
            clearResume(id)
            return
        }
        if let work = selectTimers.removeValue(forKey: id) {
            work.cancel()
            pulseSelect(controller)
            return
        }
        // Select came up while pointer mode was suspended. Do not restore it.
        clearResume(id)
    }
    
    /// Deliver a short Select. Pad only the gap under one frame, measured from the physical press.
    private func pulseSelect(_ controller: GameController) {
        let id = identifier(controller)
        pulseTimers[id]?.cancel()
        pulseTimers[id] = nil
        let started = selectDownAt[id] ?? CACurrentMediaTime()
        selectDownAt[id] = nil
        ExternalInputDispatch.flushHeldActivations(for: controller)
        let wait = max(0, TVCursorView.minimumCorePress - (CACurrentMediaTime() - started))
        guard wait > 0 else {
            ExternalInputDispatch.flushHeldDeactivations(for: controller)
            tracked[id] = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.pulseTimers[id] = nil
            ExternalInputDispatch.flushHeldDeactivations(for: controller)
            self?.tracked[id] = nil
        }
        pulseTimers[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }
    
    private func clearResume(_ id: ObjectIdentifier) {
        guard resumeControllerID == id else { return }
        resumeControllerID = nil
        wantsResume = false
    }
    
    private func beginCursor(_ controller: GameController) {
        guard let owner else {
            ExternalInputDispatch.discardHeld(for: controller)
            return
        }
        guard !owns(controller) else {
            ExternalInputDispatch.discardHeldActivations(for: controller)
            return
        }
        let id = identifier(controller)
        pulseTimers[id]?.cancel()
        pulseTimers[id] = nil
        selectDownAt[id] = nil
        for (physical, _) in controller.activatedInputs {
            if let mapped = controller.mappedInput(for: physical, receiver: owner) {
                owner.gameController(controller, didDeactivate: mapped)
            }
        }
        lock.lock()
        cursorActive = true
        cursorControllerID = identifier(controller)
        let held = controller.activatedInputs
        resetAxesLocked()
        for (input, value) in held {
            guard let mfi = MFiGameController.Input(input: input) else { continue }
            absorb(mfi, pressed: true, value: value)
        }
        lock.unlock()
        cursorController = controller
        ExternalInputDispatch.cancelPendingAnalog(for: controller)
        ExternalInputDispatch.discardHeld(for: controller)
        if let core = owner.emulatorCore {
            for (physical, _) in controller.activatedInputs {
                if let mapped = controller.mappedInput(for: physical, receiver: core) {
                    core.gameController(controller, didDeactivate: mapped)
                }
            }
        }
        // The display link applies a held face button on the next frame.
        startLink()
    }
    
    private func endCursor(replaySticks: Bool) {
        let controller = cursorController
        lock.lock()
        cursorActive = false
        cursorControllerID = nil
        resetAxesLocked()
        lock.unlock()
        stopLink()
        clickApplied = false
        TVCursorView.endActiveTouch()
        cursorController = nil
        guard replaySticks, let controller, let owner, let core = owner.emulatorCore, ExternalInputDispatch.sink == .gameplay else { return }
        for (physical, value) in controller.activatedInputs {
            guard let mfi = MFiGameController.Input(input: physical), mfi != .select else { continue }
            let directional = mfi == .up || mfi == .down || mfi == .left || mfi == .right
            guard directional || physical.isContinuous else { continue }
            if let mapped = controller.mappedInput(for: physical, receiver: core) {
                core.gameController(controller, didActivate: mapped, value: value)
            }
        }
    }
    
    private func releaseCore(_ controller: GameController) {
        guard let owner, let core = owner.emulatorCore else { return }
        for (physical, _) in controller.activatedInputs {
            if let mapped = controller.mappedInput(for: physical, receiver: core) {
                core.gameController(controller, didDeactivate: mapped)
            }
        }
    }
    
    /// App actions (fast forward, rewind) listen on the play screen. Call only while the gate is open.
    private func releaseApp(_ controller: GameController) {
        guard let owner else { return }
        for (physical, _) in controller.activatedInputs {
            if let mapped = controller.mappedInput(for: physical, receiver: owner) {
                owner.gameController(controller, didDeactivate: mapped)
            }
        }
    }
    
    private func gateFlags() -> (capture: Bool, active: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (captureEnabled, cursorActive)
    }
    
    private func cancelSelectTimers() {
        for work in selectTimers.values {
            work.cancel()
        }
        selectTimers.removeAll()
    }
    
    private func startLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }
    
    private func stopLink() {
        displayLink?.invalidate()
        displayLink = nil
    }
    
    @objc private func tick(_ link: CADisplayLink) {
        lock.lock()
        let active = cursorActive
        let x = min(1, max(-1, dpadX + leftX + rightX))
        let y = min(1, max(-1, dpadY + leftY + rightY))
        let wantClick = !faces.isEmpty
        lock.unlock()
        guard active, let cursor = owner?.tvCursorView else {
            if !active { stopLink() }
            return
        }
        if wantClick != clickApplied {
            guard cursor.setControllerPressed(wantClick) else { return }
            clickApplied = wantClick
        }
        guard x != 0 || y != 0 else {
            cursor.controllerAxesIdle()
            return
        }
        let duration = link.duration
        let dt = (duration > 0 && duration < 0.1) ? duration : (1.0 / 60.0)
        // `nudge(1)` covers half the picture, so a step of 2 crosses it.
        let step = dt / (Self.crossDuration * 0.5)
        cursor.moveController(dx: Float(x * step), dy: Float(y * step))
    }
    
    private func absorb(_ input: MFiGameController.Input, pressed: Bool, value: Double) {
        switch input {
        case .up: dpadUp = pressed
        case .down: dpadDown = pressed
        case .left: dpadLeft = pressed
        case .right: dpadRight = pressed
        case .leftThumbstickLeft: leftX = pressed ? -value : (leftX < 0 ? 0 : leftX)
        case .leftThumbstickRight: leftX = pressed ? value : (leftX > 0 ? 0 : leftX)
        case .leftThumbstickUp: leftY = pressed ? value : (leftY > 0 ? 0 : leftY)
        case .leftThumbstickDown: leftY = pressed ? -value : (leftY < 0 ? 0 : leftY)
        case .rightThumbstickLeft: rightX = pressed ? -value : (rightX < 0 ? 0 : rightX)
        case .rightThumbstickRight: rightX = pressed ? value : (rightX > 0 ? 0 : rightX)
        case .rightThumbstickUp: rightY = pressed ? value : (rightY > 0 ? 0 : rightY)
        case .rightThumbstickDown: rightY = pressed ? -value : (rightY < 0 ? 0 : rightY)
        case .a, .b, .x, .y:
            if pressed {
                faces.insert(input)
            } else {
                faces.remove(input)
            }
        default:
            break
        }
        dpadX = (dpadRight ? 1 : 0) - (dpadLeft ? 1 : 0)
        dpadY = (dpadUp ? 1 : 0) - (dpadDown ? 1 : 0)
    }
    
    private func resetAxesLocked() {
        dpadUp = false
        dpadDown = false
        dpadLeft = false
        dpadRight = false
        dpadX = 0
        dpadY = 0
        leftX = 0
        leftY = 0
        rightX = 0
        rightY = 0
        faces.removeAll()
    }
    
    private func identifier(_ controller: GameController) -> ObjectIdentifier {
        ObjectIdentifier(controller as AnyObject)
    }
}
