//
//  FocusEngine.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/7/9.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

/// Spatial focus engine: collect candidates and pick the next view for a D-pad heading.
///
/// Three layers:
/// 1. Page-level: every focusable descendant competes. Container views are
///    skipped; a hit inside a container then calls enter/leave APIs. A scroll
///    view with no focusable descendants and overflowing content is itself a
///    candidate; FocusSystem scrolls it until that direction is exhausted.
/// 2. `UICollectionView` isolates after enter. Item-to-item search uses each
///    cell's layout frame and IndexPath so an off-axis inner switch does not
///    cause the engine to skip that item.
/// 3. Cell interior is a mini-page: the cell is the search root, inner
///    focusable views compete with their own frames (never the cell layout
///    frame). Same lane-then-expand rules, clipped to the cell. Re-entering
///    an item restores the last inner focus.
///
/// Geometry: left/right stay on the same row. An empty row fans out to full
/// height and picks the in-heading view whose center is closest in a straight
/// line. Up/down use the focused view's own width as the column, widening
/// through ancestors, and use that same center distance inside each band.
enum FocusEngine {

    private static let lanePadRatio: CGFloat = 0.15
    private static let lanePadFloor: CGFloat = 8
    /// Y-overlap above this fraction of the smaller height means "same row".
    private static let sameRowOverlapRatio: CGFloat = 0.35
    private static let sameRowOverlapFloor: CGFloat = 4
    /// Overflow below this is treated as "content fits" (text views keep scrolling on for the selection menu).
    private static let scrollFocusOverflowEpsilon: CGFloat = 1
    /// Fraction of the visible axis moved by one direction-key step.
    private static let scrollFocusStepRatio: CGFloat = 0.35
    private static let scrollFocusStepFloor: CGFloat = 64

    enum ExpandPolicy {
        /// Lane only. Left/right that must yield to a neighbor use this.
        case none
        /// Up/down may fan out across the search root; left/right stay in the row.
        case verticalOnly
        /// Same row or column first, then the nearest in-heading target.
        case all
    }

    /// Which window rect represents a candidate while scoring.
    enum GeometryPolicy {
        /// The view's own frame. Cell-interior / mini-page search.
        case viewFrame
        /// Enclosing collection item layout frame so an off-axis switch still
        /// stands in for its row at page level.
        case collectionItemFrame
    }

    // MARK: - Candidate collection

    /// Depth-first collect of focusable views under `root`.
    /// - `excludingContainerSubtree`: when leaving a container, omit that whole tree.
    /// - `allowScrollFocus`: page-level search only. A scroll view with no focusable
    ///   descendants and overflowing content becomes a candidate. Stays false for
    ///   `hasFocusableContent`, so a cell that only contains a scroller does not
    ///   become a focusable item.
    static func collectCandidates(
        in root: UIView,
        excludingContainerSubtree: UIView? = nil,
        allowScrollFocus: Bool = false
    ) -> [UIView] {
        var result: [UIView] = []
        collect(from: root, into: &result, excludingContainerSubtree: excludingContainerSubtree, allowScrollFocus: allowScrollFocus)
        return result
    }

    private static func collect(
        from view: UIView,
        into result: inout [UIView],
        excludingContainerSubtree: UIView?,
        allowScrollFocus: Bool
    ) {
        guard !view.isHidden, view.alpha > 0.01 else { return }

        if let excluded = excludingContainerSubtree, view === excluded || view.isDescendant(of: excluded) {
            return
        }

        if let container = view as? FocusContainer, view.isFocusable {
            if container.canEnterFocus {
                collectFlattenedInterior(from: view, into: &result)
            } else {
                // Empty collections can still host overlays (blank slate).
                // Page search adopts the collection itself only when nothing inside can take focus.
                let start = result.count
                for subview in view.subviews {
                    collect(from: subview, into: &result, excludingContainerSubtree: excludingContainerSubtree, allowScrollFocus: allowScrollFocus)
                }
                if allowScrollFocus, result.count == start, isBareContentScroller(view) {
                    result.append(view)
                }
            }
            return
        }

        if view.isFocusable {
            result.append(view)
            return
        }

        // Innermost overflowing scroller wins. A nested one added above is the candidate;
        // the outer scroller stays out so ancestor/descendant filtering cannot trap both.
        if allowScrollFocus, isBareContentScroller(view) {
            let start = result.count
            for subview in view.subviews {
                collect(from: subview, into: &result, excludingContainerSubtree: excludingContainerSubtree, allowScrollFocus: allowScrollFocus)
            }
            if result.count == start {
                result.append(view)
            }
            return
        }

        for subview in view.subviews {
            collect(from: subview, into: &result, excludingContainerSubtree: excludingContainerSubtree, allowScrollFocus: allowScrollFocus)
        }
    }

