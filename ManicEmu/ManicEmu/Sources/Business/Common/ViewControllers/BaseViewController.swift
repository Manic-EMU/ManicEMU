//
//  BaseViewController.swift
//  ManicEmu
//
//  Created by Aoshuang Lee on 2024/12/25.
//  Copyright © 2024 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

class BaseViewController: UIViewController {
    fileprivate var orientationNotification: Any? = nil
    
    private var fullScreen: Bool = false
#if os(tvOS)
    /// Set while the windowed sheet is sliding, so layout does not overwrite the transform.
    fileprivate var isTVSheetTransitioning = false
#endif
    
    /// Whether to hide the presenting dimming view when presented.
    var hideDimmingViewWhenPresent: Bool {
        if PlayViewController.isGaming {
            return true
        }
        
        if let presentingViewController, String(describing: type(of: presentingViewController)) == "SheetTarget" {
            return true
        }
        
        return false
    }
    
    var enableBackgroundMask: Bool = true {
        didSet {
            backgroundMaskView?.isHidden = !enableBackgroundMask
        }
    }
    
    var backgroundMaskView: PageBackgroundMaskView? = nil
    
#if os(tvOS)
    var enableBackgroundDecoration: Bool = true
#endif
    
    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        Log.verbose("⚠️ \(objectInfo(self)) init")
        initConfigs()
    }
    
    init(fullScreen: Bool) {
        super.init(nibName: nil, bundle: nil)
        Log.verbose("⚠️ \(objectInfo(self)) init")
        self.fullScreen = fullScreen
        initConfigs()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        Log.verbose("⚠️ \(objectInfo(self)) init")
        initConfigs()
    }
    
    func initConfigs() {
        #if os(tvOS)
        // tvOS has no form or page sheets. Full screen stays over-full-screen so a paused game underneath stays alive.
        // A windowed page uses a custom transition that slides in and out from the bottom, like ASSheetView.
        if fullScreen {
            modalPresentationStyle = .overFullScreen
            transitioningDelegate = nil
        } else {
            modalPresentationStyle = .custom
            transitioningDelegate = self
        }
        #else
        if UIDevice.isPad {
            modalPresentationStyle = .formSheet
            preferredContentSize = R.Size.PreferredContentSize
        }
        if fullScreen {
            modalPresentationStyle = .overFullScreen
        } else if let sheetPresentationController {
            sheetPresentationController.preferredCornerRadius = R.Size.CornerRadiusLarge
        }
        
        setupScreenEdgePanGestures()
        #endif
    }
    
    deinit {
        Log.verbose("✅ \(objectInfo(self)) deinit")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        let backgroundColor = R.Color.BackgroundPrimary
        view.backgroundColor = backgroundColor
        if let navigationBar = self.navigationController?.navigationBar {
            navigationBar.isTranslucent = false
            let appearance = UINavigationBarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = backgroundColor
            appearance.shadowColor = .clear
            navigationBar.standardAppearance = appearance
            navigationBar.scrollEdgeAppearance = appearance
            navigationBar.compactAppearance = appearance
        }
        
        if UIDevice.isPhone {
            let maskView = PageBackgroundMaskView()
            view.insertSubview(maskView, at: 0)
            maskView.snp.makeConstraints { make in
                make.leading.top.trailing.equalToSuperview()
                make.height.equalTo(R.Size.PageBackgroundMaskHeight(window: hostingWindow))
            }
            maskView.isHidden = !enableBackgroundMask
            backgroundMaskView = maskView
        }
        
#if os(tvOS)
        if enableBackgroundDecoration, let _ = presentingViewController {
            let backgroundView = ASSheetView.BackgroundView()
            view.addSubview(backgroundView)
            backgroundView.snp.makeConstraints { make in
                make.edges.equalToSuperview()
            }
        }
#endif
        
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let presentingViewController = self.presentingViewController, hideDimmingViewWhenPresent {
            presentingViewController.view.superview?.subviews.forEach({ view in
                if String(describing: type(of: view)) == "UIDimmingView" {
                    view.isHidden = true
                }
            })
        }
        #if !os(tvOS)
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        #endif
    }
    
