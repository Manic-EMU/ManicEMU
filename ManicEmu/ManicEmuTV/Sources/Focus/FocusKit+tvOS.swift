//
//  FocusKit+tvOS.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import ObjectiveC

/// Keeps UIKit's focus engine out of app navigation. Movement, highlight and confirm all stay in FocusKit.
/// The Siri Remote and game controllers already arrive as `GameController` edges (`up`/`a`/`b`/…), which
/// `FocusKeyObserver` turns into `FocusKey`. System alerts still use UIKit focus.
enum FocusTVBridge {
    private static var installed = false
    
    static func install() {
        guard !installed else { return }
        installed = true
        let classes: [AnyClass] = [UIView.self, UIControl.self, UICollectionViewCell.self, UITableViewCell.self]
        for cls in classes {
            disableSystemFocus(on: cls)
        }
        // The focus map walks every descendant. App cells are not system-focusable, so stop at the cell
        // instead of visiting each label, icon, and stack on every scroll.
        skipAppCellFocusSearch(on: UICollectionViewCell.self)
        skipAppCellFocusSearch(on: UITableViewCell.self)
    }
    
    /// Adds a subclass override. Replacing the inherited `UIView` method would also skip alerts and the keyboard.
    private static func skipAppCellFocusSearch(on cls: AnyClass) {
        let selector = NSSelectorFromString("_isEligibleForFocusInteraction")
        guard let inherited = class_getInstanceMethod(cls, selector) else { return }
        let encoding = method_getTypeEncoding(inherited)
        let inheritedIMP = method_getImplementation(inherited)
        typealias Function = @convention(c) (AnyObject, Selector) -> Bool
        let inheritedCall = unsafeBitCast(inheritedIMP, to: Function.self)
        let block: @convention(block) (UIView) -> Bool = { view in
            guard view.fk_tv_allowsSystemFocus else { return false }
            return inheritedCall(view, selector)
        }
        let implementation = imp_implementationWithBlock(block)
        if class_addMethod(cls, selector, implementation, encoding) { return }
        guard let own = class_getInstanceMethod(cls, selector), own != inherited else { return }
        method_setImplementation(own, implementation)
    }
    
    /// Classes that implement `canBecomeFocused` keep their own copy. Replacing an inherited method would
    /// change the superclass for every UIKit control, including system alerts.
    private static func disableSystemFocus(on cls: AnyClass) {
        let selector = #selector(getter: UIView.canBecomeFocused)
        guard implements(cls, selector), let method = class_getInstanceMethod(cls, selector) else { return }
        let block: @convention(block) (UIView) -> Bool = { view in
            view.fk_tv_allowsSystemFocus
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
    /// System alerts are not FocusKit pages. Their buttons keep UIKit focus so the remote can activate them.
    /// Controls inside the system text UI stay focusable so the remote and controllers can move between keys.
    ///
    /// UIKit calls this from `canBecomeFocused` for every view while rebuilding the focus map, including
    /// each frame a collection view scrolls. The text-UI test is a class-name lookup and only runs for
    /// controls and cells; a plain view only walks the responder chain for an alert.
    fileprivate var fk_tv_allowsSystemFocus: Bool {
        let keepsSystemFocus = self is UIControl || self is UICollectionViewCell || self is UITableViewCell
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIAlertController { return true }
            if keepsSystemFocus, fk_isSystemTextInput(current) { return true }
            responder = current.next
        }
        if keepsSystemFocus, let window = self.window, fk_isSystemTextInput(window) { return true }
        return false
    }
}

/// Class names that host the tvOS keyboard. The answer does not change for a class, so the
/// grapheme search in `String.contains` is not repeated on the focus-map hot path.
private enum SystemTextInputClassCache {
    static var flags: [ObjectIdentifier: Bool] = [:]
}

private func fk_isSystemTextInput(_ responder: UIResponder) -> Bool {
    let cls: AnyClass = type(of: responder)
    let id = ObjectIdentifier(cls)
    if let cached = SystemTextInputClassCache.flags[id] { return cached }
    let name = class_getName(cls)
    let isSystemText = strstr(name, "UISystemInput") != nil
        || strstr(name, "UIInputSet") != nil
        || strstr(name, "UIKeyboard") != nil
        || strstr(name, "UITextEffects") != nil
        || strstr(name, "UIRemoteKeyboard") != nil
    SystemTextInputClassCache.flags[id] = isSystemText
    return isSystemText
}

/// Tracks the system text UI. FocusKit drops the UIPress copies of Select and the arrows;
/// the tvOS keyboard only hears those presses, so they must be delivered while this is active.
enum TVTextEntry {
    private(set) static var isActive = false
    private static var depth = 0
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        TVInputContrast.install()
        let center = NotificationCenter.default
        let names = [
            UITextField.textDidBeginEditingNotification,
            UITextView.textDidBeginEditingNotification,
            UITextField.textDidEndEditingNotification,
            UITextView.textDidEndEditingNotification
        ]
        for name in names {
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                let began = note.name == UITextField.textDidBeginEditingNotification
                    || note.name == UITextView.textDidBeginEditingNotification
                if let textField = note.object as? UITextField {
                    if began {
                        TVInputContrast.apply(to: textField)
                    } else {
                        TVInputContrast.restore(textField)
                    }
                }
                if began {
                    depth += 1
                    guard !isActive else { return }
                    isActive = true
                    PlayViewController.setTVGameControllerUserInteractionForTextEntry(true)
                } else {
                    depth = max(0, depth - 1)
                    guard depth == 0 else { return }
                    // A following field may begin editing in this same turn. Decide after that.
                    DispatchQueue.main.async {
                        guard depth == 0, isActive else { return }
                        isActive = false
                        PlayViewController.setTVGameControllerUserInteractionForTextEntry(false)
                    }
                }
            }
        }
    }
}