    /// Focusable descendants of `host` (not `host` itself). Walks into a
    /// focusable host so a cell and its switch can both participate.
    /// Does not adopt content-scroll targets; cell interiors keep item navigation.
    static func collectFocusableDescendants(in host: UIView) -> [UIView] {
        var result: [UIView] = []
        for subview in host.subviews {
            collect(from: subview, into: &result, excludingContainerSubtree: nil, allowScrollFocus: false)
        }
        return result
    }

    private static func collectFlattenedInterior(from view: UIView, into result: inout [UIView]) {
        for subview in view.subviews {
            guard !subview.isHidden, subview.alpha > 0.01 else { continue }

            if let nested = subview as? FocusContainer, subview.isFocusable, nested.canEnterFocus {
                collectFlattenedInterior(from: subview, into: &result)
                continue
            }

            if subview.isFocusable {
                result.append(subview)
                continue
            }

            collectFlattenedInterior(from: subview, into: &result)
        }
    }

    /// Nearest enterable FocusContainer ancestor (or the view itself).
    static func focusContainer(for view: UIView) -> (UIView & FocusContainer)? {
        var current: UIView? = view
        while let candidate = current {
            if let _ = candidate as? FocusContainer, candidate.isFocusable {
                return candidate as? (UIView & FocusContainer)
            }
            current = candidate.superview
        }
        return nil
    }

    // MARK: - Content scroll focus

    /// Scroll view that can take focus only because nothing inside it can, while its content overflows.
    /// Enterable collections and views that opted into normal focus are excluded.
    static func isContentScrollFocusTarget(_ view: UIView) -> Bool {
        guard let scrollView = view as? UIScrollView else { return false }
        if let container = view as? FocusContainer, view.isFocusable {
            if container.canEnterFocus { return false }
        } else if view.isFocusable {
            return false
        }
        guard isBareContentScroller(scrollView) else { return false }
        return !hasLegacyFocusableDescendant(scrollView)
    }

    /// Move `scrollView` one step along `direction`. Returns false when that axis cannot move any further.
    @discardableResult
    static func scrollContentFocus(_ scrollView: UIScrollView, direction: FocusDirection) -> Bool {
        let range = contentScrollRange(of: scrollView)
        let vertical = !direction.isHorizontal
        let lower = vertical ? range.minY : range.minX
        let upper = vertical ? range.maxY : range.maxX
        guard upper - lower > scrollFocusOverflowEpsilon else { return false }

        // Step from the spring's destination so a repeat during the ease still advances one chunk.
        let origin = ContentScrollDriver.shared.intendedOffset(of: scrollView)
        let current = vertical ? origin.y : origin.x
        let movingForward = direction == .down || direction == .right
        if movingForward {
            guard current < upper - scrollFocusOverflowEpsilon else { return false }
        } else {
            guard current > lower + scrollFocusOverflowEpsilon else { return false }
        }

        let viewport = vertical
            ? scrollView.bounds.height - scrollView.adjustedContentInset.top - scrollView.adjustedContentInset.bottom
            : scrollView.bounds.width - scrollView.adjustedContentInset.left - scrollView.adjustedContentInset.right
        let step = max(scrollFocusStepFloor, viewport * scrollFocusStepRatio)
        let proposed = current + (movingForward ? step : -step)
        let next = min(max(proposed, lower), upper)
        guard abs(next - current) > 0.5 else { return false }

        var offset = origin
        if vertical {
            offset.y = next
        } else {
            offset.x = next
        }
        ContentScrollDriver.shared.animate(scrollView, to: offset)
        return true
    }

    /// Enabled, non-paging scroller whose content is larger than the viewport. Ignores descendants.
    private static func isBareContentScroller(_ view: UIView) -> Bool {
        guard let scrollView = view as? UIScrollView else { return false }
        guard scrollView.isScrollEnabled, !scrollView.isPagingEnabled else { return false }
        guard scrollView.bounds.width > 0.5, scrollView.bounds.height > 0.5 else { return false }
        return contentOverflows(scrollView)
    }

    private struct ContentScrollRange {
        var minX: CGFloat
        var maxX: CGFloat
        var minY: CGFloat
        var maxY: CGFloat
    }

    private static func contentScrollRange(of scrollView: UIScrollView) -> ContentScrollRange {
        let inset = scrollView.adjustedContentInset
        let minX = -inset.left
        let minY = -inset.top
        let rawMaxX = scrollView.contentSize.width - scrollView.bounds.width + inset.right
        let rawMaxY = scrollView.contentSize.height - scrollView.bounds.height + inset.bottom
        return ContentScrollRange(
            minX: minX,
            maxX: max(minX, rawMaxX),
            minY: minY,
            maxY: max(minY, rawMaxY)
        )
    }