#if os(tvOS)
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard let frame = tvWindowedFrame() else { return }
        view.layerCornerRadius = R.Size.CornerRadiusLarge
        // A frame write while the slide transform is active cancels the animation.
        guard !isTVSheetTransitioning else { return }
        view.frame = frame
    }
    
    /// Windowed card frame. Explicit `.fullScreen` presentations (the game) stay full screen.
    fileprivate func tvWindowedFrame() -> CGRect? {
        guard !fullScreen,
              modalPresentationStyle != .fullScreen,
              presentingViewController != nil,
              let window = UIWindow.applicationWindow else { return nil }
        return CGRect(center: window.center, size: R.Size.SheetWindowMaxSize)
    }
#endif
    
    override var presentingViewController: UIViewController? {
        if let vc = super.presentingViewController {
            return vc
        } else if let vc = self.navigationController?.presentingViewController {
            return vc
        }
        return nil
    }
    
    /// Presented pages own a FocusKit context. Home tabs are sibling roots activated by HomeViewController.
    /// Live emulation keeps FocusKit off; a paused game (GameOptions, etc.) can take a context.
    var shouldManageFocusContext: Bool {
        presentingViewController != nil && !PlayViewController.isEmulationActive
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if shouldManageFocusContext {
            pushOverlayFocusContext()
        }
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if shouldManageFocusContext {
            popFocusContext()
        }
    }
    
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
    }
    
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        #if !os(tvOS)
        OrientationLockPin.resistPortraitTransitionIfNeeded(to: size)
        #endif
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.setPreferredContentSize()
            self?.backgroundMaskView?.snp.updateConstraints { make in
                make.height.equalTo(R.Size.PageBackgroundMaskHeight(window: self?.hostingWindow))
            }
        }, completion: { _ in
            #if !os(tvOS)
            if #available(iOS 27.1, tvOS 27.1, *) {
                DuoTabletopKit.relayoutTabletopPanesIfNeeded()
            }
            #endif
        })
    }
    
    #if !os(tvOS)
    override var prefersStatusBarHidden: Bool {
        if let shouldHidden = UIViewController.shouldStatusBarHidden(window: hostingWindow,
                                                                     presentedViewController: presentedViewController) {
            return shouldHidden
        }
        return super.prefersStatusBarHidden
    }
    #endif
    
    fileprivate func setPreferredContentSize() {
        if UIDevice.isPad || UIDevice.isTV || UIDevice.isPhoneDuoInnerFullScreen {
            if let _ = self.presentingViewController { // Only when this controller is presented
                let size = R.Size.PreferredContentSize
                if self.preferredContentSize != size {
                    self.preferredContentSize = size
                }
            }
        }
    }
    
    #if !os(tvOS)
    fileprivate func setupScreenEdgePanGestures() {
        let delegate = (self as? UIGestureRecognizerDelegate) ?? nil
        view.addScreenEdgePanGesture(edges: .left, handler: { [weak self] gesture in
            if gesture.state == .began {
                guard let self = self else { return }
                self.handleScreenPanGesture(edges: .left, gesture: gesture)
            }
        }).delegate = delegate
        
        view.addScreenEdgePanGesture(edges: .right, handler: { [weak self] gesture in
            if gesture.state == .began {
                guard let self = self else { return }
                self.handleScreenPanGesture(edges: .right, gesture: gesture)
            }
        }).delegate = delegate
    }
    
    func handleScreenPanGesture(edges: UIRectEdge, gesture: UIScreenEdgePanGestureRecognizer) { }
    
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        return [.left, .right]
    }
    
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        OrientationLockPin.resolvedMask(for: hostingWindow)
    }
    
    @available(iOS 26.0, tvOS 26.0, *)
    override var prefersInterfaceOrientationLocked: Bool {
        if #available(iOS 27.1, tvOS 27.1, *), DuoTabletopKit.isTabletopActive {
            return DuoTabletopKit.isTabletopOrientationLocked
        }
        return OrientationLockPin.prefersLocked
    }
    #endif
    
}

#if os(tvOS)
extension BaseViewController: UIViewControllerTransitioningDelegate {
    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        guard presented.modalPresentationStyle == .custom, !fullScreen else { return nil }
        return TVWindowedSheetAnimator(isPresenting: true)
    }
    
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        guard dismissed.modalPresentationStyle == .custom, !fullScreen else { return nil }
        return TVWindowedSheetAnimator(isPresenting: false)
    }
    
    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
        guard presented.modalPresentationStyle == .custom, !fullScreen else { return nil }
        return TVWindowedSheetPresentationController(presentedViewController: presented, presenting: presenting)
    }
    
    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle {
        .none
    }
    
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}

