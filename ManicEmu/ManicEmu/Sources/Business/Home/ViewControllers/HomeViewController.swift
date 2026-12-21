//
//  HomeViewController.swift
//  ManicEmu
//
//  Created by Aoshuang Lee on 2024/12/25.
//  Copyright © 2024 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
#if os(iOS)
import SideMenu
#endif
import DNSPageView
import ColorfulX
import UniformTypeIdentifiers
import BlurUIKit

class HomeViewController: BaseViewController {
    
    private let gamesViewController = GamesViewController()
    
    /// Nil in tvOS Transfer mode. Import is not created, so it cannot be opened.
    private let importViewController: ImportViewController? = {
        guard HomeTabBar.allowsImport else { return nil }
        return ImportViewController()
    }()
    
    private let settingsViewController = SettingsViewController()
    
    private lazy var childControllers: [BaseViewController] = {
        let ordered: [BaseViewController?] = Locale.isRTLLanguage
            ? [settingsViewController, importViewController, gamesViewController]
            : [gamesViewController, importViewController, settingsViewController]
        return ordered.compactMap { $0 }
    }()
    
    private lazy var pageViewManager: PageViewManager = {
        let style = PageStyle()
        style.contentViewBackgroundColor = UIDevice.isPad ? UIColor(.dm, light: .white, dark: .black) : .clear
        let titles = HomeTabBar.allowsImport
            ? HomeTabBar.BarSelection.allCases.map { String($0.rawValue) }
            : childControllers.map { Self.pageTitle(for: $0) }
        let manager = PageViewManager(style: style, titles: titles, childViewControllers: childControllers)
        if UIDevice.isPhone {
            manager.contentView.backgroundColor = R.Color.BackgroundPrimary
            let backgroundMask = PageBackgroundMaskView()
            manager.contentView.insertSubview(backgroundMask, at: 0)
            backgroundMask.snp.makeConstraints { make in
                make.leading.top.trailing.equalToSuperview()
                make.height.equalTo(R.Size.PageBackgroundMaskHeight(window: hostingWindow))
            }
        }
        childControllers.forEach {
            addChild($0)
            $0.didMove(toParent: self)
        }
        return manager
    }()
    
    lazy var homeTabBar: HomeTabBar = {
        let view = HomeTabBar(orientation: UIDevice.isPhoneDuoCompactWidth ? .portrait : .landscape)
        view.selectionChange = { [weak self] selection in
            guard let self else { return }
            let page: Int
            if HomeTabBar.allowsImport {
                var mapped = selection
                if Locale.isRTLLanguage {
                    if mapped == .games {
                        mapped = .settings
                    } else if mapped == .settings {
                        mapped = .games
                    }
                }
                page = mapped.rawValue
            } else if let index = self.pageIndex(for: selection) {
                page = index
            } else {
                return
            }
            self.pageViewManager.setCurrentPage(page)
            switch selection {
            case .games:
                Log.debug("切换到游戏")
                if UIDevice.isPhone, self.view.preferredLayoutStyle == .landscape {
                    self.gamesViewController.view.masksToBounds = false
                }
                
            case .imports:
                Log.debug("切换到导入")
                if UIDevice.isPhone, self.view.preferredLayoutStyle == .landscape {
                    self.gamesViewController.view.masksToBounds = true
                }
                
            case .settings:
                Log.debug("切换到设置")
                settingsViewController.settingsListView.refreshCacheSize()
            }
            self.updateLandscapeBackgroundVisible()
            self.activateCurrentTabFocusContext()
        }
        view.isHidden = UIDevice.isPhone && !UIDevice.isPhoneDuo && self.view.preferredLayoutStyle == .landscape
        return view
    }()
    
    private lazy var homeTabBarBlurView: UIView = {
        let view = BlurUIKit.VariableBlurView()
        view.direction = .up
        view.maximumBlurRadius = 1
        view.dimmingAlpha = .interfaceStyle(lightModeAlpha: 0.05, darkModeAlpha: 0.05)
        view.dimmingTintColor = R.Color.BackgroundPrimary
        view.isHidden = self.view.preferredLayoutStyle == .landscape || UIDevice.isPhoneDuoCompactWidth
        return view
    }()
    
    ///横屏动态背景 所有tab横屏时可见 层级高于BaseViewController的PageBackgroundMaskView
    private lazy var landscapeBackgroundView: LandscapeBackgroundView = {
        let view = LandscapeBackgroundView()
        view.isHidden = true
        view.pauseRendering()
        return view
    }()
    
    private var homeSelectionChangeNotification: Any? = nil
    
