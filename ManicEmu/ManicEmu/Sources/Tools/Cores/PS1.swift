//
//  PS1.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/7/31.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later


import AVFoundation

extension GameType
{
    static let ps1 = GameType("public.aoshuang.game.ps1")
}

@objc enum PS1GameInput: Int, Input, CaseIterable {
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
        return .game(.ps1)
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

struct PS1: DeltaCoreProtocol {
    static let core = PS1()
    
    var name: String { "PS1" }
    var identifier: String { "com.aoshuang.PS1Core" }
    var version: String? { "1.0.0" }
    
    var gameType: GameType { GameType.ps1 }
    var gameInputType: Input.Type { PS1GameInput.self }
    var allInputs: [Input] { PS1GameInput.allCases }
    var gameSaveFileExtension: String { "srm" }
    
    
    let videoFormat = VideoFormat(format: .bitmap(.bgra8), dimensions: CGSize(width: 256, height: 224))
    
    var supportedCheatFormats: Set<CheatFormat> {
        let cheatFormat = CheatFormat(name: NSLocalizedString("Pro Action Replay", comment: ""), format: "XXXXXXXX YYYY", type: .actionReplay16)
        return [cheatFormat]
    }
    
    var emulatorBridge: EmulatorBridging { PS1EmulatorBridge.shared }
    
    private init() {}
}


class PS1EmulatorBridge : EmulatorBridgeBase {
    static let shared = PS1EmulatorBridge()
    
    /// One stick vector per controller player index (0...3).
    private static let portCount = 4
    private var leftThumbstickPositions = [CGPoint](repeating: .zero, count: PS1EmulatorBridge.portCount)
    private var rightThumbstickPositions = [CGPoint](repeating: .zero, count: PS1EmulatorBridge.portCount)
    /// With a mouse in port 1 the core ignores player 1's pad, so Cross and Circle act as the mouse buttons.
    var isMouseOnFirstPort = false
    
    /// Returns true when the input was consumed as a mouse button.
    private func updateMouseButton(_ input: Int, playerIndex: Int, pressed: Bool) -> Bool {
        guard isMouseOnFirstPort, playerIndex == 0 else { return false }
        if input == PS1GameInput.b {
            LibretroCore.sharedInstance().setMouseButton(true, pressed: pressed)
        } else if input == PS1GameInput.a {
            LibretroCore.sharedInstance().setMouseButton(false, pressed: pressed)
        } else {
            return false
        }
        return true
    }
    