/// Slides a windowed tvOS page up from the bottom and back down, matching ASSheetView's sheet motion.
private final class TVWindowedSheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool
    /// Same timings as ProHUD's sheet build-in / build-out.
    private let presentDuration: TimeInterval = 0.38
    private let dismissDuration: TimeInterval = 0.24
    
    init(isPresenting: Bool) {
        self.isPresenting = isPresenting
    }
    
    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        isPresenting ? presentDuration : dismissDuration
    }
    
    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        if isPresenting {
            animatePresentation(using: transitionContext)
        } else {
            animateDismissal(using: transitionContext)
        }
    }
    
    private func animatePresentation(using transitionContext: UIViewControllerContextTransitioning) {
        guard let toView = transitionContext.view(forKey: .to),
              let toController = transitionContext.viewController(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        let container = transitionContext.containerView
        container.addSubview(toView)
        let finalFrame = transitionContext.finalFrame(for: toController)
        toView.frame = finalFrame == .zero ? container.bounds : finalFrame
        toView.layoutIfNeeded()
        let sheet = toController as? BaseViewController
        sheet?.isTVSheetTransitioning = true
        let travel = offscreenTravel(for: toView, in: container)
        toView.transform = CGAffineTransform(translationX: 0, y: travel)
        UIView.animate(withDuration: presentDuration,
                       delay: 0,
                       usingSpringWithDamping: 1,
                       initialSpringVelocity: 0.5,
                       options: [.allowUserInteraction, .curveEaseOut]) {
            toView.transform = .identity
        } completion: { _ in
            let completed = !transitionContext.transitionWasCancelled
            toView.transform = .identity
            sheet?.isTVSheetTransitioning = false
            if completed {
                toView.frame = finalFrame == .zero ? toView.frame : finalFrame
            } else {
                toView.removeFromSuperview()
            }
            transitionContext.completeTransition(completed)
        }
    }
    
    private func animateDismissal(using transitionContext: UIViewControllerContextTransitioning) {
        guard let fromView = transitionContext.view(forKey: .from) else {
            transitionContext.completeTransition(false)
            return
        }
        let sheet = transitionContext.viewController(forKey: .from) as? BaseViewController
        sheet?.isTVSheetTransitioning = true
        let travel = offscreenTravel(for: fromView, in: transitionContext.containerView)
        UIView.animate(withDuration: dismissDuration, delay: 0, options: [.allowUserInteraction]) {
            fromView.transform = CGAffineTransform(translationX: 0, y: travel)
        } completion: { _ in
            let completed = !transitionContext.transitionWasCancelled
            sheet?.isTVSheetTransitioning = false
            if !completed {
                fromView.transform = .identity
            }
            transitionContext.completeTransition(completed)
        }
    }
    
    /// Distance that puts the card's top edge on the container's bottom edge, same as ProHUD's sheet translate-out.
    private func offscreenTravel(for view: UIView, in container: UIView) -> CGFloat {
        let travel = container.bounds.height - view.frame.minY
        return travel > 0 ? travel : container.bounds.height
    }
}

/// Keeps the presented view at the windowed card size. overFullScreen would reset it to the full container and cancel the slide.
private final class TVWindowedSheetPresentationController: UIPresentationController {
    override var shouldRemovePresentersView: Bool { false }
    
    override var frameOfPresentedViewInContainerView: CGRect {
        if let frame = (presentedViewController as? BaseViewController)?.tvWindowedFrame() {
            return frame
        }
        guard let containerView else { return .zero }
        return CGRect(center: CGPoint(x: containerView.bounds.midX, y: containerView.bounds.midY),
                      size: R.Size.SheetWindowMaxSize)
    }
    
    override func containerViewWillLayoutSubviews() {
        guard let presentedView else { return }
        if (presentedViewController as? BaseViewController)?.isTVSheetTransitioning == true {
            return
        }
        presentedView.transform = .identity
        presentedView.frame = frameOfPresentedViewInContainerView
        presentedView.layerCornerRadius = R.Size.CornerRadiusLarge
    }
    
    override func adaptivePresentationStyle(for traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}
#endif