    private static func contentOverflows(_ scrollView: UIScrollView) -> Bool {
        let range = contentScrollRange(of: scrollView)
        return range.maxX - range.minX > scrollFocusOverflowEpsilon
            || range.maxY - range.minY > scrollFocusOverflowEpsilon
    }

    /// Today's focusable-descendant rule, without treating content-scroll targets as focusable.
    private static func hasLegacyFocusableDescendant(_ view: UIView) -> Bool {
        for subview in view.subviews where legacyFocusableExists(in: subview) {
            return true
        }
        return false
    }

    private static func legacyFocusableExists(in view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0.01 else { return false }
        if let container = view as? FocusContainer, view.isFocusable {
            if container.canEnterFocus { return true }
            return hasLegacyFocusableDescendant(view)
        }
        if view.isFocusable { return true }
        return hasLegacyFocusableDescendant(view)
    }

    // MARK: - Initial focus

    /// First focus: on-screen candidate closest to the top-leading corner.
    static func initialCandidate(in root: UIView) -> UIView? {
        let visibleBounds = searchBounds(for: root)
        let candidates = visibleCandidates(from: collectCandidates(in: root, allowScrollFocus: true), visibleBounds: visibleBounds)
        guard !candidates.isEmpty else { return nil }

        return candidates.min { lhs, rhs in
            preferTopLeft(frameInWindow(of: lhs), frameInWindow(of: rhs))
        }
    }

    private static func preferTopLeft(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let lhsMetric = lhs.minY + lhs.minX
        let rhsMetric = rhs.minY + rhs.minX
        if abs(lhsMetric - rhsMetric) > 0.5 { return lhsMetric < rhsMetric }
        if abs(lhs.minY - rhs.minY) > 0.5 { return lhs.minY < rhs.minY }
        return lhs.minX < rhs.minX
    }

    // MARK: - Directional search

    /// Next focus from `origin` under `root`. Returns nil when nothing is in-heading (caller may scroll).
    /// `additionalRoots` are searched too (chrome that is not a descendant of `root`).
    static func nextCandidate(
        from origin: UIView,
        direction: FocusDirection,
        in root: UIView,
        originFrame: CGRect? = nil,
        excludingContainerSubtree: UIView? = nil,
        additionalRoots: [UIView] = []
    ) -> UIView? {
        let frame = originFrame ?? frameInWindow(of: origin)
        var collected = collectCandidates(in: root, excludingContainerSubtree: excludingContainerSubtree, allowScrollFocus: true)
        for extra in additionalRoots {
            guard extra !== root, extra !== excludingContainerSubtree else { continue }
            if extra.isDescendant(of: root) { continue }
            if let excluded = excludingContainerSubtree, extra.isDescendant(of: excluded) { continue }
            collected.append(contentsOf: collectCandidates(in: extra, excludingContainerSubtree: excludingContainerSubtree, allowScrollFocus: true))
        }
        var bounds = searchBounds(for: root) ?? searchBounds(for: origin)
        for extra in additionalRoots {
            if let extraBounds = searchBounds(for: extra) {
                bounds = bounds.map { $0.union(extraBounds) } ?? extraBounds
            }
        }
        let candidates = visibleCandidates(
            from: collected.filter {
                $0 !== origin && !$0.isDescendant(of: origin) && !origin.isDescendant(of: $0)
            },
            visibleBounds: bounds
        )
        if !direction.isHorizontal {
            if let bandHit = nearestVertical(
                from: frame,
                direction: direction,
                candidates: candidates,
                origin: origin,
                root: root,
                excludingContainerSubtree: excludingContainerSubtree
               ) {
                return bandHit
            }
            return nearestByCenterDistance(from: frame, direction: direction, candidates: candidates)
        }
        if let bounds,
           let rowHit = bestCandidate(
            from: frame,
            direction: direction,
            candidates: candidates,
            searchBounds: bounds,
            expandPolicy: .none,
            geometry: .collectionItemFrame
           ) {
            return rowHit
        }
        return nearestByCenterDistance(from: frame, direction: direction, candidates: candidates)
    }

