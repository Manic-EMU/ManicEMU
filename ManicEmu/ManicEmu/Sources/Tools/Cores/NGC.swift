//
//  NGC.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/8/20.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later


import AVFoundation

extension GameType {
    static let ngc = GameType("public.aoshuang.game.ngc")
}

@objc enum NGCGameInput: Int, Input, CaseIterable {
    case a
    case b
    case x
    case y
    case start
    case select
    case up
    case down
    case left
    case right
    case l1
    case r1
    case l2
    case r2
    case l3
    case r3
    case leftThumbstickUp
    case leftThumbstickDown
    case leftThumbstickLeft
    case leftThumbstickRight
    case rightThumbstickUp
    case rightThumbstickDown
    case rightThumbstickLeft
    case rightThumbstickRight

    case flex
    case menu

    var type: InputType {
        return .game(.ngc)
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
        if stringValue == "a" { self = .a}
        else if stringValue == "b" { self = .b}
        else if stringValue == "x" { self = .x}
        else if stringValue == "y" { self = .y}
        else if stringValue == "start" { self = .start}
        else if stringValue == "select" { self = .select}
        else if stringValue == "up" { self = .up}
        else if stringValue == "down" { self = .down}
        else if stringValue == "left" { self = .left}
        else if stringValue == "right" { self = .right}
        else if stringValue == "l1" { self = .l1}
        else if stringValue == "r1" { self = .r1}
        else if stringValue == "l2" { self = .l2}
        else if stringValue == "r2" { self = .r2}
        else if stringValue == "l3" { self = .l3}
        else if stringValue == "r3" { self = .r3}
        else if stringValue == "leftThumbstickUp" { self = .leftThumbstickUp}
        else if stringValue == "leftThumbstickDown" { self = .leftThumbstickDown}
        else if stringValue == "leftThumbstickLeft" { self = .leftThumbstickLeft}
        else if stringValue == "leftThumbstickRight" { self = .leftThumbstickRight}
        else if stringValue == "rightThumbstickUp" { self = .rightThumbstickUp}
        else if stringValue == "rightThumbstickDown" { self = .rightThumbstickDown}
        else if stringValue == "rightThumbstickLeft" { self = .rightThumbstickLeft}
        else if stringValue == "rightThumbstickRight" { self = .rightThumbstickRight}
        else { return nil }
    }
}

struct NGC: DeltaCoreProtocol {
    static let core = NGC()
    
    var name: String { "NGC" }
    var identifier: String { "com.aoshuang.NGCCore" }
    
    var gameType: GameType { GameType.ngc }
    var gameInputType: Input.Type { NGCGameInput.self }
    var allInputs: [Input] { NGCGameInput.allCases }
    var gameSaveFileExtension: String { "srm" }
        
    let videoFormat = VideoFormat(format: .bitmap(.rgb565), dimensions: CGSize(width: 640, height: 480))
    
    var supportedCheatFormats: Set<CheatFormat> {
        let actionReplay = CheatFormat(name: "Action Replay",
                                       format: "XXXXXXXX YYYYYYYY",
                                       type: .actionReplay)
        let gecko = CheatFormat(name: "Gecko",
                                format: "XXXXXXXX YYYYYYYY",
                                type: .Gecko)
        let armax = CheatFormat(name: "ARMax",
                                format: "XXXX-YYYY-ZZZZZ",
                                type: .ARMax)
        return [actionReplay, gecko, armax]
    }
    
    var emulatorBridge: EmulatorBridging { NGCEmulatorBridge.shared }
    
    private init() {}
}


class NGCEmulatorBridge : EmulatorBridgeBase {
    static let shared = NGCEmulatorBridge()

    /// One stick vector per controller player index (0...3).
    private static let portCount = 4
    private var leftThumbstickPositions = [CGPoint](repeating: .zero, count: NGCEmulatorBridge.portCount)
    private var rightThumbstickPositions = [CGPoint](repeating: .zero, count: NGCEmulatorBridge.portCount)

    override func activateInput(_ input: Int, value: Double, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        if input == NGCGameInput.leftThumbstickUp || input == NGCGameInput.leftThumbstickDown {
            leftThumbstickPositions[playerIndex].y = input == NGCGameInput.leftThumbstickUp ? value : -value
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == NGCGameInput.leftThumbstickLeft || input == NGCGameInput.leftThumbstickRight {
            leftThumbstickPositions[playerIndex].x = input == NGCGameInput.leftThumbstickRight ? value : -value
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == NGCGameInput.rightThumbstickUp || input == NGCGameInput.rightThumbstickDown {
            rightThumbstickPositions[playerIndex].y = input == NGCGameInput.rightThumbstickUp ? value : -value
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == NGCGameInput.rightThumbstickLeft || input == NGCGameInput.rightThumbstickRight {
            rightThumbstickPositions[playerIndex].x = input == NGCGameInput.rightThumbstickRight ? value : -value
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        }  else {
            if let gameInput = NGCGameInput(rawValue: input),
                let libretroButton = gameInputToCoreInput(gameInput: gameInput) {
#if DEBUG
Log.debug("🎮 \(objectInfo(self)) 点击了:\(gameInput)")
#endif
                LibretroCore.sharedInstance().press(libretroButton, playerIndex: UInt32(playerIndex))
            }
        }
    }
    
    func gameInputToCoreInput(gameInput: NGCGameInput) -> LibretroButton? {
        if gameInput == .a { return .A }
        else if gameInput == .b { return .B }
        else if gameInput == .x { return .X }
        else if gameInput == .y { return .Y }
        else if gameInput == .start { return .start }
        else if gameInput == .select { return .select }
        else if gameInput == .up { return .up }
        else if gameInput == .down { return .down }
        else if gameInput == .left { return .left }
        else if gameInput == .right { return .right }
        else if gameInput == .l1 { return .L1 }
        else if gameInput == .r1 { return .R1 }
        else if gameInput == .l2 { return .L2 }
        else if gameInput == .r2 { return .R2 }
        else if gameInput == .l3 { return .L3 }
        else if gameInput == .r3 { return .R3 }
        return nil
    }
    
    override func deactivateInput(_ input: Int, playerIndex: Int) {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return }
        if input == NGCGameInput.leftThumbstickUp || input == NGCGameInput.leftThumbstickDown {
            leftThumbstickPositions[playerIndex].y = 0
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == NGCGameInput.leftThumbstickLeft || input == NGCGameInput.leftThumbstickRight {
            leftThumbstickPositions[playerIndex].x = 0
            LibretroCore.sharedInstance().moveStick(true, x: leftThumbstickPositions[playerIndex].x, y: leftThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == NGCGameInput.rightThumbstickUp || input == NGCGameInput.rightThumbstickDown {
            rightThumbstickPositions[playerIndex].y = 0
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else if input == NGCGameInput.rightThumbstickLeft || input == NGCGameInput.rightThumbstickRight {
            rightThumbstickPositions[playerIndex].x = 0
            LibretroCore.sharedInstance().moveStick(false, x: rightThumbstickPositions[playerIndex].x, y: rightThumbstickPositions[playerIndex].y, playerIndex: UInt32(playerIndex))
        } else {
            if let gameInput = NGCGameInput(rawValue: input),
                let libretroButton = gameInputToCoreInput(gameInput: gameInput) {
                LibretroCore.sharedInstance().release(libretroButton, playerIndex: UInt32(playerIndex))
            }
        }
    }
}
