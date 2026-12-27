// SPDX-License-Identifier: AGPL-3.0-or-later
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
import Foundation
#if os(watchOS)
import SwiftUI
#else
import UIKit
#endif

/// Only the current screen owns actionable controls. Resolve fresh targets after every transition.
@MainActor
final class ManicDebugUI {
    static let shared = ManicDebugUI()
    typealias Payload = [String: Any]

    struct Step: Decodable {
        let action: String
        let target: String?
        let value: String?
        let timeoutMS: Int?

        var valid: Bool {
            guard (100...15000).contains(timeoutMS ?? 4000), (value?.count ?? 0) <= 256,
                  (target?.count ?? 0) <= 256 else { return false }
            if value != nil && !["wait", "assert", "slider", "select", "search"].contains(action) { return false }
            switch action {
            case "back", "screenshot": return target == nil && value == nil
            case "key": return ["up", "down", "left", "right", "a", "b"].contains(target ?? "")
            case "wait", "assert", "tap", "toggle", "longPress", "scroll", "focus", "select":
                return target?.isEmpty == false
            case "search", "slider": return target?.isEmpty == false && value != nil
            default: return false
            }
        }
    }

    struct Control {
        let id: String
        let title: String
        let kind: String
        let value: String?
        let visible: Bool
        let enabled: Bool
        let focused: Bool
        let actions: [String]
        let perform: (Step) -> Bool

        init(_ id: String, _ title: String, _ kind: String, value: String? = nil,
             visible: Bool = true, enabled: Bool = true, focused: Bool = false,
             actions: [String] = ["tap"], perform: @escaping (Step) -> Bool = { _ in false }) {
            self.id = id
            self.title = String(title.prefix(160))
            self.kind = kind
            self.value = value.map { String($0.prefix(256)) }
            self.visible = visible
            self.enabled = enabled
            self.focused = focused
            self.actions = actions
            self.perform = perform
        }

        var json: Payload {
            var row: Payload = ["id": id, "title": title, "kind": kind, "visible": visible,
                                "enabled": enabled, "focused": focused, "actions": actions]
            row["value"] = value
            return row
        }
    }

    final class Screen {
        var page: String
        var controls = [Control]()
        var ready = true
        var key: ((String) -> Bool)?
        var back: (() -> Bool)?
        var image: (() -> Data?)?
        var context: String?
        init(_ page: String) { self.page = page }

        func describe(_ query: String? = nil) -> Payload {
            let matches = controls.filter {
                guard let query, !query.isEmpty else { return true }
                return $0.id.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query)
            }
            var data: Payload = ["page": page, "ready": ready, "count": matches.count,
                                 "controls": matches.prefix(160).map(\.json), "truncated": matches.count > 160]
            data["context"] = context
            data["canGoBack"] = back != nil || key != nil
            data["canCapture"] = image != nil
            data["focus"] = controls.first(where: \.focused)?.id
            return data
        }
    }

#if os(watchOS)
    var watchEnabled = false {
        didSet { if !watchEnabled { watchPages.removeAll() } }
    }
    private var watchPages: [UUID: (priority: Int, read: () -> Screen)] = [:]
