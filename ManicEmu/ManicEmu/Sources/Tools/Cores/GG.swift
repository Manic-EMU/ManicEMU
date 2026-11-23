//
//  GG.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/6/13.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later


import AVFoundation

extension GameType
{
    static let gg = GameType("public.aoshuang.game.gg")
}

@objc enum GGGameInput: Int, Input, CaseIterable {
    case a
    case b
    case start
    case select
    case up
    case down
    case left
    case right

    case flex
    case menu

    var type: InputType {
        return .game(.gg)
    }
    
    init?(stringValue: String) {
        if stringValue == "a" { self = .a }
        else if stringValue == "b" { self = .b }
        else if stringValue == "start" { self = .start }
        else if stringValue == "select" { self = .select }
        else if stringValue == "menu" { self = .menu }
        else if stringValue == "up" { self = .up }
        else if stringValue == "down" { self = .down }
        else if stringValue == "left" { self = .left }
        else if stringValue == "right" { self = .right }
        else if stringValue == "flex" { self = .flex }
        else { return nil }
    }
}

struct GG: DeltaCoreProtocol {
    /// Set from the playing game. BlastEm's 2-button read is not PicoDrive's SMS order.
    static var isBlastEmCore: Bool = false

    static let core = GG()
    
    var name: String { "GG" }
    var identifier: String { "com.aoshuang.GGCore" }
    
    var gameType: GameType { GameType.gg }
    var gameInputType: Input.Type { GGGameInput.self }
    var allInputs: [Input] { PSPGameInput.allCases }
    var gameSaveFileExtension: String { "srm" }
        
    
    let videoFormat = VideoFormat(format: .bitmap(.rgb565), dimensions: CGSize(width: 160, height: 144))
    
    var supportedCheatFormats: Set<CheatFormat> {
        let gameGenieFormat = CheatFormat(name: NSLocalizedString("Game Genie", comment: ""), format: "XXX-YYY-ZZZ", type: .gameGenie)
        return [gameGenieFormat]
    }
    
    var emulatorBridge: EmulatorBridging { GGEmulatorBridge.shared }
        
    private init()
    {
    }
}


class GGEmulatorBridge : EmulatorBridgeBase {
    static let shared = GGEmulatorBridge()

    private var thumbstickPosition: CGPoint = .zero

    override func activateInput(_ input: Int, value: Double, playerIndex: Int) {
        guard playerIndex >= 0 else { return }
        if let gameInput = GGGameInput(rawValue: input),
            let libretroButton = gameInputToCoreInput(gameInput: gameInput) {
#if DEBUG
Log.debug("🎮 \(objectInfo(self)) 点击了:\(gameInput)")
#endif
            LibretroCore.sharedInstance().press(libretroButton, playerIndex: UInt32(playerIndex))
        }
    }
    
    func gameInputToCoreInput(gameInput: GGGameInput) -> LibretroButton? {
        // PicoDrive: RetroPad A = button 2, RetroPad B = button 1, Start = start.
        // BlastEm's TH1 read: RetroPad A = button 1, RetroPad R = button 2.
        // Game Gear start is still RetroPad Start.
        if GG.isBlastEmCore {
            if gameInput == .a { return .R1 }
            else if gameInput == .b { return .A }
            else if gameInput == .start { return .start }
            else if gameInput == .select { return .select }
            else if gameInput == .up { return .up }
            else if gameInput == .down { return .down }
            else if gameInput == .left { return .left }
            else if gameInput == .right { return .right }
            return nil
        }
        if gameInput == .a { return .A }
        else if gameInput == .b { return .B }
        else if gameInput == .start { return .start }
        else if gameInput == .select { return .select }
        else if gameInput == .up { return .up }
        else if gameInput == .down { return .down }
        else if gameInput == .left { return .left }
        else if gameInput == .right { return .right }
        return nil
    }
    
    override func deactivateInput(_ input: Int, playerIndex: Int) {
        if let gameInput = GGGameInput(rawValue: input),
            let libretroButton = gameInputToCoreInput(gameInput: gameInput) {
            LibretroCore.sharedInstance().release(libretroButton, playerIndex: UInt32(playerIndex))
        }
    }
}