    /// Up/down column. The focused view's x-range is the first band: a button
    /// at window x 0...100 only sees views that intersect that strip. The
    /// winner is the closest center, not the smallest vertical gap. An empty
    /// band widens to each ancestor. A long title's pencil sits outside Play's
    /// width but inside the detail pane, so that pane is searched before the
    /// other column's cells.
    private static func nearestVertical(
        from originFrame: CGRect,
        direction: FocusDirection,
        candidates: [UIView],
        origin: UIView,
        root: UIView,
        excludingContainerSubtree: UIView?
    ) -> UIView? {
        if let hit = nearestInVerticalBand(
            from: originFrame,
            direction: direction,
            candidates: candidates,
            minX: originFrame.minX,
            maxX: originFrame.maxX
        ) {
            return hit
        }

        var coveredMinX = originFrame.minX
        var coveredMaxX = originFrame.maxX
        var ancestor = origin.superview
        while let view = ancestor {
            if let excluded = excludingContainerSubtree, view === excluded || view.isDescendant(of: excluded) {
                break
            }
            if view !== root, !view.isDescendant(of: root) {
                break
            }
            let band = frameInWindow(of: view)
            let widens = band.minX < coveredMinX - 0.5 || band.maxX > coveredMaxX + 0.5
            if widens,
               let hit = nearestInVerticalBand(
                from: originFrame,
                direction: direction,
                candidates: candidates,
                minX: band.minX,
                maxX: band.maxX
               ) {
                return hit
            }
            if widens {
                coveredMinX = min(coveredMinX, band.minX)
                coveredMaxX = max(coveredMaxX, band.maxX)
            }
            if view === root { break }
            ancestor = view.superview
        }
        return nil
    }

    /// In-heading view in [minX, maxX] whose center is closest to `originFrame`.
    private static func nearestInVerticalBand(
        from originFrame: CGRect,
        direction: FocusDirection,
        candidates: [UIView],
        minX: CGFloat,
        maxX: CGFloat
    ) -> UIView? {
        guard maxX - minX > 0.5 else { return nil }
        let narrowed = candidates.filter { view in
            let frame = scoringFrame(for: view, direction: direction, geometry: .collectionItemFrame)
            return frame.maxX > minX + 0.5 && frame.minX < maxX - 0.5
        }
        return nearestByCenterDistance(from: originFrame, direction: direction, candidates: narrowed)
    }

    /// Straight-line distance between centers. Main-axis gap is not the sort key:
    /// a side cell whose edge is near the button can still have a farther center.
    private static func nearestByCenterDistance(
        from originFrame: CGRect,
        direction: FocusDirection,
        candidates: [UIView]
    ) -> UIView? {
        let originCenter = CGPoint(x: originFrame.midX, y: originFrame.midY)
        var bestView: UIView?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        var bestTie = CGFloat.greatestFiniteMagnitude
        for view in candidates {
            let frame = scoringFrame(for: view, direction: direction, geometry: .collectionItemFrame)
            guard isInHeading(frame, of: originFrame, direction: direction) else { continue }
            let distance = hypot(frame.midX - originCenter.x, frame.midY - originCenter.y)
            let tie = frame.minY * 10000 + frame.minX
            let closer = distance + 0.5 < bestDistance
            let tied = abs(distance - bestDistance) <= 0.5 && tie < bestTie
            if bestView == nil || closer || tied {
                bestView = view
                bestDistance = distance
                bestTie = tie
            }
        }
        return bestView
    }

    /// Mini-page search inside `host` (a collection cell, header, or similar).
    /// `host` is the search root, not a candidate. Inner views use their own
    /// frames; up/down may fan out only within `host`.
    static func nextCandidate(
        from origin: UIView,
        direction: FocusDirection,
        insideHost host: UIView
    ) -> UIView? {
        let inners = collectFocusableDescendants(in: host)
        let group: [UIView]
        if origin !== host {
            group = inners.filter { $0 !== origin && !$0.isDescendant(of: origin) }
        } else {
            group = inners
        }
        guard !group.isEmpty else { return nil }
        return bestCandidate(
            from: frameInWindow(of: origin),
            direction: direction,
            candidates: group,
            searchBounds: frameInWindow(of: host),
            expandPolicy: .verticalOnly,
            geometry: .viewFrame
        )
    }

    /// Geometric pick among views.
    static func bestCandidate(
        from originFrame: CGRect,
        direction: FocusDirection,
        candidates: [UIView],
        searchBounds: CGRect? = nil,
        expandPolicy: ExpandPolicy = .verticalOnly,
        geometry: GeometryPolicy = .collectionItemFrame
    ) -> UIView? {
        guard !candidates.isEmpty else { return nil }
        let frames = candidates.map { scoringFrame(for: $0, direction: direction, geometry: geometry) }
        let bounds = searchBounds ?? boundsSpanned(by: originFrame, frames: frames)
        guard let index = bestFrameIndex(
            from: originFrame,
            direction: direction,
            frames: frames,
            searchBounds: bounds,
            expandPolicy: expandPolicy
        ) else {
            return nil
        }
        return candidates[index]
    }