#endif
    private var job = ""
    private var steps = [Step]()
    private var position = 0
    private var due: TimeInterval = 0
    private var started: TimeInterval = 0
    private var eligible: TimeInterval = 0
    private var receipt: Payload = [:]
    private var evidence: Data?
    private var trace = [Payload]()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var running: Bool { !steps.isEmpty }

    func snapshot(query: String?) -> Payload { screen().describe(query) }

    func run(_ plan: [Step], id: String) -> Payload {
        guard !running, (1...64).contains(plan.count), plan.allSatisfy(\.valid),
              plan.filter({ $0.action == "screenshot" }).count <= 1 else {
            return ["error": "Busy or invalid UI batch"]
        }
        clear()
        job = id
        steps = plan
        position = 0
        started = now
        eligible = now
        due = 0
        return ["job": job, "count": steps.count]
    }

    func result(_ id: String?) -> Payload {
        guard !job.isEmpty, id == job else { return ["error": "Unknown UI job"] }
        if running { return ["job": job, "state": "running", "completed": position] }
        var response = receipt
        response["jpeg"] = evidence?.base64EncodedString()
        return response
    }

    func cancel() {
        if running { finish("cancelled", nil) }
    }

    func clear() {
        steps.removeAll()
        trace.removeAll()
        receipt.removeAll()
        evidence = nil
        job = ""
    }

    private func finish(_ state: String, _ current: Screen?, _ reason: String? = nil) {
        receipt = ["job": job, "state": state, "completed": position, "count": steps.count,
                   "trace": trace, "elapsedMS": Int((now - started) * 1000)]
        receipt["screen"] = current?.describe()
        if let reason {
            receipt["reason"] = reason
            receipt["failedStep"] = position + 1
            evidence = current?.image?()
        }
        steps.removeAll()
    }

    func tick(active: Bool) {
        guard running else { return }
        guard active else { cancel(); return }
        guard now >= eligible else { return }
        let current = screen()
        if position == steps.count { finish("completed", current); return }
        let step = steps[position]
        if due == 0 { due = now + Double(step.timeoutMS ?? 4000) / 1000 }
        if now > due && step.action != "wait" {
            finish("failed", current, "Deadline for step expired")
            return
        }
        guard now - started < 90 else { finish("failed", current, "Batch deadline"); return }
        func retry(_ message: String) {
            if now >= due || step.action == "assert" { finish("failed", current, message) }
        }
        guard current.ready else { retry("Screen unavailable or in transition"); return }
        let target = step.target ?? ""
        let check = step.action == "assert" || step.action == "wait"
        var ok = false
        if step.action == "key" || step.action == "back" {
            if step.action == "back", let back = current.back {
                ok = back()
            } else {
                ok = current.key?(step.action == "back" ? "b" : target) == true
            }
        } else if step.action == "screenshot" {
            evidence = current.image?()
            ok = evidence != nil
        } else if check && ["page", "focus", "context"].contains(target) {
            let value = target == "page" ? current.page : (target == "context" ? current.context : current.controls.first(where: \.focused)?.id)
            guard let expected = step.value, value == expected else {
                retry("Expected \(target)=\(step.value ?? ""), found \(value ?? "none")")
                return
            }
            ok = true
        } else {
            var matches = current.controls.filter { $0.id == target }
            if matches.isEmpty { matches = current.controls.filter { $0.title == target } }
            if matches.count > 1 { finish("failed", current, "Ambiguous target \(target)"); return }
            if check && step.value == "absent" {
                guard matches.isEmpty else { retry("Still present: \(target)"); return }
                ok = true
            } else {
                guard let control = matches.first else { retry("Missing \(target)"); return }
                if check {
                    switch step.value {
                    case nil, "present": ok = true
                    case "visible": ok = control.visible
                    case "enabled": ok = control.enabled
                    case "disabled": ok = !control.enabled
                    case "focused": ok = control.focused
                    default:
                        if control.kind == "slider", let a = Double(step.value ?? ""), let b = Double(control.value ?? "") {
                            ok = abs(a - b) < 0.0001
                        } else {
                            ok = step.value == control.value
                        }
                    }
                    guard ok else { retry("Expected \(target)=\(step.value ?? ""), found \(control.value ?? "none")"); return }
                } else {
                    guard control.enabled || step.action == "scroll" else { retry("Disabled: \(target)"); return }
                    guard control.actions.contains(step.action) else {
                        finish("failed", current, "Unsupported \(step.action) on \(target)")
                        return
                    }
                    ok = control.perform(step)
                }
            }
        }
        // A callback may have synchronously deactivated the app. Never repeat a dispatched action.
        guard running else { return }
        guard ok else { finish("failed", current, "Rejected \(step.action) on \(target)"); return }
        trace.append(["step": position + 1, "action": step.action, "page": current.page,
                      "ms": Int((now - started) * 1000)])
        position += 1
        due = 0
        eligible = now + (check ? 0 : 0.18)
    }
}

