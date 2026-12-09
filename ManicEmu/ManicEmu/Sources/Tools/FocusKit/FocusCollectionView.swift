//
//  FocusCollectionView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/7/9.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

/// Focus container for `UICollectionView`.
///
/// Any collection view with `isFocusable = true` joins navigation; it does not
/// need to be a subclass. Entering the container focuses a cell, header, or
/// footer instead of highlighting the collection itself.
///
/// - The anchor is a `FocusedElement` (cell or supplementary). The highlight is `focusEffect`.
/// - A cell, header, or footer can focus itself or an `isFocusable` descendant.
/// - Item-to-item search uses layout frames + IndexPath, and only asks the layout
///   for the next band in the heading. A self-sizing list is not measured end to end.
///   A cell is focused first; down/right then enters inner controls, which keep
///   four-way navigation until that heading is empty and focus leaves the cell.
/// - Vertical lists leave a row where it is while it stays about 150pt inside the
///   top and bottom edges. Crossing that margin springs the row back to the line;
///   key repeat retargets the same spring instead of starting another animation.
///   Horizontal and orthogonal scrollers use a minimum reveal.

// MARK: - 配置属性

private var FocusCollectionCoordinatorKey: UInt8 = 0
private var FocusOrthogonalProviderKey: UInt8 = 0
private var FocusCellFilterKey: UInt8 = 0
private var FocusOrthogonalWrapsKey: UInt8 = 0

/// 集合视图内的焦点锚点：普通 cell 或 section header/footer
private enum FocusedElement: Hashable {
    case cell(IndexPath)
    case supplementary(kind: String, section: Int)

    var section: Int {
        switch self {
        case .cell(let indexPath): return indexPath.section
        case .supplementary(_, let section): return section
        }
    }
}

extension UICollectionView {
    var focusOrthogonalSectionProvider: ((_ section: Int) -> Bool)? {
        get { objc_getAssociatedObject(self, &FocusOrthogonalProviderKey) as? (Int) -> Bool }
        set { objc_setAssociatedObject(self, &FocusOrthogonalProviderKey, newValue, .OBJC_ASSOCIATION_COPY) }
    }

    var focusCellFilter: ((_ indexPath: IndexPath) -> Bool)? {
        get { objc_getAssociatedObject(self, &FocusCellFilterKey) as? (IndexPath) -> Bool }
        set { objc_setAssociatedObject(self, &FocusCellFilterKey, newValue, .OBJC_ASSOCIATION_COPY) }
    }