    /// Top-leading view among already-collected candidates (own frames).
    static func topLeadingCandidate(among views: [UIView]) -> UIView? {
        views.min { lhs, rhs in
            preferTopLeft(frameInWindow(of: lhs), frameInWindow(of: rhs))
        }
    }

    /// Geometric pick among raw frames (content space or window space).
    ///
    /// `.all` keeps the row or column when one exists, then takes the nearest
    /// in-heading target (a side pane, once the lane is empty).
    static func bestFrameIndex(
        from originFrame: CGRect,
        direction: FocusDirection,
        frames: [CGRect],
        searchBounds: CGRect,
        expandPolicy: ExpandPolicy = .verticalOnly,
        wideTargetContainingOriginSharesLane: Bool = false
    ) -> Int? {
        func pick(expandCrossAxis: Bool) -> Int? {
            pickIndex(
                from: originFrame,
                direction: direction,
                frames: frames,
                bounds: searchBounds,
                expandCrossAxis: expandCrossAxis,
                wideTargetContainingOriginSharesLane: wideTargetContainingOriginSharesLane
            )
        }
        switch expandPolicy {
        case .none:
            return pick(expandCrossAxis: false)
        case .verticalOnly:
            return pick(expandCrossAxis: !direction.isHorizontal)
        case .all:
            if let lane = pick(expandCrossAxis: false) {
                return lane
            }
            return pick(expandCrossAxis: true)
        }
    }

    /// Heading half-plane used to query layout attributes.
    static func headingSearchRect(
        from origin: CGRect,
        direction: FocusDirection,
        bounds: CGRect,
        expandCrossAxis: Bool
    ) -> CGRect {
        searchRect(from: origin, direction: direction, bounds: bounds, expandCrossAxis: expandCrossAxis)
    }

    private static func pickIndex(
        from origin: CGRect,
        direction: FocusDirection,
        frames: [CGRect],
        bounds: CGRect,
        expandCrossAxis: Bool,
        wideTargetContainingOriginSharesLane: Bool
    ) -> Int? {
        let beam = searchRect(from: origin, direction: direction, bounds: bounds, expandCrossAxis: expandCrossAxis)
        guard beam.width > 0.5, beam.height > 0.5 else { return nil }

        var bestIndex: Int?
        var bestScore: Score?

        for (index, target) in frames.enumerated() {
            guard let score = score(
                from: origin,
                to: target,
                direction: direction,
                beam: beam,
                requireLane: !expandCrossAxis,
                wideTargetContainingOriginSharesLane: wideTargetContainingOriginSharesLane
            ) else {
                continue
            }
            if bestScore == nil || score < bestScore! {
                bestIndex = index
                bestScore = score
            }
        }
        return bestIndex
    }

    /// Empty containers are not candidates; this is only a fallback if one slips through.
    private static func scoringFrame(
        for candidate: UIView,
        direction: FocusDirection,
        geometry: GeometryPolicy
    ) -> CGRect {
        if geometry == .collectionItemFrame,
           let itemFrame = collectionItemFrameInWindow(for: candidate) {
            return itemFrame
        }
        if geometry == .collectionItemFrame,
           let container = candidate as? (UIView & FocusContainer),
           container.isFocusable,
           let entryFrame = container.focusEntryFrame(from: direction) {
            return entryFrame
        }
        return frameInWindow(of: candidate)
    }