    override func activateInput(_ input: Int, value: Double, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        if updateMouseButton(input, playerIndex: playerIndex, pressed: true) { return }
        if input == PS1GameInput.leftThumbstickUp || input == PS1GameInput.leftThumbstickDown {
            leftThumbstickPositions[playerIndex].y = input == PS1GameInput.leftThumbstickUp ? value : -value
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == PS1GameInput.leftThumbstickLeft || input == PS1GameInput.leftThumbstickRight {
            leftThumbstickPositions[playerIndex].x = input == PS1GameInput.leftThumbstickRight ? value : -value
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == PS1GameInput.rightThumbstickUp || input == PS1GameInput.rightThumbstickDown {
            rightThumbstickPositions[playerIndex].y = input == PS1GameInput.rightThumbstickUp ? value : -value
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == PS1GameInput.rightThumbstickLeft || input == PS1GameInput.rightThumbstickRight {
            rightThumbstickPositions[playerIndex].x = input == PS1GameInput.rightThumbstickRight ? value : -value
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        }  else {
            if let gameInput = PS1GameInput(rawValue: input),
                let libretroButton = gameInputToCoreInput(gameInput: gameInput) {
#if DEBUG
Log.debug("🎮 \(objectInfo(self)) 点击了:\(gameInput)")
#endif
                LibretroCore.sharedInstance().press(libretroButton, playerIndex: UInt32(playerIndex))
            }
        }
    }
    
    func gameInputToCoreInput(gameInput: PS1GameInput) -> LibretroButton? {
        if gameInput == .a { return .A }
        else if gameInput == .b { return .B }
        else if gameInput == .x { return .X }
        else if gameInput == .y { return .Y }
        else if gameInput == .up { return .up }
        else if gameInput == .down { return .down }
        else if gameInput == .left { return .left }
        else if gameInput == .right { return .right }
        else if gameInput == .l1 { return .L1 }
        else if gameInput == .l2 { return .L2 }
        else if gameInput == .l3 { return .L3 }
        else if gameInput == .r1 { return .R1 }
        else if gameInput == .r2 { return .R2 }
        else if gameInput == .r3 { return .R3 }
        else if gameInput == .start { return .start }
        else if gameInput == .select { return .select }
        return nil
    }
    
    override func deactivateInput(_ input: Int, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        if updateMouseButton(input, playerIndex: playerIndex, pressed: false) { return }
        if input == PS1GameInput.leftThumbstickUp || input == PS1GameInput.leftThumbstickDown {
            leftThumbstickPositions[playerIndex].y = 0
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == PS1GameInput.leftThumbstickLeft || input == PS1GameInput.leftThumbstickRight {
            leftThumbstickPositions[playerIndex].x = 0
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == PS1GameInput.rightThumbstickUp || input == PS1GameInput.rightThumbstickDown {
            rightThumbstickPositions[playerIndex].y = 0
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == PS1GameInput.rightThumbstickLeft || input == PS1GameInput.rightThumbstickRight {
            rightThumbstickPositions[playerIndex].x = 0
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else {
            if let gameInput = PS1GameInput(rawValue: input),
                let libretroButton = gameInputToCoreInput(gameInput: gameInput) {
                LibretroCore.sharedInstance().release(libretroButton, playerIndex: UInt32(playerIndex))
            }
        }
    }
}

/// What is plugged into the PlayStation's controller ports.
enum PS1ControllerMode: Int, CaseIterable {
    case dualShock
    case digital
    /// Mouse in port 1.
    case mouse
    /// Digital pad in port 1, mouse in port 2. Games older than the DualShock, such as Policenauts,
    /// ignore a pad that reports itself as analog.
    case digitalAndMouse
    
    var title: String {
        switch self {
        case .dualShock: return R.Strings.PSXDualShock
        case .digital: return R.Strings.PSXController
        case .mouse: return R.Strings.PSXMouse
        case .digitalAndMouse: return R.Strings.PSXControllerAndMouse
        }
    }
    
    var mousePort: Int? {
        switch self {
        case .dualShock, .digital: return nil
        case .mouse: return 0
        case .digitalAndMouse: return 1
        }
    }
}

extension Game {
    var ps1ControllerMode: PS1ControllerMode {
        get {
            switch getExtraInt(key: ExtraKey.psxMousePort.rawValue) {
            case 0: return .mouse
            case 1: return .digitalAndMouse
            default: return (getExtraBool(key: ExtraKey.isAnalog.rawValue) ?? true) ? .dualShock : .digital
            }
        }
        set {
            updateExtra(key: ExtraKey.psxMousePort.rawValue, value: newValue.mousePort ?? -1)
            if newValue.mousePort == nil {
                updateExtra(key: ExtraKey.isAnalog.rawValue, value: newValue == .dualShock)
            }
        }
    }
}

#if !os(tvOS)
/// Turns the area not covered by skin buttons into a laptop-style trackpad for the PlayStation Mouse.
/// - Drag: move the pointer
/// - Tap: left click
/// - Two-finger tap: right click
/// - Tap, then touch again and drag: drag with the left button held
class PS1MouseTrackpadView: UIView {
    private static let tapDuration: TimeInterval = 0.25
    private static let tapTravel: CGFloat = 10
    private static let dragDelay: TimeInterval = 0.3
    /// Mouse counts per point. Slow drags stay precise; fast ones cross the screen in one swipe.
    private static let slowGain: CGFloat = 1.5
    private static let fastGain: CGFloat = 2
    /// Finger speeds, in points per second, between which the gain ramps up.
    private static let slowSpeed: CGFloat = 80
    private static let fastSpeed: CGFloat = 900
    /// Long enough for a game that reads the port at 30 fps or slower.
    private static let clickDuration: TimeInterval = 0.07
    
    /// Points, in this view's coordinates, that belong to a control underneath.
    var isPassthrough: ((CGPoint) -> Bool)?
    
    private var activeTouches = Set<UITouch>()
    /// The only finger that moves the pointer.
    private var pointerTouch: UITouch?
    private var fingerCount = 0
    private var startTime: TimeInterval = 0
    private var lastTapTime: TimeInterval = 0
    private var travel: CGFloat = 0
    private var lastMoveTime: TimeInterval = 0
    private var isDragging = false
    /// Motion below one mouse count, carried over so slow drags are not lost.
    private var remainder = CGPoint.zero
    private var pendingReleases = [Bool: DispatchWorkItem]()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        return isPassthrough?(point) != true
    }
    
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            reset()
        }
    }
    
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if activeTouches.isEmpty {
                pointerTouch = touch
                fingerCount = 0
                travel = 0
                remainder = .zero
                startTime = touch.timestamp
                lastMoveTime = touch.timestamp
                if touch.timestamp - lastTapTime < Self.dragDelay {
                    isDragging = true
                    setButton(left: true, pressed: true)
                }
            }
            activeTouches.insert(touch)
            fingerCount = max(fingerCount, activeTouches.count)
        }
    }
    
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pointerTouch, touches.contains(pointerTouch) else { return }
        let location = pointerTouch.location(in: self)
        let previous = pointerTouch.previousLocation(in: self)
        let distance = hypot(location.x - previous.x, location.y - previous.y)
        let elapsed = max(pointerTouch.timestamp - lastMoveTime, 0.001)
        lastMoveTime = pointerTouch.timestamp
        travel += distance
        let ramp = (distance / elapsed - Self.slowSpeed) / (Self.fastSpeed - Self.slowSpeed)
        let gain = Self.slowGain + (Self.fastGain - Self.slowGain) * min(max(ramp, 0), 1)
        let dx = (location.x - previous.x) * gain + remainder.x
        let dy = (location.y - previous.y) * gain + remainder.y
        let x = dx.rounded(.towardZero)
        let y = dy.rounded(.towardZero)
        remainder = CGPoint(x: dx - x, y: dy - y)
        if x != 0 || y != 0 {
            LibretroCore.sharedInstance().moveMouseX(Int16(clamping: Int(x)), y: Int16(clamping: Int(y)))
        }
    }
    
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        if let pointerTouch, touches.contains(pointerTouch) {
            self.pointerTouch = activeTouches.first
        }
        guard activeTouches.isEmpty, let touch = touches.first else { return }
        let isTap = touch.timestamp - startTime < Self.tapDuration && travel < Self.tapTravel
        lastTapTime = 0
        if isDragging {
            isDragging = false
            // A second quick tap ends here too: hold the button long enough to register a double click.
            if isTap {
                click(left: true)
            } else {
                setButton(left: true, pressed: false)
            }
        } else if isTap {
            let isLeft = fingerCount < 2
            click(left: isLeft)
            if isLeft {
                lastTapTime = touch.timestamp
            }
        }
    }
    
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        reset()
    }
    
    private func click(left: Bool) {
        setButton(left: left, pressed: true)
        let release = DispatchWorkItem { [weak self] in
            self?.setButton(left: left, pressed: false)
        }
        pendingReleases[left] = release
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.clickDuration, execute: release)
    }
    
    private func setButton(left: Bool, pressed: Bool) {
        pendingReleases.removeValue(forKey: left)?.cancel()
        LibretroCore.sharedInstance().setMouseButton(left, pressed: pressed)
    }
    
    private func reset() {
        activeTouches.removeAll()
        pointerTouch = nil
        isDragging = false
        lastTapTime = 0
        setButton(left: true, pressed: false)
        setButton(left: false, pressed: false)
    }
}
#endif