    private var landscapeBackgroundNotification: Any? = nil
    
    /// D-pad ran off a tab edge; the following selection change should restore focus in the new tab.
    private var shouldHandoffTabFocus = false
    
    /// Last compact-width tab bar frame. Avoids rebuilding constraints every layout pass.
    private var appliedPhoneDuoTabBarFrame: CGRect?
    
    private var currentChildViewController: BaseViewController {
        switch homeTabBar.currentSelection {
        case .games:
            return gamesViewController
        case .imports:
            return importViewController ?? gamesViewController
        case .settings:
            return settingsViewController
        }
    }
    
    deinit {
        if let homeSelectionChangeNotification {
            NotificationCenter.default.removeObserver(homeSelectionChangeNotification)
        }
        if let landscapeBackgroundNotification {
            NotificationCenter.default.removeObserver(landscapeBackgroundNotification)
        }
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
#if SIDE_LOAD
        RommLibrary.shared.startAutoSync()
#endif
        view.backgroundColor = UIColor(.dm, light: .white, dark: .black)
        
        self.setupViews()
        
        //GameListLandscapeView上报的背景变更 只有横屏可见时才实时应用 否则先记录待横屏时应用
        landscapeBackgroundNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.LandscapeBackgroundChange, object: nil, queue: .main) { [weak self] notification in
            guard let self = self else { return }
            if let background = notification.object as? LandscapeBackgroundView.Background {
                self.landscapeBackgroundView.setBackground(background)
            }
        }
        
        updateLandscapeBackgroundVisible()
        
        homeSelectionChangeNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.HomeSelectionChange, object: nil, queue: .main) { [weak self] notification in
            guard let self = self else { return }
            if let selection = notification.object as? HomeTabBar.BarSelection {
                if !HomeTabBar.allowsImport && selection == .imports { return }
                if self.presentedViewController == nil {
                    if self.homeTabBar.currentSelection != selection {
                        self.homeTabBar.currentSelection = selection
                    }
                }
            }
        }
        
        if #available(iOS 26.0, tvOS 26.0, *), UIDevice.isLandscape {
            childControllers.forEach({ $0.view.isHidden = true })
        }
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        landscapeBackgroundView.setHomeVisible(true)
        if let coordinator = transitionCoordinator,
            let size = view.hostingWindow?.size {
            viewWillTransition(to: size, with: coordinator)
            childControllers.forEach { $0.viewWillTransition(to: size, with: coordinator) }
        }
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        activateCurrentTabFocusContext()
        
        if #available(iOS 26.0, tvOS 26.0, *) {
            childControllers.forEach({ $0.view.isHidden = false })
        }
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if currentChildViewController.hasFocusContext {
            currentChildViewController.popFocusContext()
        }
        landscapeBackgroundView.setHomeVisible(false)
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if UIDevice.isPhoneDuo {
            refreshPhoneDuoTabBarPlacementIfNeeded()
        }
    }
    
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        appliedPhoneDuoTabBarFrame = nil
        if UIDevice.isPhoneDuo {
            refreshPhoneDuoTabBarPlacementIfNeeded()
            homeTabBarBlurView.isHidden = self.view.preferredLayoutStyle == .landscape || UIDevice.isPhoneDuoCompactWidth
        }
    }
    
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.resignFirstResponder()
    }
    
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        super.present(viewControllerToPresent, animated: flag, completion: completion)
        self.resignFirstResponder()
    }
    
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        if !UIDevice.isIOS15 {
            NotificationCenter.default.post(name: R.NotificationName.ViewWillTransition, object: nil)
        }
        if currentChildViewController is GamesViewController {
            updateGamesFocusCommands(focusContext: currentChildViewController.focusContext)
        }
        coordinator.animate(alongsideTransition: { [weak self] _ in
            guard let self else { return }
            self.homeTabBarBlurView.isHidden = self.view.preferredLayoutStyle == .landscape || UIDevice.isPhoneDuoCompactWidth
            if UIDevice.isPhone {
                if let pageBackgroundMaskView = self.pageViewManager.contentView.subviews.first(where: { $0.isKind(of: PageBackgroundMaskView.self) }) {
                    pageBackgroundMaskView.snp.updateConstraints { make in
                        make.height.equalTo(R.Size.PageBackgroundMaskHeight(window: self.hostingWindow))
                    }
                }
            }
            self.updateLandscapeBackgroundVisible()
            if UIDevice.isIOS15 {
                NotificationCenter.default.post(name: R.NotificationName.ViewWillTransition, object: nil)
            }
            NotificationCenter.default.post(name: R.NotificationName.ViewAlongsideTransition, object: nil)
            self.homeTabBar.isHidden = UIDevice.isPhone && !UIDevice.isPhoneDuo && self.view.preferredLayoutStyle == .landscape
            if UIDevice.isPhoneDuo {
                self.updateHomeTabBarConstraints()
            }
        }, completion: { _ in
            NotificationCenter.default.post(name: R.NotificationName.ViewDidTransition, object: nil)
        })
    }
    
    #if !os(tvOS)
    override func handleScreenPanGesture(edges: UIRectEdge, gesture: UIScreenEdgePanGestureRecognizer) {
        childControllers[self.pageViewManager.currentIndex].handleScreenPanGesture(edges: edges, gesture: gesture)
    }
    #endif
    
    private func setupViews() {
        //横屏动态背景 插在自身PageBackgroundMaskView之上 分页内容之下
        if let backgroundMaskView {
            view.insertSubview(landscapeBackgroundView, aboveSubview: backgroundMaskView)
        } else {
            view.insertSubview(landscapeBackgroundView, at: 0)
        }
        landscapeBackgroundView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        
        view.addSubview(pageViewManager.contentView)
        pageViewManager.contentView.delegate = self
        pageViewManager.contentView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        if Locale.isRTLLanguage {
            DispatchQueue.main.asyncAfter(delay: 0.35) { [weak self] in
                guard let self else { return }
                let index = HomeTabBar.allowsImport
                    ? HomeTabBar.BarSelection.settings.rawValue
                    : (self.pageIndex(for: .settings) ?? 0)
                self.pageViewManager.setCurrentPage(index)
            }
        }
        
        view.addSubview(homeTabBarBlurView)
        view.addSubview(homeTabBar)
        homeTabBarBlurView.snp.makeConstraints { make in
            make.leading.trailing.bottom.equalToSuperview()
            make.top.equalTo(homeTabBar).offset(-R.Size.ContentSpaceLarge)
        }
        
        updateHomeTabBarConstraints()
    }
    
    ///根据横竖屏更新动态背景显隐 横屏时透明化分页容器与子页面使背景透出
    private func updateLandscapeBackgroundVisible() {
        let landscape = view.preferredLayoutStyle == .landscape
        if landscape {
            if UIDevice.isPhone || UIDevice.isTV {
                if landscapeBackgroundView.isHidden {
                    landscapeBackgroundView.isHidden = false
                }
                
                if getSelection() == .games {
                    gamesViewController.updateLandscapeBackgroundIfNeed()
                } else if !landscapeBackgroundView.isShaderMode {
                    landscapeBackgroundView.setBackground(LandscapeBackgroundView.Background.shader(reload: false), animated: false)
                }
                
                landscapeBackgroundView.resumeRendering()
            } else if UIDevice.isPad {
                if getSelection() == .games, landscapeBackgroundView.isHidden {
                    landscapeBackgroundView.isHidden = false
                    landscapeBackgroundView.resumeRendering()
                } else if getSelection() != .games, !landscapeBackgroundView.isHidden {
                    landscapeBackgroundView.isHidden = true
                    landscapeBackgroundView.pauseRendering()
                }
            }
        } else {
            landscapeBackgroundView.isHidden = true
            landscapeBackgroundView.pauseRendering()
        }
        
        //横屏时分页容器与已加载的子页面透明化 并隐藏各自的PageBackgroundMaskView 使动态背景透出
        if UIDevice.isPad || UIDevice.isTV {
            pageViewManager.contentView.collectionView.backgroundColor = landscape ? .clear : UIColor(.dm, light: .white, dark: .black)
        } else {
            pageViewManager.contentView.backgroundColor = landscape ? .clear : R.Color.BackgroundPrimary
            if let pageMaskView = pageViewManager.contentView.subviews.first(where: { $0.isKind(of: PageBackgroundMaskView.self) }) {
                pageMaskView.isHidden = landscape
            }
        }
        childControllers.filter {
#if os(tvOS)
            return true
#else
            return $0.isViewLoaded
#endif
        }.forEach {
            if UIDevice.isPad {
                if $0 is GamesViewController {
                    $0.view.backgroundColor = landscape ? .clear : R.Color.BackgroundPrimary
                }
            } else {
                $0.view.backgroundColor = landscape ? .clear : R.Color.BackgroundPrimary
                $0.backgroundMaskView?.isHidden = landscape ? true : !$0.enableBackgroundMask
            }
        }
    }
    
    private func updateHomeTabBarConstraints() {
        if !UIDevice.isPhoneDuoCompactWidth {
            appliedPhoneDuoTabBarFrame = nil
        }
        let duoFrame = UIDevice.isPhoneDuoCompactWidth ? (appliedPhoneDuoTabBarFrame ?? phoneDuoTabBarFrame()) : nil
        homeTabBar.snp.remakeConstraints { make in
            if UIDevice.isPhoneDuoCompactWidth {
                make.size.equalTo(R.Size.HomeTabBarSizeVertical)
                if let duoFrame {
                    make.leading.equalToSuperview().offset(duoFrame.minX)
                    make.top.equalToSuperview().offset(duoFrame.minY)
                } else {
                    make.centerY.equalToSuperview()
                    make.trailing.equalToSuperview()
                }
            } else {
                make.size.equalTo(R.Size.HomeTabBarSize)
                make.centerX.equalTo(self.view)
                if self.view.safeAreaInsets.bottom == 0 && !UIDevice.isPhoneDuo {
                    make.bottom.equalToSuperview().inset(R.Size.ContentInsetBottom(window: hostingWindow))
                } else if UIDevice.isPhoneDuo {
                    make.bottom.equalToSuperview().inset(R.Size.ContentSpaceLarge)
                } else {
                    make.bottom.equalTo(view.safeAreaLayoutGuide)
                }
            }
        }
        homeTabBar.orientation = UIDevice.isPhoneDuoCompactWidth ? .portrait : .landscape
    }
    
    /// Keeps the vertical tab bar centered in the side strip, shifting down only when that frame hits an occlusion.
    private func refreshPhoneDuoTabBarPlacementIfNeeded() {
        guard UIDevice.isPhoneDuoCompactWidth || UIDevice.isPhoneDuoSplitView, view.bounds.width > 1, view.bounds.height > 1 else { return }
        let frame = phoneDuoTabBarFrame()
        func framesDiffer(_ lhs: CGRect?, _ rhs: CGRect?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil):
                return false
            case let (lhs?, rhs?):
                return abs(lhs.minX - rhs.minX) > 0.5
                    || abs(lhs.minY - rhs.minY) > 0.5
                    || abs(lhs.width - rhs.width) > 0.5
                    || abs(lhs.height - rhs.height) > 0.5
            default:
                return true
            }
        }
        guard framesDiffer(appliedPhoneDuoTabBarFrame, frame) else { return }
        appliedPhoneDuoTabBarFrame = frame
        updateHomeTabBarConstraints()
    }
    
    /// `nil` until the side strip can be measured. Centering with no occlusion is the strip helper's own default.
    private func phoneDuoTabBarFrame() -> CGRect? {
        DuoLayoutKit.sideStrip(in: view)?.frame(fitting: R.Size.HomeTabBarSizeVertical)
    }
    
    // MARK: - Tab FocusKit
    
    /// Make the selected child VC the focus root so search stays inside that tab.
    private func activateCurrentTabFocusContext() {
        let viewController = currentChildViewController
        let handoff = shouldHandoffTabFocus
        shouldHandoffTabFocus = false
        viewController.activateFocusRoot { [weak self] context in
            guard let self else { return }
            // Tab bar lives on HomeViewController; include it in this tab's page-level search.
            context.addAdditionalSearchRoot(self.homeTabBar)
            var tabCommands = [
                FocusCommand(key: FocusKey("control+1"), title: R.string.localizable.tabbarTitleGames(), action: { [weak self] in
                    self?.homeTabBar.currentSelection = .games
                })
            ]
            if HomeTabBar.allowsImport {
                tabCommands.append(FocusCommand(key: FocusKey("control+2"), title: R.string.localizable.tabbarTitleImport(), action: { [weak self] in
                    self?.homeTabBar.currentSelection = .imports
                }))
            }
            tabCommands.append(contentsOf: [
                FocusCommand(key: FocusKey("control+3"), title: R.string.localizable.tabbarTitleSettings(), action: { [weak self] in
                    self?.homeTabBar.currentSelection = .settings
                }),
                FocusCommand(key: FocusKey("l2"), title: R.string.localizable.nextTap(), action: { [weak self] in
                    self?.homeTabBar.previousSelection()
                }),
                FocusCommand(key: FocusKey("r2"), title: R.string.localizable.previousTap(), action: { [weak self] in
                    self?.homeTabBar.nextSelection()
                })
            ])
            context.addCommands(tabCommands)
            
            if self.homeTabBar.currentSelection == .games {
                let commands = [FocusCommand(key: FocusKey("l1"), title: R.string.localizable.scrollToFirstGame(), action: { [weak self] in
                    self?.gamesViewController.scrollToFirstGame()
                }),
                 FocusCommand(key: FocusKey("r1"), title: R.string.localizable.scrollToLastGame(), action: { [weak self] in
                    self?.gamesViewController.scrollToLastGame()
                })]
                self.updateGamesFocusCommands(focusContext: context)
                context.addCommands(commands)
            }
            
            context.onFocusChange = { [weak self] focusView, attemptedDirection in
                guard let self, focusView == nil, let attemptedDirection else { return }
                self.handleTabFocusExit(attemptedDirection)
            }
        }
        if handoff, FocusSystem.shared.hasExternalInput {
            let context = viewController.focusContext
            DispatchQueue.main.async {
                guard FocusSystem.shared.currentContext === context else { return }
                FocusSystem.shared.updateFocusIfNeeded()
            }
        }
    }
    
    /// Horizontal search found no target in this tab: move to the adjacent sibling tab.
    private func handleTabFocusExit(_ direction: FocusDirection) {
        guard direction.isHorizontal else { return }
        let forward = direction == .right
        let goNext = Locale.isRTLLanguage ? !forward : forward
        shouldHandoffTabFocus = true
        if goNext {
            homeTabBar.nextSelection()
        } else {
            homeTabBar.previousSelection()
        }
    }
    
    private func updateGamesFocusCommands(focusContext: FocusContext) {
        guard currentChildViewController is GamesViewController else { return }
        if view.preferredLayoutStyle == .landscape {
            focusContext.addCommand(FocusCommand(key: FocusKey("l3"), title: R.string.localizable.filterTitle(), action: {
                NotificationCenter.default.post(name: R.NotificationName.ShowFilterForLandscapeMode, object: nil)
            }))
        } else {
            focusContext.removeCommands(for: FocusKey("l3"))
        }
    }
}