    /// Prefer the cell/supplementary layout frame so an off-axis inner switch
    /// still represents its item in page-level competition.
    static func collectionItemFrameInWindow(for view: UIView) -> CGRect? {
        guard let window = view.window else { return nil }
        var current: UIView? = view
        while let candidate = current {
            if let cell = candidate as? UICollectionViewCell,
               let collectionView = cell.superview as? UICollectionView,
               collectionView.isFocusable,
               let indexPath = collectionView.indexPath(for: cell),
               let attributes = collectionView.layoutAttributesForItem(at: indexPath) {
                return collectionView.convert(attributes.frame, to: window)
            }
            if let reusable = candidate as? UICollectionReusableView,
               reusable.superview is UICollectionView,
               let collectionView = reusable.superview as? UICollectionView,
               collectionView.isFocusable {
                for section in 0..<collectionView.numberOfSections {
                    for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
                        let indexPath = IndexPath(item: 0, section: section)
                        if collectionView.supplementaryView(forElementKind: kind, at: indexPath) === reusable,
                           let attributes = collectionView.layoutAttributesForSupplementaryElement(ofKind: kind, at: indexPath) {
                            return collectionView.convert(attributes.frame, to: window)
                        }
                    }
                }
            }
            if candidate is UICollectionView { break }
            current = candidate.superview
        }
        return nil
    }

    /// Any on-screen pixel is enough. Fully off-screen views are skipped.
    private static func visibleCandidates(from candidates: [UIView], visibleBounds: CGRect?) -> [UIView] {
        guard let bounds = visibleBounds else { return candidates }
        return candidates.filter { isVisibleInWindow(frameInWindow(of: $0), visibleBounds: bounds) }
    }

    private static func isVisibleInWindow(_ frame: CGRect, visibleBounds: CGRect) -> Bool {
        guard frame.width > 0, frame.height > 0 else { return false }
        let intersection = frame.intersection(visibleBounds)
        return !intersection.isNull && intersection.width > 0.5 && intersection.height > 0.5
    }

    // MARK: - Scoring

    /// Smaller is better. Nearest ahead on the heading, then less side gap.
    private struct Score: Comparable {
        let mainDistance: CGFloat
        let transverseGap: CGFloat
        let tieBreak: CGFloat

        static func < (lhs: Score, rhs: Score) -> Bool {
            if abs(lhs.mainDistance - rhs.mainDistance) > 0.5 {
                return lhs.mainDistance < rhs.mainDistance
            }
            if abs(lhs.transverseGap - rhs.transverseGap) > 0.5 {
                return lhs.transverseGap < rhs.transverseGap
            }
            return lhs.tieBreak < rhs.tieBreak
        }
    }

    private static func score(
        from origin: CGRect,
        to target: CGRect,
        direction: FocusDirection,
        beam: CGRect,
        requireLane: Bool,
        wideTargetContainingOriginSharesLane: Bool
    ) -> Score? {
        guard isInHeading(target, of: origin, direction: direction) else { return nil }
        if requireLane {
            guard sharesLane(
                origin,
                target,
                direction: direction,
                wideTargetContainingOriginSharesLane: wideTargetContainingOriginSharesLane
            ) else { return nil }
        }

        let hit = target.intersection(beam)
        guard !hit.isNull, hit.width > 0.5, hit.height > 0.5 else { return nil }

        return Score(
            mainDistance: mainAxisDistance(from: origin, to: target, direction: direction),
            transverseGap: crossAxisGap(from: origin, to: target, direction: direction),
            tieBreak: target.minY * 10000 + target.minX
        )
    }

    /// Center must sit further along the heading, and the target must actually
    /// start further on that axis. A full-width header that contains a cell
    /// has a further center but a smaller minX — it is not "to the right".
    static func isInHeading(_ target: CGRect, of origin: CGRect, direction: FocusDirection) -> Bool {
        switch direction {
        case .up:
            return target.midY < origin.midY - 0.5 && target.maxY < origin.maxY - 0.5
        case .down:
            return target.midY > origin.midY + 0.5 && target.minY > origin.minY + 0.5
        case .left:
            return target.midX < origin.midX - 0.5 && target.maxX < origin.maxX - 0.5
        case .right:
            return target.midX > origin.midX + 0.5 && target.minX > origin.minX + 0.5
        }
    }

    /// Lane pass: the two frames must overlap enough on the cross axis.
    /// A few pixels of contact from beam padding is not a shared row or column.
    ///
    /// Up/down: a target much wider than the origin is not the same column
    /// unless the overlap covers a real share of that width. A narrow icon must
    /// not lock onto a full-width row. A narrower target inside a wide origin
    /// still counts, so Play can move up to the pencil above it.
    ///
    /// Left/right: overlap is judged against the shorter height. A tall card
    /// beside a one-line row still shares that row, because the row sits inside
    /// the card's vertical span. Judging it against the tall card skips the
    /// neighbor and the full-width cell then has nowhere to move.
    ///
    /// `wideTargetContainingOriginSharesLane`: a section header is much wider
    /// than a cover, but the cover sits inside it. Collection search treats
    /// that header as the same column, so it wins over the next cover. Page
    /// search leaves this off.
    static func sharesLane(
        _ origin: CGRect,
        _ target: CGRect,
        direction: FocusDirection,
        wideTargetContainingOriginSharesLane: Bool = false
    ) -> Bool {
        let overlap: CGFloat
        let originCross: CGFloat
        let targetCross: CGFloat
        if direction.isHorizontal {
            overlap = min(origin.maxY, target.maxY) - max(origin.minY, target.minY)
            originCross = origin.height
            targetCross = target.height
        } else {
            overlap = min(origin.maxX, target.maxX) - max(origin.minX, target.minX)
            originCross = origin.width
            targetCross = target.width
        }
        let smaller = min(originCross, targetCross)
        guard overlap > sameRowOverlapFloor, smaller > 0.5 else { return false }
        if !direction.isHorizontal,
           targetCross > originCross * 2,
           overlap < targetCross * sameRowOverlapRatio {
            if wideTargetContainingOriginSharesLane,
               overlap >= originCross * sameRowOverlapRatio {
                return true
            }
            return false
        }
        return overlap >= smaller * sameRowOverlapRatio
    }

    /// Distance to the target's near edge along the heading. Symmetric for reverse.
    static func mainAxisDistance(from origin: CGRect, to target: CGRect, direction: FocusDirection) -> CGFloat {
        switch direction {
        case .right: return target.minX - origin.maxX
        case .left: return origin.minX - target.maxX
        case .down: return target.minY - origin.maxY
        case .up: return origin.minY - target.maxY
        }
    }

    /// Gap between the two intervals on the cross axis (0 when they overlap).
    private static func crossAxisGap(from origin: CGRect, to target: CGRect, direction: FocusDirection) -> CGFloat {
        if direction.isHorizontal {
            if target.maxY < origin.minY { return origin.minY - target.maxY }
            if target.minY > origin.maxY { return target.minY - origin.maxY }
            return 0
        }
        if target.maxX < origin.minX { return origin.minX - target.maxX }
        if target.minX > origin.maxX { return target.minX - origin.maxX }
        return 0
    }

    /// Beam along the heading. Narrow pass is the origin lane (with a little pad).
    /// Expanded pass uses the full search bounds on the cross axis.
    /// Main-axis start is the origin's near edge so overlapping views are included.
    private static func searchRect(
        from origin: CGRect,
        direction: FocusDirection,
        bounds: CGRect,
        expandCrossAxis: Bool
    ) -> CGRect {
        switch direction {
        case .right:
            let lane = horizontalLane(origin: origin, bounds: bounds, expand: expandCrossAxis)
            return CGRect(x: origin.minX, y: lane.origin, width: max(0, bounds.maxX - origin.minX), height: lane.size)
        case .left:
            let lane = horizontalLane(origin: origin, bounds: bounds, expand: expandCrossAxis)
            return CGRect(x: bounds.minX, y: lane.origin, width: max(0, origin.maxX - bounds.minX), height: lane.size)
        case .down:
            let lane = verticalLane(origin: origin, bounds: bounds, expand: expandCrossAxis)
            return CGRect(x: lane.origin, y: origin.minY, width: lane.size, height: max(0, bounds.maxY - origin.minY))
        case .up:
            let lane = verticalLane(origin: origin, bounds: bounds, expand: expandCrossAxis)
            return CGRect(x: lane.origin, y: bounds.minY, width: lane.size, height: max(0, origin.maxY - bounds.minY))
        }
    }

    private static func horizontalLane(origin: CGRect, bounds: CGRect, expand: Bool) -> (origin: CGFloat, size: CGFloat) {
        if expand { return (bounds.minY, bounds.height) }
        let pad = max(lanePadFloor, origin.height * lanePadRatio)
        let minY = max(bounds.minY, origin.minY - pad)
        let maxY = min(bounds.maxY, origin.maxY + pad)
        return (minY, max(0, maxY - minY))
    }

    private static func verticalLane(origin: CGRect, bounds: CGRect, expand: Bool) -> (origin: CGFloat, size: CGFloat) {
        if expand { return (bounds.minX, bounds.width) }
        let pad = max(lanePadFloor, origin.width * lanePadRatio)
        let minX = max(bounds.minX, origin.minX - pad)
        let maxX = min(bounds.maxX, origin.maxX + pad)
        return (minX, max(0, maxX - minX))
    }

    /// On-screen portion of `view` in window space. Sheets expand to the sheet, not the window.
    private static func searchBounds(for view: UIView) -> CGRect? {
        guard let window = view.window else { return nil }
        let rootFrame = view.convert(view.bounds, to: window)
        let intersection = rootFrame.intersection(window.bounds)
        if intersection.isNull || intersection.width < 0.5 || intersection.height < 0.5 {
            return window.bounds
        }
        return intersection
    }

    private static func boundsSpanned(by origin: CGRect, frames: [CGRect]) -> CGRect {
        frames.reduce(origin) { $0.union($1) }
    }

    // MARK: - Geometry helpers

    /// Window frame used for pathfinding. Ignores this view's own transform so a
    /// focus lift (scale + translate up) does not make same-row siblings look
    /// like they sit below. Ancestor transforms (carousel layout) are kept.
    static func frameInWindow(of view: UIView) -> CGRect {
        guard let window = view.window else { return view.frame }
        if view.focusEffect, view.transform != .identity, let superview = view.superview {
            let size = view.bounds.size
            let untransformed = CGRect(
                x: view.center.x - size.width / 2,
                y: view.center.y - size.height / 2,
                width: size.width,
                height: size.height
            )
            return superview.convert(untransformed, to: window)
        }
        return view.convert(view.bounds, to: window)
    }

    /// Scroll an ordinary UIScrollView ancestor so `view` is on-screen.
    /// Collection containers scroll themselves; paging parents must not move.
    static func ensureVisible(_ view: UIView) {
        var current = view.superview
        while let candidate = current {
            if candidate is UICollectionView {
                return
            }
            if let scrollView = candidate as? UIScrollView, !scrollView.isPagingEnabled {
                let frame = view.convert(view.bounds, to: scrollView)
                let visible = scrollView.bounds.inset(by: scrollView.adjustedContentInset)
                if !visible.contains(frame) {
                    scrollView.scrollRectToVisible(frame.insetBy(dx: -8, dy: -8), animated: true)
                }
            }
            current = candidate.superview
        }
    }
}