    var focusOrthogonalWraps: Bool {
        get { (objc_getAssociatedObject(self, &FocusOrthogonalWrapsKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &FocusOrthogonalWrapsKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }

    /// 当前聚焦的 cell indexPath（焦点在 header/footer 上时为 nil）
    var focusedIndexPath: IndexPath? {
        focusCoordinator.focusedIndexPath
    }

    fileprivate var focusCoordinator: FocusCollectionCoordinator {
        if let coordinator = objc_getAssociatedObject(self, &FocusCollectionCoordinatorKey) as? FocusCollectionCoordinator {
            return coordinator
        }
        let coordinator = FocusCollectionCoordinator(collectionView: self)
        objc_setAssociatedObject(self, &FocusCollectionCoordinatorKey, coordinator, .OBJC_ASSOCIATION_RETAIN)
        return coordinator
    }
}

// MARK: - FocusContainer 实现

extension UICollectionView: FocusContainer {
    var canEnterFocus: Bool {
        guard window != nil, !isHidden, alpha > 0.01 else { return false }
        return focusCoordinator.firstFocusableElement() != nil
    }

    var isolatesFocusNavigation: Bool { true }

    func enterFocus(from direction: FocusDirection?, preferred: UIView?) -> UIView? {
        focusCoordinator.enter(from: direction, preferred: preferred)
    }

    func navigateFocus(_ direction: FocusDirection, current: UIView?) -> FocusContainerResult {
        focusCoordinator.navigate(direction)
    }

    var currentFocusedDescendant: UIView? {
        if let target = focusCoordinator.focusedTarget { return target }
        return focusCoordinator.hostViewForFocusedElement()
    }

    var lastFocusedDescendant: UIView? {
        focusCoordinator.hostViewForLastFocusedElement()
    }

    func resignFocus() {
        focusCoordinator.resign()
    }

    func performPrimaryActionOnFocused() -> Bool {
        focusCoordinator.performPrimaryAction()
    }

    func focusEntryFrame(from direction: FocusDirection) -> CGRect? {
        focusCoordinator.entryFrameInWindow(from: direction)
    }

    func containerFocusCommands() -> [FocusCommand] {
        focusCoordinator.containerFocusCommands()
    }
}

/// Display-link target that does not retain the coordinator (the link retains its target).
private final class VerticalFocusScrollDriver: NSObject {
    weak var owner: FocusCollectionCoordinator?

    @objc func tick(_ link: CADisplayLink) {
        owner?.stepVerticalFocusScroll(link)
    }
}

// MARK: - Coordinator

private final class FocusCollectionCoordinator: NSObject {
    private(set) var focusedElement: FocusedElement?
    private(set) var lastFocusedElement: FocusedElement?
    private(set) weak var focusedTarget: UIView?
    private weak var focusedHost: UIView?
    private weak var collectionView: UICollectionView?
    private var contentOffsetObservation: NSKeyValueObservation?

    private var pendingEntryDirection: FocusDirection?
    private var pendingEntryOriginFrame: CGRect?
    private weak var pendingPreferredInner: UIView?
    /// Last inner focus per item. Re-entering that item restores it (cell as container).
    private var lastInnerByElement: [FocusedElement: WeakView] = [:]
    private var pendingProbe: (element: FocusedElement, direction: FocusDirection?, originFrame: CGRect?)?
    private var scrollAnchor: FocusedElement?
    /// contentOffset KVO is delivered inside `setContentOffset`, before the
    /// collection finishes laying out. One deferred pass avoids calling
    /// `cellForItem` re-entrantly on every spring frame.
    private var scrollReconcileScheduled = false
    /// Spare space kept between a focused row and the top or bottom edge.
    private static let verticalFocusMargin: CGFloat = 150
    private var verticalScrollDriver: VerticalFocusScrollDriver?
    private var verticalScrollLink: CADisplayLink?
    private var verticalScrollVelocity: CGFloat = 0
    private var verticalScrollTarget: CGFloat = 0
    private weak var verticalScrollView: UIScrollView?

    private final class WeakView {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    var focusedIndexPath: IndexPath? {
        if case .cell(let indexPath)? = focusedElement { return indexPath }
        return nil
    }

    var lastFocusedIndexPath: IndexPath? {
        if case .cell(let indexPath)? = lastFocusedElement { return indexPath }
        return nil
    }

    init(collectionView: UICollectionView) {
        self.collectionView = collectionView
        super.init()
        contentOffsetObservation = collectionView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            self?.scheduleScrollFocusReconcile()
        }
    }

    deinit {
        verticalScrollLink?.invalidate()
        contentOffsetObservation?.invalidate()
    }

    // MARK: 进入 / 离开

    func enter(from direction: FocusDirection?, preferred: UIView? = nil) -> UIView? {
        guard let collectionView else { return nil }

        if let preferred, preferred !== collectionView,
           let element = focusedElement(containing: preferred), isFocusableElement(element) {
            switch moveTo(
                element,
                direction: direction,
                originFrame: FocusEngine.frameInWindow(of: preferred),
                shouldFocus: true,
                preferredInner: preferred
            ) {
            case .handled(let view): return view
            case .exit: return collectionView
            }
        }

        var target: FocusedElement?
        if let remembered = lastFocusedElement, isElementVisible(remembered), isFocusableElement(remembered) {
            target = remembered
        } else {
            target = entryElement(from: direction)
        }
        guard let target else { return collectionView }

        switch moveTo(target, direction: direction, originFrame: nil, shouldFocus: true) {
        case .handled(let view): return view
        case .exit: return collectionView
        }
    }

    func resign() {
        stopVerticalFocusScroll()
        cancelInternalFocus()
        pendingProbe = nil
        scrollAnchor = nil
    }

    func hostViewForFocusedElement() -> UIView? {
        guard let element = focusedElement else { return nil }
        return hostView(for: element)
    }

    func hostViewForLastFocusedElement() -> UIView? {
        guard let element = lastFocusedElement else { return nil }
        return hostView(for: element)
    }

    func containerFocusCommands() -> [FocusCommand] {
        guard let host = focusedHost, let target = focusedTarget, target !== host else { return [] }
        return host.focusCommands
    }

    private func cancelInternalFocus() {
        if let focusedTarget {
            focusedTarget.fk_applyFocus(false)
        } else if let element = focusedElement, let host = hostView(for: element) {
            host.fk_applyFocus(false)
        }
        focusedTarget = nil
        focusedHost = nil
        focusedElement = nil
        pendingEntryDirection = nil
        pendingEntryOriginFrame = nil
        pendingPreferredInner = nil
    }

    // MARK: 方向导航

    func navigate(_ direction: FocusDirection) -> FocusContainerResult {
        guard let _ = collectionView else { return .exit }

        let position = focusedElement ?? scrollAnchor

        guard let current = position, isValidElement(current) else {
            cancelInternalFocus()
            scrollAnchor = nil
            pendingProbe = nil
            guard let target = entryElement(from: direction) else { return .exit }
            return moveTo(target, direction: direction, originFrame: nil, shouldFocus: true)
        }

        // Cell is focused first. Down/right may enter inner items; once inside,
        // all four directions stay among inners until that heading is empty.
        if let element = focusedElement,
           let host = hostView(for: element) {
            let current = focusedTarget ?? host
            let insideCell = current !== host && current.isDescendant(of: host)
            if insideCell {
                if let next = FocusEngine.nextCandidate(
                    from: current,
                    direction: direction,
                    insideHost: host
                ) {
                    moveFocusInsideCell(from: current, to: next, host: host, element: element)
                    return .handled(next)
                }
            } else if direction == .down || direction == .right,
                      let next = firstInner(in: host, from: direction) {
                moveFocusInsideCell(from: current, to: next, host: host, element: element)
                return .handled(next)
            }
        }

        guard let resolved = resolveNavigationTarget(from: current, direction: direction) else {
            return .exit
        }
        let originFrame = focusedTarget.map { FocusEngine.frameInWindow(of: $0) }
            ?? cellFrameInWindow(for: current)
        return moveTo(resolved.element, direction: direction, originFrame: originFrame, shouldFocus: resolved.shouldFocus)
    }

    private func cellFrameInWindow(for element: FocusedElement) -> CGRect? {
        guard let collectionView, let window = collectionView.window,
              let attributes = layoutAttributes(for: element) else {
            return focusedTarget.map { FocusEngine.frameInWindow(of: $0) }
        }
        return collectionView.convert(attributes.frame, to: window)
    }

    private func resolveNavigationTarget(from start: FocusedElement, direction: FocusDirection) -> (element: FocusedElement, shouldFocus: Bool)? {
        guard let collectionView else { return nil }

        if case .cell(let startIndexPath) = start,
           collectionView.focusOrthogonalSectionProvider?(startIndexPath.section) == true {
            return resolveOrthogonalNavigation(from: startIndexPath, direction: direction)
        }

        guard let _ = layoutAttributes(for: start) else { return nil }
        guard let next = nextElement(from: start, direction: direction) else { return nil }
        if let _ = hostView(for: next) {
            return (next, isFocusableElement(next))
        }
        return (next, isNavigableElement(next))
    }

    private func resolveOrthogonalNavigation(from start: IndexPath, direction: FocusDirection) -> (element: FocusedElement, shouldFocus: Bool)? {
        switch direction {
        case .left, .right:
            guard let next = adjacentItem(from: start, direction: direction) else { return nil }
            return (FocusedElement.cell(next), isFocusableElement(.cell(next)) || hostView(for: .cell(next)) == nil)
        case .up, .down:
            guard let next = arithmeticNextSection(from: start, direction: direction) else { return nil }
            let element = FocusedElement.cell(next)
            return (element, isFocusableElement(element) || hostView(for: element) == nil)
        }
    }

    private func moveTo(
        _ element: FocusedElement,
        direction: FocusDirection?,
        originFrame: CGRect?,
        shouldFocus: Bool,
        preferredInner: UIView? = nil
    ) -> FocusContainerResult {
        guard let collectionView else { return .exit }

        lastFocusedElement = element
        scrollToReveal(element)

        if shouldFocus, let host = hostView(for: element), isFocusableElement(element) {
            pendingProbe = nil
            scrollAnchor = nil
            focus(
                element,
                direction: direction,
                originFrame: originFrame,
                preferredInner: preferredInner,
                scroll: false
            )
            return .handled(focusedTarget ?? host)
        }

        cancelInternalFocus()
        scrollAnchor = element
        pendingProbe = shouldFocus && hostView(for: element) == nil
            ? (element, direction, originFrame)
            : nil
        return .handled(collectionView)
    }

    private func scrollToReveal(_ element: FocusedElement) {
        scrollToMakeVisible(element, focusedView: nil, animated: true)
    }

    private func scrollToMakeVisible(_ element: FocusedElement, focusedView: UIView?, animated: Bool = true) {
        guard let collectionView else { return }

        if let target = focusedView ?? hostView(for: element) {
            revealInEnclosingScrollers(target, element: element, animated: animated)
            return
        }

        guard let frame = layoutAttributes(for: element)?.frame else {
            if case .cell(let indexPath) = element {
                let position: UICollectionView.ScrollPosition = isPrimarilyVertical(collectionView) ? .centeredVertically : []
                // No frame yet: still don't animate a vertical center. Repeat would stack it.
                let animate = animated && !isPrimarilyVertical(collectionView)
                collectionView.scrollToItem(at: indexPath, at: position, animated: animate)
            }
            return
        }

        if isPrimarilyVertical(collectionView) {
            revealVertically(frame, in: collectionView, animated: animated)
            if case .cell(let indexPath) = element, isHorizontallyOutside(frame, in: collectionView) {
                revealOrthogonalItem(at: indexPath, in: collectionView)
            }
            // Layout says the item is on screen, but it has not been dequeued yet.
            let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
            if hostView(for: element) == nil, visible.intersects(frame) {
                collectionView.layoutIfNeeded()
            }
        } else if case .cell(let indexPath) = element {
            collectionView.scrollToItem(at: indexPath, at: [], animated: animated)
        } else {
            revealRect(frame.insetBy(dx: -8, dy: -8), in: collectionView, animated: animated)
        }
    }

    /// Nested horizontal scrollers: minimum reveal. This collection, when it
    /// scrolls vertically, springs a row back inside the focus margin.
    /// A collection that does not scroll (the image grid is as tall as its
    /// content and `isScrollEnabled` is false) is not the viewport. Keep
    /// walking so the enclosing list can spring. A paging parent is not moved.
    private func revealInEnclosingScrollers(_ view: UIView, element: FocusedElement, animated: Bool) {
        var current: UIView? = view.superview
        var passedOwnCollection = false
        while let candidate = current {
            if let scrollView = candidate as? UIScrollView {
                if scrollView.isPagingEnabled {
                    if passedOwnCollection { break }
                } else if scrollView === collectionView {
                    revealInCollection(view, element: element, animated: animated)
                    passedOwnCollection = true
                } else if passedOwnCollection, isPrimarilyVertical(scrollView), scrollView.isScrollEnabled {
                    revealVertically(view.convert(view.bounds, to: scrollView), in: scrollView, animated: animated)
                    break
                } else if isPrimarilyHorizontal(scrollView) || isPrimarilyVertical(scrollView) {
                    let frame = view.convert(view.bounds, to: scrollView).insetBy(dx: -8, dy: -8)
                    revealRect(frame, in: scrollView, animated: animated)
                }
            }
            if let owned = collectionView, candidate === owned, collectionScrollsOnItsOwn(owned) {
                break
            }
            current = candidate.superview
        }
    }

    /// True when this collection is the viewport. A disabled or content-sized
    /// collection leaves scrolling to an ancestor.
    private func collectionScrollsOnItsOwn(_ collectionView: UICollectionView) -> Bool {
        collectionView.isScrollEnabled
            && (isPrimarilyVertical(collectionView) || isPrimarilyHorizontal(collectionView))
    }

    private func revealInCollection(_ view: UIView, element: FocusedElement, animated: Bool) {
        guard let collectionView else { return }
        let frame = view.convert(view.bounds, to: collectionView)
        if isPrimarilyVertical(collectionView) {
            revealVertically(frame, in: collectionView, animated: animated)
            // A nested orthogonal scroller already revealed X. scrollToItem here
            // would center the row again and bring the per-hop animation back.
            if case .cell(let indexPath) = element,
               !hasHorizontalScroller(from: view, before: collectionView),
               isHorizontallyOutside(frame, in: collectionView) {
                revealOrthogonalItem(at: indexPath, in: collectionView)
            }
            return
        }
        revealRect(frame.insetBy(dx: -8, dy: -8), in: collectionView, animated: animated)
    }

    /// True when this scroller's extra content is mainly on X (orthogonal strips).
    private func isPrimarilyHorizontal(_ scrollView: UIScrollView) -> Bool {
        let extraX = scrollView.contentSize.width - scrollView.bounds.width
        let extraY = scrollView.contentSize.height - scrollView.bounds.height
        return extraX > 1 && extraX > extraY
    }

    /// True when this scroller's extra content is mainly on Y (game grids, lists).
    private func isPrimarilyVertical(_ scrollView: UIScrollView) -> Bool {
        let extraX = scrollView.contentSize.width - scrollView.bounds.width
        let extraY = scrollView.contentSize.height - scrollView.bounds.height
        return extraY > 1 && extraY >= extraX
    }

    /// Scrolls only when `rect` is closer than `verticalFocusMargin` to the top or
    /// bottom, and then only far enough to restore that margin. A row already
    /// inside the margin is focused in place.
    private func revealVertically(_ rect: CGRect, in scrollView: UIScrollView, animated: Bool) {
        guard let target = verticalTargetOffset(for: rect, in: scrollView) else {
            // Already inside the margin. Brake the in-flight spring here instead of
            // cutting velocity, so a fast glide can ease out.
            if verticalScrollLink != nil {
                verticalScrollTarget = scrollView.contentOffset.y
            }
            return
        }
        animateVerticalFocusScroll(to: target, in: scrollView, animated: animated)
    }

    private func verticalTargetOffset(for rect: CGRect, in scrollView: UIScrollView) -> CGFloat? {
        let inset = scrollView.adjustedContentInset
        let visibleHeight = scrollView.bounds.height - inset.top - inset.bottom
        guard visibleHeight > 0.5, rect.height > 0.5 else { return nil }

        let visibleMinY = scrollView.contentOffset.y + inset.top
        let visibleMaxY = visibleMinY + visibleHeight
        let margin = min(Self.verticalFocusMargin, max(0, (visibleHeight - rect.height) / 2))
        let comfortMin = visibleMinY + margin
        let comfortMax = visibleMaxY - margin
        let overflowsTop = rect.minY < comfortMin - 0.5
        let overflowsBottom = rect.maxY > comfortMax + 0.5
        if overflowsTop && overflowsBottom { return nil }
        if !overflowsTop && !overflowsBottom { return nil }

        let minOffset = -inset.top
        let maxOffset = max(minOffset, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        var target = scrollView.contentOffset.y
        if overflowsTop {
            target = rect.minY - margin - inset.top
        } else {
            target = rect.maxY + margin - (scrollView.bounds.height - inset.bottom)
        }
        target = min(max(target, minOffset), maxOffset)
        guard abs(target - scrollView.contentOffset.y) > 0.5 else { return nil }
        return target
    }

    /// One spring for the whole gesture. Repeat keys move the target; velocity
    /// carries over, so a new `setContentOffset(animated:)` is never stacked.
    private func animateVerticalFocusScroll(to target: CGFloat, in scrollView: UIScrollView, animated: Bool) {
        if !animated {
            stopVerticalFocusScroll()
            var offset = scrollView.contentOffset
            offset.y = target
            scrollView.setContentOffset(offset, animated: false)
            return
        }
        verticalScrollView = scrollView
        verticalScrollTarget = target
        guard verticalScrollLink == nil else { return }

        if scrollView.layer.animationKeys()?.isEmpty == false {
            scrollView.layer.removeAllAnimations()
        }
        let driver = VerticalFocusScrollDriver()
        driver.owner = self
        verticalScrollDriver = driver
        let link = CADisplayLink(target: driver, selector: #selector(VerticalFocusScrollDriver.tick(_:)))
        link.add(to: .main, forMode: .common)
        verticalScrollLink = link
    }

    fileprivate func stepVerticalFocusScroll(_ link: CADisplayLink) {
        guard let scrollView = verticalScrollView, scrollView.window != nil else {
            stopVerticalFocusScroll()
            return
        }
        if scrollView.isTracking {
            stopVerticalFocusScroll()
            return
        }

        let dt = CGFloat(min(max(link.targetTimestamp - link.timestamp, 1.0 / 120), 1.0 / 30))
        let position = scrollView.contentOffset.y
        let delta = verticalScrollTarget - position
        // A short move eases. A long lead (fast repeat or a far row) tightens so
        // the focused row is not left outside the viewport.
        let response: CGFloat = abs(delta) > 160 ? 0.18 : 0.36
        let dampingRatio: CGFloat = 0.86
        let omega = 2 * CGFloat.pi / response
        let acceleration = omega * omega * delta - 2 * dampingRatio * omega * verticalScrollVelocity
        verticalScrollVelocity += acceleration * dt
        var next = position + verticalScrollVelocity * dt

        let inset = scrollView.adjustedContentInset
        let minOffset = -inset.top
        let maxOffset = max(minOffset, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        if next <= minOffset {
            next = minOffset
            verticalScrollVelocity = 0
        } else if next >= maxOffset {
            next = maxOffset
            verticalScrollVelocity = 0
        }

        if abs(verticalScrollTarget - next) < 0.5, abs(verticalScrollVelocity) < 8 {
            next = min(max(verticalScrollTarget, minOffset), maxOffset)
            applyVerticalOffset(next, to: scrollView)
            stopVerticalFocusScroll()
            return
        }
        applyVerticalOffset(next, to: scrollView)
    }

    private func applyVerticalOffset(_ y: CGFloat, to scrollView: UIScrollView) {
        guard abs(y - scrollView.contentOffset.y) > 0.01 else { return }
        var offset = scrollView.contentOffset
        offset.y = y
        scrollView.setContentOffset(offset, animated: false)
    }

    private func stopVerticalFocusScroll() {
        verticalScrollLink?.invalidate()
        verticalScrollLink = nil
        verticalScrollDriver = nil
        verticalScrollView = nil
        verticalScrollVelocity = 0
    }

    /// True when `rect` lies completely to the left or right of the visible area.
    /// A full-width row is not a horizontal miss.
    private func isHorizontallyOutside(_ rect: CGRect, in scrollView: UIScrollView) -> Bool {
        let inset = scrollView.adjustedContentInset
        let minX = scrollView.contentOffset.x + inset.left
        let width = scrollView.bounds.width - inset.left - inset.right
        return rect.maxX < minX + 0.5 || rect.minX > minX + width - 0.5
    }

    private func hasHorizontalScroller(from view: UIView, before limit: UIView) -> Bool {
        var current = view.superview
        while let candidate = current, candidate !== limit {
            if let scrollView = candidate as? UIScrollView,
               !scrollView.isPagingEnabled,
               isPrimarilyHorizontal(scrollView) {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    /// Brings an item back on X when it is completely off to the side and no nested
    /// horizontal scroller already revealed it. Not animated, so a vertical hop
    /// cannot queue another center.
    private func revealOrthogonalItem(at indexPath: IndexPath, in collectionView: UICollectionView) {
        collectionView.scrollToItem(at: indexPath, at: .centeredHorizontally, animated: false)
    }

    private func revealRect(_ rect: CGRect, in scrollView: UIScrollView, animated: Bool) {
        let visible = scrollView.bounds.inset(by: scrollView.adjustedContentInset)
        guard !visible.contains(rect) else { return }
        scrollView.scrollRectToVisible(rect, animated: animated)
    }

    // MARK: 确定键

    func performPrimaryAction() -> Bool {
        guard let collectionView, let element = focusedElement, isValidElement(element) else { return false }
        let host = hostView(for: element)

        if let inner = focusedTarget, let host, inner !== host, inner.isDescendant(of: host) {
            // Nested collection cells are also descendants of this cell. Confirm
            // belongs to that inner collection, not the inner-control chain.
            if confirmNestedCollectionItem(inner, owner: collectionView) {
                return true
            }
            return inner.fk_performPrimaryAction()
        }

        if let host, let onConfirm = host.onFocusConfirm, onConfirm() {
            return true
        }

        if case .cell(let indexPath) = element {
            return notifyDidSelect(in: collectionView, at: indexPath)
        }
        return false
    }

    /// When focus sits on another collection's cell (not a widget inside it),
    /// run that collection's confirm path: cell `onFocusConfirm`, then `didSelect`.
    private func confirmNestedCollectionItem(_ view: UIView, owner: UICollectionView) -> Bool {
        var current: UIView? = view
        while let candidate = current, candidate !== owner {
            if let cell = candidate as? UICollectionViewCell,
               let nested = owningCollectionView(of: cell),
               nested !== owner {
                guard view === cell else { return false }
                if let onConfirm = cell.onFocusConfirm, onConfirm() {
                    return true
                }
                guard let indexPath = nested.indexPath(for: cell) else { return false }
                return notifyDidSelect(in: nested, at: indexPath)
            }
            current = candidate.superview
        }
        return false
    }

    private func owningCollectionView(of cell: UICollectionViewCell) -> UICollectionView? {
        var current: UIView? = cell.superview
        while let view = current {
            if let collectionView = view as? UICollectionView { return collectionView }
            current = view.superview
        }
        return nil
    }

    private func notifyDidSelect(in collectionView: UICollectionView, at indexPath: IndexPath) -> Bool {
        guard let delegate = collectionView.delegate,
              delegate.responds(to: #selector(UICollectionViewDelegate.collectionView(_:didSelectItemAt:))) else {
            return false
        }
        delegate.collectionView?(collectionView, didSelectItemAt: indexPath)
        return true
    }

    // MARK: 聚焦

    private func focus(
        _ element: FocusedElement,
        direction: FocusDirection?,
        originFrame: CGRect?,
        preferredInner: UIView? = nil,
        scroll: Bool = true
    ) {
        if focusedElement != element, let focusedTarget {
            focusedTarget.fk_applyFocus(false)
            self.focusedTarget = nil
            self.focusedHost = nil
        }
        focusedElement = element
        lastFocusedElement = element
        pendingEntryDirection = direction
        pendingEntryOriginFrame = originFrame
        pendingPreferredInner = preferredInner
        if scroll {
            scrollToMakeVisible(element, focusedView: nil)
        }
        reconcileFocusVisual()
    }

    /// Coalesce to the next turn. `cellForItem` during `setContentOffset` re-enters
    /// UICollectionView layout; a self-sizing list then measures on the scroll frame.
    private func scheduleScrollFocusReconcile() {
        guard pendingProbe != nil || focusedElement != nil else { return }
        guard !scrollReconcileScheduled else { return }
        scrollReconcileScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scrollReconcileScheduled = false
            self.reconcileFocusVisualForScroll()
        }
    }

    /// contentOffset ticks on every animation frame. Rebind only when a probed
    /// cell appears, or the focused cell is reused / scrolled away.
    private func reconcileFocusVisualForScroll() {
        if let probe = pendingProbe {
            guard hostView(for: probe.element) != nil else { return }
            reconcileFocusVisual()
            return
        }
        guard let element = focusedElement else { return }
        guard hostView(for: element) !== focusedHost else { return }
        reconcileFocusVisual()
    }

    private func reconcileFocusVisual() {
        resolvePendingProbeIfPossible()
        guard let _ = collectionView, let element = focusedElement else { return }

        let currentHost = hostView(for: element)

        if let oldHost = focusedHost, oldHost !== currentHost {
            focusedTarget?.fk_applyFocus(false)
            if let focusedTarget, focusedTarget !== oldHost {
                oldHost.fk_applyFocus(false)
            }
            focusedTarget = nil
            focusedHost = nil
        }

        guard let currentHost else {
            focusedTarget = nil
            focusedHost = nil
            return
        }

        var target = focusedTarget
        if target == nil || (target !== currentHost && !(target!.isDescendant(of: currentHost))) {
            target = resolveFocusTarget(in: currentHost)
        }
        guard let target else {
            focusedTarget?.fk_applyFocus(false)
            focusedTarget = nil
            focusedHost = nil
            scrollAnchor = element
            focusedElement = nil
            pendingPreferredInner = nil
            pendingEntryDirection = nil
            pendingEntryOriginFrame = nil
            return
        }

        if focusedTarget !== target || !target.focusEffect {
            target.fk_applyFocus(true)
        }
        focusedHost = currentHost
        focusedTarget = target
        if let element = focusedElement {
            rememberInner(target, for: element)
        }
        pendingPreferredInner = nil
        pendingEntryDirection = nil
        pendingEntryOriginFrame = nil
    }

    private func resolvePendingProbeIfPossible() {
        guard let collectionView, let probe = pendingProbe else { return }
        guard hostView(for: probe.element) != nil else { return }
        pendingProbe = nil

        guard isFocusableElement(probe.element) else { return }
        scrollAnchor = nil
        focus(probe.element, direction: probe.direction, originFrame: probe.originFrame, scroll: false)
        FocusSystem.shared.containerDidUpdateFocus(collectionView, direction: probe.direction)
    }

    private func resolveFocusTarget(in host: UIView) -> UIView? {
        if host.fk_canFocus {
            return host
        }
        let candidates = focusableTargets(in: host)
        guard !candidates.isEmpty else { return nil }

        if let preferred = pendingPreferredInner, isValidInner(preferred, host: host, candidates: candidates) {
            return preferred
        }
        if let element = focusedElement,
           let remembered = lastInner(for: element),
           isValidInner(remembered, host: host, candidates: candidates) {
            return remembered
        }
        if let direction = pendingEntryDirection, let origin = pendingEntryOriginFrame,
           let best = FocusEngine.bestCandidate(
            from: origin,
            direction: direction,
            candidates: candidates,
            searchBounds: FocusEngine.frameInWindow(of: host),
            expandPolicy: .verticalOnly,
            geometry: .viewFrame
           ) {
            return best
        }
        return FocusEngine.topLeadingCandidate(among: candidates)
    }

    private func focusableTargets(in host: UIView) -> [UIView] {
        var candidates = FocusEngine.collectFocusableDescendants(in: host)
        if host.fk_canFocus {
            candidates.append(host)
        }
        var seen = Set<ObjectIdentifier>()
        var resolved: [UIView] = []
        resolved.reserveCapacity(candidates.count)
        for view in candidates {
            if seen.insert(ObjectIdentifier(view)).inserted {
                resolved.append(view)
            }
        }
        return resolved
    }

    private func lastInner(for element: FocusedElement) -> UIView? {
        lastInnerByElement[element]?.view
    }

    private func rememberInner(_ view: UIView, for element: FocusedElement) {
        lastInnerByElement[element] = WeakView(view)
    }

    private func isValidInner(_ view: UIView, host: UIView, candidates: [UIView]) -> Bool {
        guard view === host || view.isDescendant(of: host) else { return false }
        return candidates.contains { $0 === view }
    }

    /// Enter an inner control from a focused cell. Origin is the cell's top-leading
    /// corner so inners inside the cell frame still count as down/right.
    private func firstInner(in host: UIView, from direction: FocusDirection) -> UIView? {
        let inners = FocusEngine.collectFocusableDescendants(in: host)
        guard !inners.isEmpty else { return nil }
        let hostFrame = FocusEngine.frameInWindow(of: host)
        let origin = CGRect(x: hostFrame.minX, y: hostFrame.minY, width: 1, height: 1)
        return FocusEngine.bestCandidate(
            from: origin,
            direction: direction,
            candidates: inners,
            searchBounds: hostFrame,
            expandPolicy: .all,
            geometry: .viewFrame
        ) ?? FocusEngine.topLeadingCandidate(among: inners)
    }

    private func moveFocusInsideCell(from current: UIView, to next: UIView, host: UIView, element: FocusedElement) {
        if current !== next {
            current.fk_applyFocus(false)
        }
        next.fk_applyFocus(true)
        rememberInner(next, for: element)
        focusedTarget = next
        focusedHost = host
        scrollToMakeVisible(element, focusedView: next)
    }

    // MARK: 可视区 / 滚动

    private func isElementVisible(_ element: FocusedElement) -> Bool {
        guard let collectionView,
              let attributes = layoutAttributes(for: element) else { return false }
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        return attributes.frame.intersects(visible)
    }

    func entryFrameInWindow(from direction: FocusDirection) -> CGRect? {
        guard let collectionView, let window = collectionView.window else { return nil }

        let element: FocusedElement?
        if let remembered = lastFocusedElement, isElementVisible(remembered), isFocusableElement(remembered) {
            element = remembered
        } else {
            element = entryElement(from: direction)
        }
        if let element,
           let attributes = layoutAttributes(for: element) {
            return collectionView.convert(attributes.frame, to: window)
        }
        let frame = FocusEngine.frameInWindow(of: collectionView)
        return CGRect(x: frame.midX, y: frame.midY, width: 1, height: 1)
    }

    // MARK: 寻径

    private func nextElement(from current: FocusedElement, direction: FocusDirection) -> FocusedElement? {
        guard let collectionView else { return nil }

        if case .cell(let indexPath) = current,
           collectionView.focusOrthogonalSectionProvider?(indexPath.section) == true {
            switch direction {
            case .left, .right:
                return adjacentItem(from: indexPath, direction: direction).map { .cell($0) }
            case .up, .down:
                return arithmeticNextSection(from: indexPath, direction: direction).map { .cell($0) }
            }
        }

        // Orthogonal item frames sit in the nested scroller's content, past the
        // collection's contentSize. A geometry band then misses the next logo and
        // the container exits into whatever sits just outside, such as a toolbar button.
        if case .cell(let indexPath) = current,
           let axis = orthogonalAxis(containing: current),
           directionMoves(direction, along: axis) {
            return adjacentItem(from: indexPath, direction: direction).map { .cell($0) }
        }

        return sequentialItem(from: current, direction: direction)
    }

    /// The nested scroller compositional layout inserts for an orthogonal section.
    /// Nil when the cell is a direct row of this collection.
    private func orthogonalAxis(containing element: FocusedElement) -> NSLayoutConstraint.Axis? {
        guard let collectionView, let host = hostView(for: element) else { return nil }
        var view = host.superview
        while let current = view, current !== collectionView {
            if let scrollView = current as? UIScrollView {
                let extraX = scrollView.contentSize.width - scrollView.bounds.width
                let extraY = scrollView.contentSize.height - scrollView.bounds.height
                if extraX > 1 || extraY > 1 {
                    return extraX >= extraY ? .horizontal : .vertical
                }
            }
            view = current.superview
        }
        return nil
    }

    private func directionMoves(_ direction: FocusDirection, along axis: NSLayoutConstraint.Axis) -> Bool {
        if axis == .horizontal { return direction.isHorizontal }
        return !direction.isHorizontal
    }

    private func adjacentItem(from current: IndexPath, direction: FocusDirection) -> IndexPath? {
        guard let collectionView else { return nil }
        let itemCount = collectionView.numberOfItems(inSection: current.section)
        let delta: Int
        switch direction {
        case .right, .down: delta = 1
        case .left, .up: delta = -1
        }
        var item = current.item + delta
        if collectionView.focusOrthogonalWraps {
            if item < 0 { item = itemCount - 1 }
            if item >= itemCount { item = 0 }
        }
        guard item >= 0, item < itemCount else { return nil }
        return IndexPath(item: item, section: current.section)
    }

    private func arithmeticNextSection(from current: IndexPath, direction: FocusDirection) -> IndexPath? {
        guard let collectionView else { return nil }
        let sectionCount = collectionView.numberOfSections
        let delta = direction == .down ? 1 : -1
        let section = current.section + delta
        guard section >= 0, section < sectionCount else { return nil }

        let itemCount = collectionView.numberOfItems(inSection: section)
        guard itemCount > 0 else {
            return arithmeticNextSection(from: IndexPath(item: current.item, section: section), direction: direction)
        }

        let item = min(current.item, itemCount - 1)
        return IndexPath(item: item, section: section)
    }

    /// Item-to-item search inside a collection, including section headers.
    /// Up/down stay in the same column when one exists, then take the nearest
    /// in-heading cell. A full-width header that contains the cover is part of
    /// that column, so it is reached before the cover in the next section.
    /// A variable-height waterfall otherwise prefers a side cell whose bottom
    /// edge is closer than the cell stacked above.
    /// Left/right stay in the current row so a full-width header cannot steal
    /// a hop between cells.
    ///
    /// Asks the layout for one row-sized band at a time and stops at the first
    /// in-heading hit. Score orders by distance along the heading, so a later
    /// band cannot beat that hit. Walking every index path instead makes a
    /// self-sizing layout measure the whole list on the frame that scrolls.
    private func sequentialItem(from current: FocusedElement, direction: FocusDirection) -> FocusedElement? {
        guard let collectionView,
              let originFrame = layoutAttributes(for: current)?.frame else { return nil }
        let content = CGRect(origin: .zero, size: collectionView.contentSize)
        guard content.width > 0.5, content.height > 0.5 else { return nil }

        for step in 0..<48 {
            let band = navigationBand(around: originFrame, direction: direction, step: step, in: collectionView)
            guard band.intersects(content) else { break }
            let items = navigableItems(in: band).filter { $0.element != current }
            guard !items.isEmpty else { continue }
            let frames = items.map(\.frame)
            let bounds = frames.reduce(originFrame) { $0.union($1) }
            let expandPolicy: FocusEngine.ExpandPolicy = direction.isHorizontal ? .verticalOnly : .all
            guard let index = FocusEngine.bestFrameIndex(
                from: originFrame,
                direction: direction,
                frames: frames,
                searchBounds: bounds,
                expandPolicy: expandPolicy,
                wideTargetContainingOriginSharesLane: !direction.isHorizontal
            ) else {
                continue
            }
            return items[index].element
        }
        return nil
    }

    /// One row (or one column) further along the heading. `step` 0 is the band
    /// that starts at the origin's near edge.
    private func navigationBand(
        around origin: CGRect,
        direction: FocusDirection,
        step: Int,
        in collectionView: UICollectionView
    ) -> CGRect {
        let crossWidth = max(collectionView.contentSize.width, collectionView.bounds.width, origin.maxX, 1)
        let index = CGFloat(step)
        switch direction {
        case .down, .up:
            let span = max(origin.height, 44)
            if direction == .down {
                return CGRect(x: 0, y: origin.maxY - 1 + index * span, width: crossWidth, height: span + 1)
            }
            return CGRect(x: 0, y: origin.minY + 1 - (index + 1) * span, width: crossWidth, height: span + 1)
        case .right, .left:
            let span = max(origin.width, 44)
            let height = max(origin.height, 1) + 2
            if direction == .right {
                return CGRect(x: origin.maxX - 1 + index * span, y: origin.minY - 1, width: span + 1, height: height)
            }
            return CGRect(x: origin.minX + 1 - (index + 1) * span, y: origin.minY - 1, width: span + 1, height: height)
        }
    }

    /// Cells and supplementaries the layout already placed in `rect`.
    /// Off-screen rows are not dequeued; a visible row that cannot focus is skipped.
    private func navigableItems(in rect: CGRect) -> [(element: FocusedElement, frame: CGRect)] {
        guard let collectionView else { return [] }
        let attributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: rect) ?? []
        var result: [(element: FocusedElement, frame: CGRect)] = []
        var seen: Set<FocusedElement> = []
        for attribute in attributes {
            guard attribute.representedElementCategory != UICollectionView.ElementCategory.decorationView else { continue }
            guard !attribute.isHidden, attribute.alpha > 0, attribute.frame.width > 0.5, attribute.frame.height > 0.5 else { continue }
            let element = attributesElement(from: attribute)
            guard seen.insert(element).inserted else { continue }
            switch element {
            case .cell(let indexPath):
                guard isNavigableItem(indexPath) else { continue }
            case .supplementary:
                break
            }
            if let host = hostView(for: element), !hasFocusableContent(in: host) { continue }
            result.append((element, attribute.frame))
        }
        return result
    }

    private func entryElement(from direction: FocusDirection?) -> FocusedElement? {
        guard let collectionView else { return nil }

        let visibleRect = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        let visibleAttributes = (collectionView.collectionViewLayout.layoutAttributesForElements(in: visibleRect) ?? [])
            .filter { !$0.isHidden && $0.alpha > 0 && isNavigableAttributes($0) }

        guard !visibleAttributes.isEmpty else {
            return direction == nil ? firstFocusableElement() : nil
        }

        let best = visibleAttributes.min { lhs, rhs in
            switch direction {
            case .down, .none:
                if abs(lhs.frame.minY - rhs.frame.minY) > 1 { return lhs.frame.minY < rhs.frame.minY }
                return lhs.frame.minX < rhs.frame.minX
            case .up:
                if abs(lhs.frame.maxY - rhs.frame.maxY) > 1 { return lhs.frame.maxY > rhs.frame.maxY }
                return lhs.frame.minX < rhs.frame.minX
            case .right:
                if abs(lhs.frame.minX - rhs.frame.minX) > 1 { return lhs.frame.minX < rhs.frame.minX }
                return lhs.frame.minY < rhs.frame.minY
            case .left:
                if abs(lhs.frame.maxX - rhs.frame.maxX) > 1 { return lhs.frame.maxX > rhs.frame.maxX }
                return lhs.frame.minY < rhs.frame.minY
            }
        }
        return best.map { attributesElement(from: $0) }
    }

    // MARK: 元素解析

    private func attributesElement(from attributes: UICollectionViewLayoutAttributes) -> FocusedElement {
        switch attributes.representedElementCategory {
        case .cell:
            return .cell(attributes.indexPath)
        case .supplementaryView:
            let kind = attributes.representedElementKind ?? UICollectionView.elementKindSectionHeader
            return .supplementary(kind: kind, section: attributes.indexPath.section)
        default:
            return .cell(attributes.indexPath)
        }
    }

    private func layoutAttributes(for element: FocusedElement) -> UICollectionViewLayoutAttributes? {
        guard let collectionView else { return nil }
        switch element {
        case .cell(let indexPath):
            return collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)
        case .supplementary(let kind, let section):
            return collectionView.layoutAttributesForSupplementaryElement(
                ofKind: kind,
                at: IndexPath(item: 0, section: section)
            )
        }
    }

    private func hostView(for element: FocusedElement) -> UIView? {
        guard let collectionView else { return nil }
        switch element {
        case .cell(let indexPath):
            return collectionView.cellForItem(at: indexPath)
        case .supplementary(let kind, let section):
            return collectionView.supplementaryView(forElementKind: kind, at: IndexPath(item: 0, section: section))
        }
    }

    private func focusedElement(containing view: UIView) -> FocusedElement? {
        guard let collectionView else { return nil }
        var current: UIView? = view
        while let candidate = current {
            if let cell = candidate as? UICollectionViewCell, let indexPath = collectionView.indexPath(for: cell) {
                return .cell(indexPath)
            }
            if let reusable = candidate as? UICollectionReusableView,
               let match = supplementaryElement(for: reusable) {
                return match
            }
            if candidate === collectionView { break }
            current = candidate.superview
        }
        return nil
    }

    private func supplementaryElement(for reusableView: UICollectionReusableView) -> FocusedElement? {
        guard let collectionView else { return nil }
        for section in 0..<collectionView.numberOfSections {
            for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
                let indexPath = IndexPath(item: 0, section: section)
                if collectionView.supplementaryView(forElementKind: kind, at: indexPath) === reusableView {
                    return .supplementary(kind: kind, section: section)
                }
            }
        }
        return nil
    }

    func firstFocusableElement() -> FocusedElement? {
        guard let collectionView else { return nil }
        for section in 0..<collectionView.numberOfSections {
            for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
                let element = FocusedElement.supplementary(kind: kind, section: section)
                if isNavigableElement(element), isFocusableElement(element) {
                    return element
                }
            }
            for item in 0..<collectionView.numberOfItems(inSection: section) {
                let element = FocusedElement.cell(IndexPath(item: item, section: section))
                if isFocusableElement(element) {
                    return element
                }
            }
        }
        return nil
    }

    func firstFocusableIndexPath() -> IndexPath? {
        guard let collectionView else { return nil }
        for section in 0..<collectionView.numberOfSections {
            for item in 0..<collectionView.numberOfItems(inSection: section) {
                let indexPath = IndexPath(item: item, section: section)
                if isFocusableElement(.cell(indexPath)) {
                    return indexPath
                }
            }
        }
        return nil
    }

    private func isNavigableAttributes(_ attributes: UICollectionViewLayoutAttributes) -> Bool {
        switch attributes.representedElementCategory {
        case .cell:
            return isNavigableItem(attributes.indexPath)
        case .supplementaryView:
            return layoutAttributes(for: attributesElement(from: attributes)) != nil
        default:
            return false
        }
    }

    private func isNavigableElement(_ element: FocusedElement) -> Bool {
        switch element {
        case .cell(let indexPath):
            return isNavigableItem(indexPath)
        case .supplementary:
            return layoutAttributes(for: element) != nil
        }
    }

    private func isValidElement(_ element: FocusedElement) -> Bool {
        switch element {
        case .cell(let indexPath):
            return isValid(indexPath)
        case .supplementary(_, let section):
            guard let collectionView else { return false }
            return section >= 0 && section < collectionView.numberOfSections
        }
    }

    private func isNavigableItem(_ indexPath: IndexPath) -> Bool {
        guard isValid(indexPath) else { return false }
        if let filter = collectionView?.focusCellFilter, !filter(indexPath) {
            return false
        }
        return true
    }

    private func isFocusableElement(_ element: FocusedElement) -> Bool {
        guard isNavigableElement(element) else { return false }
        guard let host = hostView(for: element) else { return false }
        return hasFocusableContent(in: host)
    }

    private func hasFocusableContent(in view: UIView) -> Bool {
        if view.fk_canFocus { return true }
        return !FocusEngine.collectCandidates(in: view).isEmpty
    }

    private func isValid(_ indexPath: IndexPath) -> Bool {
        guard let collectionView else { return false }
        return indexPath.section >= 0
            && indexPath.section < collectionView.numberOfSections
            && indexPath.item >= 0
            && indexPath.item < collectionView.numberOfItems(inSection: indexPath.section)
    }
}