extension HomeViewController: UIGestureRecognizerDelegate {
    #if !os(tvOS)
    // Let the collection view pan only after the edge pan fails
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIScreenEdgePanGestureRecognizer,
           let scrollView = otherGestureRecognizer.view as? UIScrollView,
           otherGestureRecognizer == scrollView.panGestureRecognizer {
            return true // Edge pan first; scrolling only after it fails
        }
        return false
    }
    #endif
}

extension HomeViewController: PageContentViewDelegate {
    func contentView(_ contentView: DNSPageView.PageContentView, didEndScrollAt index: Int) {
        if let selection = getSelection(for: index) {
            homeTabBar.currentSelection = selection
        }
    }
    
    func contentView(_ contentView: DNSPageView.PageContentView, scrollingWith sourceIndex: Int, targetIndex: Int, progress: CGFloat) {
        guard UIDevice.isPad else { return }
        if let sourceSelection = getSelection(for: sourceIndex), let targetSelection = getSelection(for: targetIndex) {
            if sourceSelection == .imports,
               targetSelection == .games,
               landscapeBackgroundView.isHidden {
                landscapeBackgroundView.isHidden = false
                landscapeBackgroundView.resumeRendering()
            }
        }
    }
    
    private static func pageTitle(for controller: UIViewController) -> String {
        switch controller {
        case is GamesViewController: return String(HomeTabBar.BarSelection.games.rawValue)
        case is ImportViewController: return String(HomeTabBar.BarSelection.imports.rawValue)
        default: return String(HomeTabBar.BarSelection.settings.rawValue)
        }
    }
    
    /// Page index of a tab. Nil when that tab is not part of this home, such as Import during Transfer.
    private func pageIndex(for selection: HomeTabBar.BarSelection) -> Int? {
        childControllers.firstIndex { controller in
            switch selection {
            case .games: return controller is GamesViewController
            case .imports: return controller is ImportViewController
            case .settings: return controller is SettingsViewController
            }
        }
    }
    
    private func getSelection(for index: Int? = nil) -> HomeTabBar.BarSelection? {
        if let index {
            if !HomeTabBar.allowsImport {
                guard childControllers.indices.contains(index) else { return nil }
                switch childControllers[index] {
                case is GamesViewController: return .games
                case is ImportViewController: return .imports
                default: return .settings
                }
            }
            var realIndex = index
            if Locale.isRTLLanguage {
                if index == HomeTabBar.BarSelection.games.rawValue {
                    realIndex = HomeTabBar.BarSelection.settings.rawValue
                } else if index == HomeTabBar.BarSelection.settings.rawValue {
                    realIndex = HomeTabBar.BarSelection.games.rawValue
                }
            }
            return HomeTabBar.BarSelection(rawValue: realIndex)
        } else {
            return homeTabBar.currentSelection
        }
    }
}
