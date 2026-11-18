//
//  Application.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/5/13.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

class ManicApplication: UIApplication {
    //Keyboard events are now uniformly captured by DeltaCore's KeyboardGameController (GCKeyboard),
    //and the private API path via handleKeyUIEvent is no longer used.
    
    override func sendEvent(_ event: UIEvent) {
        #if os(tvOS)
        // Directions and Select are already FocusKeys from GameController. Drop the UIPress copies so UIKit
        // focus does not move or activate anything. Menu stays here: consumed cancels inside the app, otherwise
        // the system leaves to the Apple TV home screen.
        if let pressEvent = event as? UIPressesEvent {
            // FocusKit owns Menu as cancel whenever sink is .focusKit (including overlays while PlayVC
            // is still presented). Only gameplay opens the in-game menu from Menu.
            if ExternalInputDispatch.sink == .focusKit, dropFocusKitPresses(pressEvent) {
                return
            }
            // Menu/PlayPause are UIPress-only on the Siri Remote. UIKit would dismiss the presented
            // PlayVC inside super.sendEvent; swallow while gaming/mapping. Gameplay Menu → in-game menu.
            if pressEvent.allPresses.contains(where: { $0.type == .menu || $0.type == .playPause }),
               PlayViewController.isGaming || ControllerMappingViewController.isCapturingInput {
                // Menu while the keyboard is up only dismisses text entry. Forwarding it would pop PlayVC.
                if TVTextEntry.isActive {
                    if pressEvent.allPresses.contains(where: { $0.type == .menu && ($0.phase == .ended || $0.phase == .cancelled) }) {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    return
                }
                if ExternalInputDispatch.sink == .gameplay,
                   pressEvent.allPresses.contains(where: { $0.type == .menu && $0.phase == .began }) {
                    PlayViewController.handleTVSystemMenuPress()
                }
                return
            }
        }
        #endif
        // Siri Remote touch-surface events are indirect touches, not a switch to touch input.
        #if !os(tvOS)
        // When the user touches the screen, it signals a switch to touch-based interaction, removing FocusKit's current focus (the position is remembered and can be restored with the arrow keys).
        if event.type == .touches,
           let touches = event.allTouches,
           touches.contains(where: { $0.phase == .began }) {
            // sendEvent runs before the control's keyDown. Clearing focus here makes the
            // following direction key only restore the remembered item, so a tap never moves.
            // A held direction still repeats after this, which is why a long press navigates.
            let began = touches.filter { $0.phase == .began }
            let tabletopControl: Bool = {
                guard #available(iOS 27.1, tvOS 27.1, *) else { return false }
                return !began.isEmpty && began.allSatisfy(DuoTabletopKit.isTabletopControlTouch)
            }()
            if !tabletopControl {
                FocusSystem.shared.userDidTouchScreen()
            }
        }
        #endif
        super.sendEvent(event)
    }
    
    
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        #if os(tvOS)
        if TVTextEntry.isActive {
            super.pressesBegan(presses, with: event)
            return
        }
        #endif
        if let event, PlayViewController.isGaming,
            let gameType = PlayViewController.currentGameType,
           (gameType.supportsKeyboardSkin || gameType == .symbian) {
            for press in presses {
                LibretroCore.sharedInstance().handle(press, with: event, down: true)
            }
            super.pressesBegan(presses, with: event)
            return
        }
        // Gamepad UIPress on iPad drives system focus on the main thread (Metal hitch).
        // Keyboard keys while typing must still reach the text field.
        if shouldForwardPressesToUIKit(presses) {
            super.pressesBegan(presses, with: event)
        }
    }
    
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        #if os(tvOS)
        if TVTextEntry.isActive {
            super.pressesEnded(presses, with: event)
            return
        }
        #endif
        if let event, PlayViewController.isGaming,
            let gameType = PlayViewController.currentGameType,
           (gameType.supportsKeyboardSkin || gameType == .symbian) {
            for press in presses {
                LibretroCore.sharedInstance().handle(press, with: event, down: false)
            }
            super.pressesEnded(presses, with: event)
            return
        }
        if shouldForwardPressesToUIKit(presses) {
            super.pressesEnded(presses, with: event)
        }
    }
    
    #if os(tvOS)
    /// Returns true when UIKit must not see this press.
    private func dropFocusKitPresses(_ event: UIPressesEvent) -> Bool {
        let presses = event.allPresses
        if presses.contains(where: { $0.type == .menu }) {
            // First Menu press leaves the keyboard. The page underneath stays for the next press.
            if TVTextEntry.isActive {
                let ended = presses.contains { $0.type == .menu && ($0.phase == .ended || $0.phase == .cancelled) }
                if ended {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                return true
            }
            let began = presses.contains { $0.type == .menu && $0.phase == .began }
            let ended = presses.contains { $0.type == .menu && ($0.phase == .ended || $0.phase == .cancelled) }
            if began, FocusSystem.shared.willConsumeCancelPress() { return true }
            if ended, FocusSystem.shared.handleCancelPress() { return true }
            return false
        }
        // The system keyboard moves and confirms with these presses. Swipes are touches and already pass through.
        if TVTextEntry.isActive,
           presses.contains(where: { press in
               switch press.type {
               case .upArrow, .downArrow, .leftArrow, .rightArrow, .select: return true
               default: return false
               }
           }) {
            return false
        }
        return presses.contains { (press: UIPress) in
            switch press.type {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .playPause: return true
            default: return false
            }
        }
    }
    #endif
    
    private func shouldForwardPressesToUIKit(_ presses: Set<UIPress>) -> Bool {
        #if os(tvOS)
        // System focus and the Menu button depend on UIKit receiving every press.
        return true
        #else
        let hasKeyboardKey = presses.contains { $0.key != nil }
        return hasKeyboardKey && FocusSystem.shared.isEditingText
        #endif
    }
    
}