/// Eases a content-scroll focus step. Repeat keys move the destination; velocity carries over,
/// so `setContentOffset(animated:)` is never stacked.
private final class ContentScrollDriver: NSObject {
    static let shared = ContentScrollDriver()

    private weak var scrollView: UIScrollView?
    private var target = CGPoint.zero
    private var velocity = CGPoint.zero
    private var link: CADisplayLink?

    func intendedOffset(of scrollView: UIScrollView) -> CGPoint {
        if self.scrollView === scrollView, link != nil {
            return target
        }
        return scrollView.contentOffset
    }

    func animate(_ scrollView: UIScrollView, to target: CGPoint) {
        if self.scrollView !== scrollView {
            velocity = .zero
        }
        self.scrollView = scrollView
        self.target = target
        guard link == nil else { return }

        if scrollView.layer.animationKeys()?.isEmpty == false {
            if let presented = scrollView.layer.presentation()?.bounds.origin {
                scrollView.layer.removeAllAnimations()
                scrollView.setContentOffset(presented, animated: false)
            } else {
                scrollView.layer.removeAllAnimations()
            }
        }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let scrollView, scrollView.window != nil else {
            stop()
            return
        }
        if scrollView.isTracking || scrollView.isDragging {
            stop()
            return
        }

        let dt = CGFloat(min(max(link.targetTimestamp - link.timestamp, 1.0 / 120), 1.0 / 30))
        let position = scrollView.contentOffset
        let dx = target.x - position.x
        let dy = target.y - position.y
        let lead = max(abs(dx), abs(dy))
        // One step eases. A held key runs the target further ahead, and the spring tightens to keep up.
        let response: CGFloat = lead > 360 ? 0.22 : 0.45
        let dampingRatio: CGFloat = 0.92
        let omega = 2 * CGFloat.pi / response
        let limits = limits(of: scrollView)
        let nextX = step(delta: dx, velocity: &velocity.x, position: position.x, lower: limits.minX, upper: limits.maxX, dt: dt, omega: omega, dampingRatio: dampingRatio)
        let nextY = step(delta: dy, velocity: &velocity.y, position: position.y, lower: limits.minY, upper: limits.maxY, dt: dt, omega: omega, dampingRatio: dampingRatio)

        if abs(target.x - nextX) < 0.5, abs(target.y - nextY) < 0.5, abs(velocity.x) < 8, abs(velocity.y) < 8 {
            apply(target, to: scrollView, limits: limits)
            stop()
            return
        }
        apply(CGPoint(x: nextX, y: nextY), to: scrollView, limits: limits)
    }

