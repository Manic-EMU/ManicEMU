//
//  Application.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/5/13.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import ObjectiveC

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
        #if !os(tvOS)
        // iPad still runs a UIKit focus movement for arrows and Select. FocusKit already handled the
        // same edge. Drop the UIPress copy so the focus map is not rebuilt over the carousel.
        // Text editing keeps the presses: the caret and the software keyboard need them.
        if UIDevice.isPad,
           let pressEvent = event as? UIPressesEvent,
           ExternalInputDispatch.sink == .focusKit,
           !FocusSystem.shared.isEditingText,
           FocusPadBridge.consumes(pressEvent) {
            return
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
    
}

#if !os(tvOS)
/// iPad builds a UIKit focus map for controller and keyboard arrows. FocusKit already moves the highlight,
/// and that second search walks every full-bleed carousel card. Same rule as tvOS: app views stay out of
/// the system focus engine. Alerts and the system keyboard still participate.
enum FocusPadBridge {
    private static var installed = false

    static func install() {
        guard UIDevice.isPad, !installed else { return }
        installed = true
        let classes: [AnyClass] = [UIView.self, UIControl.self, UICollectionViewCell.self, UITableViewCell.self]
        for cls in classes {
            disableSystemFocus(on: cls)
        }
        // Stop the movement search at the cell. Carousel cells share one full-bleed frame, so a left/right
        // search otherwise visits every cover, label, and image on the card.
        skipAppCellFocusSearch(on: UICollectionViewCell.self)
        skipAppCellFocusSearch(on: UITableViewCell.self)
    }

    /// Arrows and Select are FocusKit keys. Other presses (characters, shortcuts) still reach UIKit.
    static func consumes(_ event: UIPressesEvent) -> Bool {
        event.allPresses.contains { press in
            switch press.type {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .select:
                return true
            default:
                return false
            }
        }
    }

    /// Subclass override only. Replacing `UIView`'s method would also hide alerts and the keyboard.
    private static func skipAppCellFocusSearch(on cls: AnyClass) {
        let selector = NSSelectorFromString("_isEligibleForFocusInteraction")
        guard let inherited = class_getInstanceMethod(cls, selector) else { return }
        let encoding = method_getTypeEncoding(inherited)
        let inheritedIMP = method_getImplementation(inherited)
        typealias Function = @convention(c) (AnyObject, Selector) -> Bool
        let inheritedCall = unsafeBitCast(inheritedIMP, to: Function.self)
        let block: @convention(block) (UIView) -> Bool = { view in
            guard view.fk_pad_allowsSystemFocus else { return false }
            return inheritedCall(view, selector)
        }
        let implementation = imp_implementationWithBlock(block)
        if class_addMethod(cls, selector, implementation, encoding) { return }
        guard let own = class_getInstanceMethod(cls, selector), own != inherited else { return }
        method_setImplementation(own, implementation)
    }

    /// Classes that implement `canBecomeFocused` keep their own copy.
    private static func disableSystemFocus(on cls: AnyClass) {
        let selector = #selector(getter: UIView.canBecomeFocused)
        guard implements(cls, selector), let method = class_getInstanceMethod(cls, selector) else { return }
        let block: @convention(block) (UIView) -> Bool = { view in
            view.fk_pad_allowsSystemFocus
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func implements(_ cls: AnyClass, _ selector: Selector) -> Bool {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(cls, &count) else { return false }
        defer { free(methods) }
        for index in 0..<Int(count) where method_getName(methods[index]) == selector {
            return true
        }
        return false
    }
}

extension UIView {
    /// Alerts stay on UIKit focus. Controls inside the system keyboard stay focusable.
    /// Plain views only walk the responder chain; the class-name test runs for controls and cells.
    fileprivate var fk_pad_allowsSystemFocus: Bool {
        let keepsSystemFocus = self is UIControl || self is UICollectionViewCell || self is UITableViewCell
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIAlertController { return true }
            if keepsSystemFocus, fk_pad_isSystemTextInput(current) { return true }
            responder = current.next
        }
        if keepsSystemFocus, let window = self.window, fk_pad_isSystemTextInput(window) { return true }
        return false
    }
}

private enum PadSystemTextInputClassCache {
    static var flags: [ObjectIdentifier: Bool] = [:]
}

private func fk_pad_isSystemTextInput(_ responder: UIResponder) -> Bool {
    let cls: AnyClass = type(of: responder)
    let id = ObjectIdentifier(cls)
    if let cached = PadSystemTextInputClassCache.flags[id] { return cached }
    let name = class_getName(cls)
    let isSystemText = strstr(name, "UISystemInput") != nil
        || strstr(name, "UIInputSet") != nil
        || strstr(name, "UIKeyboard") != nil
        || strstr(name, "UITextEffects") != nil
        || strstr(name, "UIRemoteKeyboard") != nil
    PadSystemTextInputClassCache.flags[id] = isSystemText
    return isSystemText
}
#endif

private extension ManicApplication {
    func shouldForwardPressesToUIKit(_ presses: Set<UIPress>) -> Bool {
        #if os(tvOS)
        // System focus and the Menu button depend on UIKit receiving every press.
        return true
        #else
        let hasKeyboardKey = presses.contains { $0.key != nil }
        return hasKeyboardKey && FocusSystem.shared.isEditingText
        #endif
    }
    
}