#if !os(watchOS)
private extension ManicDebugUI {
    func screen() -> Screen {
        let system = FocusSystem.shared
        let context = system.isEnabled ? system.currentContext : nil
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }
            .flatMap { $0.windows }.filter { $0.isKeyWindow && !$0.isHidden }
        let unavailable = Screen("unavailable")
        unavailable.ready = false
        guard windows.count == 1, let window = windows.first, var controller = window.rootViewController else {
            return unavailable
        }
        while let top = controller.presentedViewController { controller = top }
        if let alert = controller as? UIAlertController {
            let page = Screen("alert")
            page.context = alert.title
            for (index, action) in alert.actions.enumerated() {
                page.controls.append(Control("alert.\(index)", action.title ?? "", "alertAction",
                                             enabled: action.isEnabled, actions: []))
            }
            return page
        }
        guard !controller.isBeingDismissed, !controller.isBeingPresented,
              let host = controller.viewIfLoaded, host.window === window else { return unavailable }
        let result = Screen(String(describing: type(of: controller)))
        if let overlay = context?.rootView?.window, overlay !== window, overlay.windowScene === window.windowScene,
           overlay.windowLevel.rawValue >= window.windowLevel.rawValue, !overlay.isHidden, let context, let root = context.rootView {
            result.page = context.name
            result.context = context.name
            result.key = { key in
                guard system.currentContext === context else { return false }
                system.send(FocusKey(rawValue: key))
                return true
            }
            result.back = { context.performCancel() }
            var visited = Set<ObjectIdentifier>()
            visit(root, path: "overlay", into: result, visited: &visited)
            result.image = { [weak overlay] in self.capture(overlay) }
            return result
        }
        result.context = context?.name
        result.image = { [weak window] in self.capture(window) }
        if let player = PlayViewController.currentPlayViewController, player.viewIfLoaded?.window === window,
           PlayViewController.currentGame?.isInvalidated == false, !player.isPaused, player.presentedViewController == nil {
            result.page = "game"
            result.controls.append(Control("game.menu", "Menu", "button") { _ in player.debugOpenMenu() })
            return result
        }
        var roots = [host]
        if let context, let root = context.rootView, root.window === window,
           controller.presentingViewController == nil || root.isDescendant(of: host) || root === host {
            result.page = context.name
            roots = [root] + context.additionalSearchRoots.filter { $0.window === window }
            result.back = { system.currentContext === context && context.performCancel() }
            result.key = { name in
                guard system.currentContext === context, system.isEnabled else { return false }
                system.send(FocusKey(rawValue: name))
                return true
            }
        } else if let navigation = controller as? UINavigationController, navigation.viewControllers.count > 1 {
            result.key = { $0 == "b" && navigation.popViewController(animated: true) != nil }
        }
        var visited = Set<ObjectIdentifier>()
        for (index, root) in roots.enumerated() {
            visit(root, path: "view.\(index)", into: result, visited: &visited)
        }
        return result
    }

    func capture(_ window: UIWindow?) -> Data? {
        guard let window, !containsSensitiveField(window), !window.bounds.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(1, 720 / max(window.bounds.width, window.bounds.height))
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        var drawn = false
        let data = renderer.jpegData(withCompressionQuality: 0.58) { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        return drawn ? data : nil
    }

    func containsSensitiveField(_ view: UIView) -> Bool {
        if view.isHidden || view.alpha < 0.01 { return false }
        if let field = view as? UITextField, field.isSecureTextEntry { return true }
        if let field = view as? UITextView, field.isSecureTextEntry { return true }
        return view.subviews.contains(where: containsSensitiveField)
    }

    func visible(_ view: UIView) -> Bool {
        guard let window = view.window, !view.bounds.isEmpty else { return false }
        var box = view.convert(view.bounds, to: window)
        var node: UIView? = view
        while let parent = node {
            if parent.isHidden || parent.alpha < 0.01 { return false }
            if parent.clipsToBounds { box = box.intersection(parent.convert(parent.bounds, to: window)) }
            node = parent.superview
        }
        return !window.bounds.intersection(box).isEmpty
    }

    func ancestor<T: UIView>(_ view: UIView, _ type: T.Type) -> T? {
        var next = view.superview
        while let parent = next {
            if let result = parent as? T { return result }
            next = parent.superview
        }
        return nil
    }

    func focused(_ view: UIView?) -> Bool {
        guard let view, let focus = FocusSystem.shared.currentFocusedView else { return false }
        return focus === view || focus.isDescendant(of: view)
    }

    func focus(_ view: UIView) -> Bool {
        let system = FocusSystem.shared
        guard system.isEnabled, system.currentContext?.contains(view) == true, visible(view),
              view.fk_defaultCanFocus || view is UICollectionViewCell else { return false }
        system.focus(view)
        return focused(view)
    }

    func visit(_ view: UIView, path: String, into page: Screen, visited: inout Set<ObjectIdentifier>) {
        guard visited.count < 2500, visited.insert(ObjectIdentifier(view)).inserted, visible(view) else { return }
        let id = view.accessibilityIdentifier ?? path
        if let tabs = view as? HomeTabBar {
            for tab in HomeTabBar.BarSelection.allCases where tab != .imports || HomeTabBar.allowsImport {
                let name = String(describing: tab)
                page.controls.append(Control("tab." + name, name, "tab", value: String(tabs.currentSelection == tab),
                                             actions: ["tap", "select"]) { _ in
                    tabs.currentSelection = tab
                    return tabs.currentSelection == tab
                })
            }
            return
        }
        if let list = view as? ASListPageView { rows(list, prefix: id, into: page) }
        if let list = view as? GameListView {
            page.controls.append(Control("library.search", "Search", "search", actions: ["search"]) { step in
                guard !list.isSelectionMode, let text = step.value else { return false }
                if text.isEmpty { list.stopSearch() } else { list.searchDatas(string: text) }
                return true
            })
        } else if let list = view as? GameListLandscapeView {
            page.controls.append(Control("library.search", "Search", "search", actions: ["search"]) { step in
                guard let text = step.value else { return false }
                list.debugSearch(text)
                return true
            })
        }
        if let collection = view as? UICollectionView {
            let isPage = (collection.delegate as? ASListPageView)?.collectionView === collection
            for path in collection.indexPathsForVisibleItems.sorted() {
                guard let cell = collection.cellForItem(at: path), visible(cell) else { continue }
                let key = id + ".cell.\(path.section).\(path.item)"
                if !isPage { collectionItem(collection, cell, path, key, page) }
                visit(cell.contentView, path: key, into: page, visited: &visited)
            }
            return
        }
        if let button = view as? ASButtonView {
            let attributes = button.button.allAttributes[button.state] ?? button.button.allAttributes[.normal]
            let title = attributes?.title?.attributes?.text
            var actions = ["tap", "focus"]
            if button.didLongPressButton != nil { actions.append("longPress") }
            page.controls.append(Control(id, title ?? view.accessibilityLabel ?? "", "button",
                                         enabled: button.state != .disabled && button.isUserInteractionEnabled,
                                         focused: focused(view), actions: actions) { step in
                if step.action == "focus" { return self.focus(button) }
                if step.action == "longPress", let press = button.didLongPressButton {
                    press(.began)
                    press(.ended)
                    return true
                }
                guard let tap = button.didTapButton else { return false }
                tap()
                return true
            })
            return
        }
        if let toggle = view as? ASSwitchView {
            page.controls.append(Control(id, view.accessibilityLabel ?? "", "switch", value: String(toggle.on),
                                         enabled: toggle.isEnabled, focused: focused(view), actions: ["toggle", "focus"]) { step in
                if step.action == "focus" { return self.focus(toggle) }
                return toggle.fk_performPrimaryAction()
            })
            return
        }
        if let slider = view as? UISlider {
            page.controls.append(Control(id, view.accessibilityLabel ?? "", "slider", value: String(slider.value),
                                         enabled: slider.isEnabled, focused: focused(view), actions: ["slider", "focus"]) { step in
                if step.action == "focus" { return self.focus(slider) }
                guard let text = step.value, let value = Float(text), value.isFinite,
                      value >= slider.minimumValue, value <= slider.maximumValue else { return false }
                slider.value = value
                slider.sendActions(for: .valueChanged)
                slider.sendActions(for: .touchUpInside)
                return true
            })
            return
        }
        if let field = view as? UITextField {
            guard !field.isSecureTextEntry else { return }
            page.controls.append(Control(id, field.placeholder ?? "", "input", enabled: field.isEnabled,
                                         focused: field.isFirstResponder, actions: ["search"]) { step in
                guard let text = step.value else { return false }
                let range = NSRange(location: 0, length: (field.text ?? "").utf16.count)
                guard field.delegate?.textField?(field, shouldChangeCharactersIn: range, replacementString: text) != false else { return false }
                field.text = text
                field.sendActions(for: .editingChanged)
                return true
            })
            return
        }
        if view is UITextView { return }
        if let text = (view as? ASLabelView)?.title ?? (view as? UILabel)?.text, !text.isEmpty,
           ancestor(view, UICollectionViewCell.self) == nil, !view.isFocusable {
            page.controls.append(Control(id, text, "label", actions: []))
            return
        }
        if view.isFocusable || view is UIButton {
            let title = (view as? UIButton)?.currentTitle ?? view.accessibilityLabel ?? ""
            page.controls.append(Control(id, title, String(describing: type(of: view)),
                                         enabled: view.isUserInteractionEnabled && (view as? UIControl)?.isEnabled != false,
                                         focused: FocusSystem.shared.currentFocusedView === view,
                                         actions: ["tap", "focus"]) { step in
                step.action == "focus" ? self.focus(view) : view.fk_performPrimaryAction()
            })
        }
        for (index, child) in view.subviews.enumerated() {
            visit(child, path: "\(id).\(index)", into: page, visited: &visited)
        }
    }

    func collectionItem(_ collection: UICollectionView, _ cell: UICollectionViewCell,
                        _ path: IndexPath, _ fallback: String, _ page: Screen) {
        let grid = collection.delegate as? GameListView
        let landscape = collection.delegate as? GameListLandscapeView
        let game = grid?.debugGame(at: path) ?? landscape?.debugGame(collection, at: path)
        if game?.isInvalidated == true { return }
        let id = game.map { "game." + $0.id } ?? cell.accessibilityIdentifier ?? fallback
        var actions = ["focus", "tap", "select"]
        if game != nil { actions.append("longPress") }
        page.controls.append(Control(id, game?.displayName ?? cell.accessibilityLabel ?? "", game == nil ? "cell" : "game",
                                     value: String(cell.isSelected), enabled: grid?.isSelectionMode != true && cell.isUserInteractionEnabled,
                                     focused: focused(cell), actions: actions) { step in
            guard collection.indexPath(for: cell) == path else { return false }
            if step.action == "focus" { return self.focus(cell) }
            if step.action == "longPress" {
                return grid?.debugLongPress(path) ?? landscape?.debugLongPress(collection, at: path) ?? false
            }
            guard let delegate = collection.delegate, collection.allowsSelection else { return false }
            // Both library lists launch from shouldSelect and return false. Never dispatch twice.
            if delegate.collectionView?(collection, shouldSelectItemAt: path) == false {
                return game != nil && (grid != nil || landscape != nil)
            }
            guard delegate.responds(to: #selector(UICollectionViewDelegate.collectionView(_:didSelectItemAt:))) else { return false }
            delegate.collectionView?(collection, didSelectItemAt: path)
            return true
        })
    }

    func rows(_ list: ASListPageView, prefix: String, into page: Screen) {
        let collection = list.collectionView
        let settings = ancestor(list, SettingsListView.self)
        let options = ancestor(list, GameOptionsView.self)
        if let nav = list.navigation, nav.enableClose {
            page.controls.append(Control(prefix + ".close", "Close", "button") { _ in
                guard let send = list.didActionOccurred else { return false }
                send(.navigation(.tapClose))
                return true
            })
        }
        for (section, group) in list.sections.enumerated() {
            for (item, data) in group.cells.enumerated() {
                guard let normal = data.normalValue else { continue }
                let path = IndexPath(item: item, section: section)
                let styles = normal.styles
                let title = styles.compactMap { $0.titleValue?.0.attributes?.text }.first ?? ""
                let id = settings?.debugSettingID(list, path) ?? options?.debugOptionID(list, path)
                    ?? "\(prefix).row.\(section).\(item)"
                let toggle = styles.compactMap(\.switchValue).first
                let radio = styles.compactMap(\.radioValue).first
                let check = styles.compactMap(\.checkValue).first
                let segment = styles.compactMap(\.segmentValue).first
                let progress = styles.compactMap(\.progressValue).first
                var value = styles.compactMap { $0.chevronValue?.title }.first
                var kind = "row"
                var actions = ["scroll", "focus"]
                if normal.enablePressEffect { actions += ["tap", "select"] }
                if list.debugCanLongPress(path) { actions.append("longPress") }
                if let toggle {
                    kind = "switch"
                    value = String(toggle.state == .on)
                    actions.append("toggle")
                } else if let selected = radio?.isSelected ?? check?.isSelected {
                    kind = "choice"
                    value = String(selected)
                } else if let segment {
                    kind = "segment"
                    value = String(segment.index)
                    actions.append("select")
                } else if let progress {
                    kind = "slider"
                    value = String(progress.value)
                    if case .enabled = progress.interaction { actions.append("slider") }
                }
                let cell = collection.cellForItem(at: path)
                if let cell {
                    if toggle != nil, let view = child(cell, ASSwitchView.self) { value = String(view.on) }
                    if segment != nil, let view = child(cell, ASSegmentView.self) { value = String(view.index) }
                    if progress != nil, let view = child(cell, UISlider.self) { value = String(view.value) }
                }
                page.controls.append(Control(id, title, kind, value: value, visible: cell.map { self.visible($0) } ?? false,
                                             enabled: toggle?.state != .disabled && list.didActionOccurred != nil,
                                             focused: focused(cell), actions: actions) { step in
                    guard section < collection.numberOfSections, item < collection.numberOfItems(inSection: section),
                          !collection.hasUncommittedUpdates else { return false }
                    if cell == nil || step.action == "scroll" {
                        collection.scrollToItem(at: path, at: .centeredVertically, animated: false)
                        collection.layoutIfNeeded()
                    }
                    guard let target = collection.cellForItem(at: path), self.visible(target) else { return false }
                    if step.action == "scroll" { return true }
                    if step.action == "focus" { return self.focus(target) }
                    guard let send = list.didActionOccurred, target.isUserInteractionEnabled else { return false }
                    switch step.action {
                    case "longPress":
                        guard list.debugCanLongPress(path) else { return false }
                        send(.longPress(indexPath: path))
                    case "toggle":
                        guard let control = self.child(target, ASSwitchView.self), control.isEnabled else { return false }
                        return control.fk_performPrimaryAction()
                    case "slider":
                        guard let slider = self.child(target, UISlider.self), slider.isEnabled,
                              let number = Float(step.value ?? ""), number.isFinite,
                              number >= slider.minimumValue, number <= slider.maximumValue else { return false }
                        slider.value = number
                        slider.sendActions(for: .valueChanged)
                        slider.sendActions(for: .touchUpInside)
                    case "select" where segment != nil:
                        guard let segment, let index = Int(step.value ?? ""), segment.items.indices.contains(index),
                              let control = self.child(target, ASSegmentView.self),
                              control.didSelectIndex != nil else { return false }
                        control.setIndex(index, callback: true)
                    default:
                        guard normal.enablePressEffect else { return false }
                        list.collectionView(collection, didSelectItemAt: path)
                    }
                    return true
                })
            }
        }
    }

    func child<T: UIView>(_ view: UIView, _ type: T.Type) -> T? {
        for subview in view.subviews where !subview.isHidden {
            if let result = subview as? T { return result }
            if let result = child(subview, type) { return result }
        }
        return nil
    }
}
#else

extension ManicDebugUI {
    private func screen() -> Screen {
        let library = WatchLibrary.shared
        if library.loading != nil || (library.pendingSaveGameId != nil && library.playingGameId.isEmpty) {
            let page = Screen(library.loading != nil ? "loading" : "saveConflict")
            page.ready = false
            return page
        }
        if library.showWalker || library.showMirror {
            return Screen(library.showWalker ? "walker" : "mirror")
        }
        if let active = watchPages.max(by: { $0.value.priority < $1.value.priority }) {
            return active.value.read()
        }
        let page = Screen(library.displayGames.isEmpty ? "empty" : "transition")
        page.ready = library.displayGames.isEmpty
        return page
    }

    fileprivate struct WatchPage: ViewModifier {
        @State private var id = UUID()
        let priority: Int
        let read: () -> Screen
        init(priority: Int, read: @escaping () -> Screen) {
            self.priority = priority
            self.read = read
        }

        func body(content: Content) -> some View {
            content.onAppear {
                if ManicDebugUI.shared.watchEnabled { ManicDebugUI.shared.watchPages[id] = (priority, read) }
            }
                .onDisappear { ManicDebugUI.shared.watchPages[id] = nil }
        }
    }
}

extension View {
    func manicDebugPage(_ priority: Int, read: @escaping () -> ManicDebugUI.Screen) -> some View {
        modifier(ManicDebugUI.WatchPage(priority: priority, read: read))
    }
}
#endif
#endif