    private func step(
        delta: CGFloat,
        velocity: inout CGFloat,
        position: CGFloat,
        lower: CGFloat,
        upper: CGFloat,
        dt: CGFloat,
        omega: CGFloat,
        dampingRatio: CGFloat
    ) -> CGFloat {
        let acceleration = omega * omega * delta - 2 * dampingRatio * omega * velocity
        velocity += acceleration * dt
        var next = position + velocity * dt
        if next <= lower {
            next = lower
            velocity = 0
        } else if next >= upper {
            next = upper
            velocity = 0
        }
        return next
    }

    private func limits(of scrollView: UIScrollView) -> (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat) {
        let inset = scrollView.adjustedContentInset
        let minX = -inset.left
        let minY = -inset.top
        let maxX = max(minX, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        return (minX, maxX, minY, maxY)
    }

    private func apply(
        _ point: CGPoint,
        to scrollView: UIScrollView,
        limits: (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat)
    ) {
        let x = min(max(point.x, limits.minX), limits.maxX)
        let y = min(max(point.y, limits.minY), limits.maxY)
        guard abs(x - scrollView.contentOffset.x) > 0.01 || abs(y - scrollView.contentOffset.y) > 0.01 else { return }
        scrollView.setContentOffset(CGPoint(x: x, y: y), animated: false)
    }

    private func stop() {
        link?.invalidate()
        link = nil
        velocity = .zero
        scrollView = nil
    }
}