/// The system input page is a dark surface.
/// Entered text uses `textColor`. An empty field uses the placeholder, and tvOS resets that
/// color from the current interface style when editing begins. A light style resolves it to a
/// dim dark gray, which disappears on the black page. Entered text stays readable because it
/// never takes that path.
/// While editing, force the dark keyboard palette and keep the placeholder light.
/// Form colors are put back when editing ends.
private enum TVInputContrast {
    private static var backupKey: UInt8 = 0
    private static var pushedKey: UInt8 = 0
    private static var isApplyingPlaceholder = false
    private static let placeholderColor = UIColor.white

    private final class Backup: NSObject {
        let textColor: UIColor?
        let attributedPlaceholder: NSAttributedString?
        let keyboardAppearance: UIKeyboardAppearance
        let interfaceStyle: UIUserInterfaceStyle
        init(textColor: UIColor?,
             attributedPlaceholder: NSAttributedString?,
             keyboardAppearance: UIKeyboardAppearance,
             interfaceStyle: UIUserInterfaceStyle) {
            self.textColor = textColor
            self.attributedPlaceholder = attributedPlaceholder
            self.keyboardAppearance = keyboardAppearance
            self.interfaceStyle = interfaceStyle
        }
    }

    static func install() {
        swizzle(UITextField.self,
                #selector(UITextField.becomeFirstResponder),
                #selector(UITextField.tv_contrast_becomeFirstResponder))
        swizzle(UITextField.self,
                #selector(UITextField.layoutSubviews),
                #selector(UITextField.tv_contrast_layoutSubviews))
    }

    static func apply(to textField: UITextField) {
        guard !isSystemField(textField) else { return }
        if objc_getAssociatedObject(textField, &backupKey) == nil {
            let backup = Backup(textColor: textField.textColor,
                                attributedPlaceholder: textField.attributedPlaceholder,
                                keyboardAppearance: textField.keyboardAppearance,
                                interfaceStyle: textField.overrideUserInterfaceStyle)
            objc_setAssociatedObject(textField, &backupKey, backup, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        // Dark palette: the empty prompt resolves `placeholderText` from this style.
        textField.overrideUserInterfaceStyle = .dark
        textField.keyboardAppearance = .dark
        textField.textColor = .white
        reapplyPlaceholder(textField)
    }

    /// Placeholder only. Setting `textColor` makes tvOS schedule another placeholder reset.
    static func reapplyPlaceholder(_ textField: UITextField) {
        guard !isApplyingPlaceholder else { return }
        guard objc_getAssociatedObject(textField, &backupKey) != nil else { return }
        guard !isSystemField(textField) else { return }
        let label = placeholderLabel(in: textField)
        let attributesNeedColor = placeholderForegroundNeedsColor(textField)
        let labelNeedsColor = label.map { $0.alpha < 0.99 || !isOpaqueWhite($0.textColor) } ?? false
        let pushed = objc_getAssociatedObject(textField, &pushedKey) != nil
        guard attributesNeedColor || labelNeedsColor || !pushed else { return }
        isApplyingPlaceholder = true
        defer { isApplyingPlaceholder = false }
        if attributesNeedColor, let placeholder = contrastedPlaceholder(for: textField) {
            textField.attributedPlaceholder = placeholder
        }
        if !pushed || attributesNeedColor || labelNeedsColor {
            setPrivatePlaceholderColor(textField)
            objc_setAssociatedObject(textField, &pushedKey, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if labelNeedsColor, let label {
            label.alpha = 1
            label.textColor = placeholderColor
        }
    }

    static func restore(_ textField: UITextField) {
        guard let backup = objc_getAssociatedObject(textField, &backupKey) as? Backup else { return }
        objc_setAssociatedObject(textField, &backupKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(textField, &pushedKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        textField.overrideUserInterfaceStyle = backup.interfaceStyle
        textField.keyboardAppearance = backup.keyboardAppearance
        textField.textColor = backup.textColor
        textField.attributedPlaceholder = backup.attributedPlaceholder
        // Changing textColor makes tvOS replace the placeholder again on a later pass.
        let placeholder = backup.attributedPlaceholder
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                guard !textField.isFirstResponder else { return }
                textField.attributedPlaceholder = placeholder
            }
        }
    }

    private static func swizzle(_ cls: AnyClass, _ original: Selector, _ swizzled: Selector) {
        guard let swizzledMethod = class_getInstanceMethod(cls, swizzled),
              let originalMethod = class_getInstanceMethod(cls, original) else { return }
        if classImplements(cls, original) {
            method_exchangeImplementations(originalMethod, swizzledMethod)
        } else {
            let didAdd = class_addMethod(cls, original,
                                         method_getImplementation(swizzledMethod),
                                         method_getTypeEncoding(swizzledMethod))
            if didAdd {
                class_replaceMethod(cls, swizzled,
                                    method_getImplementation(originalMethod),
                                    method_getTypeEncoding(originalMethod))
            }
        }
    }

    private static func contrastedPlaceholder(for textField: UITextField) -> NSAttributedString? {
        let source = textField.attributedPlaceholder
        let string: String
        if let source, source.length > 0 {
            string = source.string
        } else {
            string = textField.placeholder ?? ""
        }
        guard !string.isEmpty else { return nil }
        let result = NSMutableAttributedString(string: string)
        let range = NSRange(location: 0, length: (string as NSString).length)
        if let source, source.length > 0 {
            source.attributes(at: 0, effectiveRange: nil).forEach { key, value in
                if key != .foregroundColor {
                    result.addAttribute(key, value: value, range: range)
                }
            }
        } else if let font = textField.font {
            result.addAttribute(.font, value: font, range: range)
        }
        result.addAttribute(.foregroundColor, value: placeholderColor, range: range)
        return result
    }

    private static func placeholderForegroundNeedsColor(_ textField: UITextField) -> Bool {
        guard let current = textField.attributedPlaceholder, current.length > 0 else {
            return !(textField.placeholder ?? "").isEmpty
        }
        let color = current.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        return !isOpaqueWhite(color)
    }

    private static func isOpaqueWhite(_ color: UIColor?) -> Bool {
        color?.isEqual(placeholderColor) == true
    }

    /// The full-screen prompt reads this private color when the field is empty.
    /// `attributedPlaceholder` alone is replaced by the style-based default.
    private static func setPrivatePlaceholderColor(_ textField: UITextField) {
        let selector = NSSelectorFromString("setPlaceholderColor:")
        guard let method = class_getInstanceMethod(type(of: textField), selector),
              let rawEncoding = method_getTypeEncoding(method) else { return }
        let encoding = String(cString: rawEncoding)
        // Object argument, not a CGFloat setter that happens to return void.
        guard encoding.hasPrefix("v"), encoding.contains("@16") || encoding.contains("@12") else { return }
        textField.perform(selector, with: placeholderColor)
    }

    private static func placeholderLabel(in textField: UITextField) -> UILabel? {
        let name = "_placeholderLabel"
        if let ivar = class_getInstanceVariable(UITextField.self, name),
           let label = object_getIvar(textField, ivar) as? UILabel {
            return label
        }
        let selector = NSSelectorFromString(name)
        guard textField.responds(to: selector) else { return nil }
        return textField.perform(selector)?.takeUnretainedValue() as? UILabel
    }

    private static func isSystemField(_ textField: UITextField) -> Bool {
        var responder: UIResponder? = textField
        while let current = responder {
            if fk_isSystemTextInput(current) { return true }
            responder = current.next
        }
        if let window = textField.window, fk_isSystemTextInput(window) { return true }
        return false
    }

    private static func classImplements(_ cls: AnyClass, _ selector: Selector) -> Bool {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(cls, &count) else { return false }
        defer { free(methods) }
        for index in 0..<Int(count) where method_getName(methods[index]) == selector {
            return true
        }
        return false
    }
}

extension UITextField {
    @objc fileprivate func tv_contrast_becomeFirstResponder() -> Bool {
        TVInputContrast.apply(to: self)
        let accepted = tv_contrast_becomeFirstResponder()
        if !accepted {
            TVInputContrast.restore(self)
        } else {
            // tvOS resets the placeholder after focus lands. Put the light color back
            // once that pass has finished, without touching textColor again.
            let field = self
            DispatchQueue.main.async {
                guard field.isFirstResponder else { return }
                TVInputContrast.reapplyPlaceholder(field)
            }
        }
        return accepted
    }

    @objc fileprivate func tv_contrast_layoutSubviews() {
        tv_contrast_layoutSubviews()
        guard isFirstResponder else { return }
        TVInputContrast.reapplyPlaceholder(self)
    }
}
