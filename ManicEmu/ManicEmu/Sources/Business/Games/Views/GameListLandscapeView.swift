//
//  GameListLandscapeView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/8/9.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import RealmSwift
import CollectionViewPagingLayout
import UniformTypeIdentifiers
import IceCream

///横屏专属的游戏列表首页
///布局从上到下分为两个部分：navigation（筛选器/功能菜单/状态信息）、content（游戏轮播+聚焦信息）
class GameListLandscapeView: BaseView {
    
    private let navigationView = UIView()
    
    //MARK: - navigation区
    ///筛选器 两级筛选：厂商→GameType
    private lazy var filterButton: LandscapeFilterView = {
        let view = LandscapeFilterView()
        view.addTapGesture { [weak self] gesture in
            self?.showManufacturerFilterSheet()
        }
        view.isFocusable = true
        view.onFocusConfirm = { [weak self] in
            self?.showManufacturerFilterSheet()
            return true
        }
        return view
    }()
    
    private let functionStack = UIStackView()
    
    private lazy var historyButton: ASButtonView = {
        let view = ASButtonView(.iconOnlyWithSmallSize(icon: .symbolImage(R.image.history_iconSymbols())).enableGlass(true))
        view.didTapButton = { [weak self] in
            guard let self = self else { return }
            guard let view = PlayHistoryView.show() else { return }
            view.didTapGame = { [weak self] game in
                guard let self else { return }
                game.handleTapAction(in: self.hostingWindowScene)
            }
        }
        return view
    }()
    
    private lazy var searchButton: ASButtonView = {
        let view = ASButtonView(.iconOnlyWithSmallSize(icon: .symbolImage(R.image.searchRegular_iconSymbols())).enableGlass(true))
        view.didTapButton = { [weak self] in
            //search
        }
        return view
    }()
    
    private lazy var importButton: ASButtonView = {
        let view = ASButtonView(.iconOnlyWithSmallSize(icon: .symbolImage(R.image.import_iconSymbols())).enableGlass(true))
        view.didTapButton = { [weak self] in
            NotificationCenter.default.post(name: R.NotificationName.HomeSelectionChange, object: HomeTabBar.BarSelection.imports)
        }
        return view
    }()
    
    private lazy var settingsButton: ASButtonView = {
        let view = ASButtonView(.iconOnlyWithSmallSize(icon: .symbolImage(R.image.settings_iconSymbols())).enableGlass(true))
        view.didTapButton = { [weak self] in
            NotificationCenter.default.post(name: R.NotificationName.HomeSelectionChange, object: HomeTabBar.BarSelection.settings)
        }
        return view
    }()
    
    /// Theme: carousel style, background music, and sound effects
    private lazy var themeButton: ASButtonView = {
        let view = ASButtonView(.iconOnlyWithSmallSize(icon: .symbol(.paintpalette)).enableGlass(true))
        view.didTapButton = { [weak self] in
            guard let self else { return }
            self.showThemeSheet()
        }
        return view
    }()
    
    private lazy var statusView: LandscapeStatusView = {
        let view = LandscapeStatusView()
        view.didTapController = {
            ControllersSettingView.show()
        }
        return view
    }()
    
    //MARK: - content区（轮播）
    private lazy var carouselLayout: CollectionViewPagingLayout = {
        let layout = CollectionViewPagingLayout()
        layout.numberOfVisibleItems = 20
        layout.scrollDirection = .horizontal
        layout.delegate = self
        return layout
    }()
    
    private lazy var carouselView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: carouselLayout)
        view.backgroundColor = .clear
        view.isPagingEnabled = false
        view.decelerationRate = Self.carouselDecelerationRate
        view.alwaysBounceHorizontal = true
        view.delaysContentTouches = false
        view.showsHorizontalScrollIndicator = false
        view.clipsToBounds = false
        view.contentInsetAdjustmentBehavior = .never
        view.register(cellWithClass: GameLandscapeScaleCell.self)
        view.register(cellWithClass: GameLandscapeStackCell.self)
        view.register(cellWithClass: GameLandscapeSnapshotCell.self)
        view.dataSource = self
        view.delegate = self
        view.isHidden = !LandscapeCarouselStyle.isCarouselEnabled
        return view
    }()
    
    /// GameList-style sectioned rows used when carousel is turned off.
    private lazy var listView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: createListLayout())
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.register(cellWithClass: GameCollectionViewCell.self)
        view.register(supplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withClass: GamesCollectionReusableView.self)
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.dataSource = self
        view.delegate = self
        view.alwaysBounceVertical = true
        view.isFocusable = true
        let bottom = (UIDevice.isPhone && !UIDevice.isPhoneDuo) ? R.Size.ContentSpaceLarge : R.Size.ContentInsetBottom(window: hostingWindow) + R.Size.HomeTabBarSize.height + R.Size.ContentSpaceLarge
        view.contentInset = .insets(bottom: bottom)
        view.isHidden = LandscapeCarouselStyle.isCarouselEnabled
        view.addLongPressGesture(handler: { [weak self] gesture in
            guard gesture.state == .began,
                  let self,
                  !self.isCarouselEnabled,
                  let indexPath = self.listView.indexPathForItem(at: gesture.location(in: self.listView)),
                  let game = self.listGame(at: indexPath) else { return }
            UIDevice.generateHaptic(style: .heavy)
            self.showListGameEditSheet(game: game)
        }).delegate = self
        if UIDevice.isPhoneDuo {
            view.contentInsetAdjustmentBehavior = .never
            view.insetsLayoutMarginsFromSafeArea = false
        }
        return view
    }()
    
    //MARK: - 聚焦信息面板
    private let titleLabel: ASLabelView = {
        let view = ASLabelView(text: ASText(attributes: .init(text: "",
                                                              color: R.Color.LabelPrimary.forceStyle(.dark),
                                                              font: R.Font.LargeTitle(emphasis: true)),
                                            shadow: ASText.Shadow()))
        return view
    }()
    
    private let subTitleLabel: ASLabelView = {
        var text: ASText = .smallText("", color: R.Color.LabelSecondary)
        text.shadow = ASText.Shadow(shadowOpacity: 0.2)
        let view = ASLabelView(text: text)
        return view
    }()
    
    private lazy var playButton: ASButtonView = {
        var button = ASButton.large(icon: .symbol(.playFill),
                                    title: "PLAY",
                                    sizeStyle: .fixHeight(R.Size.ButtonLarge,
                                                          insets: UIEdgeInsets(horizontal: R.Size.ContentSpaceHuge*2, vertical: R.Size.ContentSpaceTiny*2))).enableGlass(true)
        let view = ASButtonView(button)
        view.didTapButton = { [weak self] in
            guard let self, let game = self.focusedGame else { return }
            game.handleTapAction(forceQuick: true, in: self.hostingWindowScene)
        }
        return view
    }()
    
    private lazy var moreButton: ASButtonView = {
        let view = ASButtonView(.iconOnly(icon: .symbolImage(R.image.ellipsis_iconSymbols()),
                                          iconSize: CGSize(R.Size.ButtonLarge),
                                          background: R.Color.BackgroundSecondary,
                                          insets: .init(inset: R.Size.ContentSpaceSmall)).enableGlass(true))
        view.didTapButton = { [weak self] in
            guard let self, let game = self.focusedGame else { return }
            GameOptionsView.show(scene: .common,
                                 games: [game],
                                 shouldHide: {
                $0 == .genHomeMenu || $0 == .delete
            })
        }
        return view
    }()
    
    private lazy var tipsButton: ASButtonView = {
        // Visual hint only; hold Command / Select to show the cheatsheet.
        var button = ASButton.extraSmall(icon: .symbol(.command, colors: [R.Color.LabelSecondary]),
                                         title: R.string.localizable.focusShortcutsTips(),
                                         titleColor: R.Color.LabelSecondary).enableGlass(true)
        button.state = .disabled
        let view = ASButtonView(button)
        view.isFocusable = false
        view.isHidden = true
        return view
    }()
    
    ///聚焦信息面板容器 跟随聚焦cell封面底部并相对封面居中
    private lazy var infoPanelView: UIStackView = {
        let playStack = UIStackView(arrangedSubviews: [playButton, moreButton])
        playStack.axis = .horizontal
        playStack.spacing = R.Size.ContentSpaceSmall
        playButton.snp.makeConstraints { make in
            make.height.equalTo(R.Size.ButtonLarge)
        }
        
        let view = UIStackView(arrangedSubviews: [titleLabel, subTitleLabel, playStack])
        view.axis = .vertical
        view.alignment = .center
        view.spacing = R.Size.ContentSpaceTiny
        view.setCustomSpacing(R.Size.ContentSpaceMedium, after: subTitleLabel)
        return view
    }()
    
    //MARK: - 数据
    private var gamesUpdateToken: NotificationToken? = nil
    private var games: Results<Game> = {
        let realm = Database.realm
        return realm.objects(Game.self).where { !$0.isDeleted }
    }()
    
    ///选中的厂商 nil表示全部
    private(set) var selectedManufacturer: Manufacturer? = nil
    ///选中的游戏类型 nil表示全部
    private(set) var selectedGameType: GameType? = nil
    ///当前厂商下可筛选的游戏类型
    private var availableGameTypes: [GameType] = []
    /// Flattened games for the carousel.
    private var displayGames: [Game] = []
    /// One horizontal row per GameType for the sectioned list.
    private var displaySections: [(gameType: GameType, games: [Game])] = []
    private var listCoverSizes = [GameType: CGSize]()
    /// Search keyword
    private var searchString: String? = nil
    
    private var isCarouselEnabled: Bool { LandscapeCarouselStyle.isCarouselEnabled }
    
    private var focusedGame: Game? {
        guard isCarouselEnabled else { return nil }
        let index = carouselLayout.currentPage
        guard index >= 0, index < displayGames.count else { return nil }
        // A library switch can invalidate the old selection before the theme refresh.
        let game = displayGames[index]
        return game.isInvalidated ? nil : game
    }
    
    private var lastLayoutSize: CGSize = .zero
    /// Last info-panel anchor; skip constraint updates when unchanged.
    private var lastPanelAnchor: CGPoint = .zero
    /// Destination page whose background is committed while a flick settles.
    private var settlingBackgroundPage: Int?
    /// Skip posting the same background again so the 0.35s fade does not restart.
    private var appliedCarouselBackground: AppliedCarouselBackground?
    
    private var notificationTokens = [Any]()
    
    //MARK: - 生命周期
    override init(frame: CGRect) {
        super.init(frame: frame)
        LandscapeCarouselStyle.applyPersistedOptions()
        setupViews()
        setupDatas()
        setupNotifications()
        BackgroundMusicKit.shared.setLandscapeHomeVisible(true)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        gamesUpdateToken = nil
        notificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
    }
    
    /// Call before tearing down on rotation so collectionView cannot batch-update during the bounds animation.
    func prepareForRemoval() {
        BackgroundMusicKit.shared.setLandscapeHomeVisible(false)
        carouselView.dataSource = nil
        carouselView.delegate = nil
        listView.dataSource = nil
        listView.delegate = nil
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        guard hostingWindow != nil, superview != nil else { return }
        if UIDevice.isPhoneDuo {
            updateNavigationViewConstraints()
            if UIDevice.isPhoneDuoOuter, UIDevice.currentOrientation == .landscapeRight {
                functionStack.spacing = R.Size.ContentSpaceExtraSmall
                functionStack.snp.updateConstraints { make in
                    make.leading.equalTo(filterButton.snp.trailing).offset(R.Size.ContentSpaceExtraExtraSmall)
                }
            } else {
                functionStack.spacing = R.Size.ContentSpaceSmall
                functionStack.snp.updateConstraints { make in
                    make.leading.equalTo(filterButton.snp.trailing).offset(R.Size.ContentSpaceLarge)
                }
            }
        }
        if bounds.size != lastLayoutSize, bounds.size != .zero {
            lastLayoutSize = bounds.size
            if isCarouselEnabled {
                carouselView.reloadData()
            } else {
                listView.collectionViewLayout.invalidateLayout()
                listView.reloadData()
            }
        }
        if isCarouselEnabled {
            updateInfoPanelPosition()
        }
    }
    
    
    //MARK: - Setup
    private func setupViews() {
        //背景由HomeViewController的LandscapeBackgroundView透出 自身保持透明
        backgroundColor = .clear
        
        //navigation区
        addSubview(navigationView)
        updateNavigationViewConstraints()
        
        navigationView.addSubview(filterButton)
        filterButton.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(R.Size.ContentSpaceMedium)
            make.centerY.equalToSuperview()
            make.height.equalTo(R.Size.ButtonSmall)
        }
        
        
        functionStack.addArrangedSubviews([historyButton, themeButton, importButton, settingsButton])
        importButton.isHidden = !HomeTabBar.allowsImport
        functionStack.axis = .horizontal
        functionStack.spacing = R.Size.ContentSpaceSmall
        navigationView.addSubview(functionStack)
        functionStack.snp.makeConstraints { make in
            make.leading.equalTo(filterButton.snp.trailing).offset(R.Size.ContentSpaceLarge)
            make.centerY.equalToSuperview()
        }
        
        navigationView.addSubview(statusView)
        statusView.snp.makeConstraints { make in
            make.trailing.equalToSuperview().inset(R.Size.ContentSpaceMedium)
            make.centerY.equalToSuperview()
            make.height.equalTo(R.Size.ButtonSmall)
        }
        
        // Content sits behind navigation. List is inserted first so carousel stays on top when both exist.
        insertSubview(listView, at: 0)
        listView.snp.makeConstraints { make in
            make.leading.bottom.trailing.equalToSuperview()
            make.top.equalTo(navigationView.snp.bottom)
        }
        insertSubview(carouselView, at: 0)
        carouselView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.equalTo(filterButton.snp.bottom).offset(R.Size.ContentSpaceMedium)
            make.bottom.equalTo(safeAreaLayoutGuide)
        }
        
        addSubview(tipsButton)
        tipsButton.snp.makeConstraints { make in
            make.trailing.equalTo(safeAreaLayoutGuide).inset(R.Size.ContentSpaceHuge)
            make.bottom.equalTo(safeAreaLayoutGuide).inset(R.Size.ContentSpaceLarge)
        }
        updateTipsButton()
        
        // Info panel tracks the focused cover; offsets are updated in updateInfoPanelPosition.
        addSubview(infoPanelView)
        infoPanelView.snp.makeConstraints { make in
            make.centerX.equalTo(self.snp.leading).offset(0)
            make.top.equalTo(self.snp.top).offset(0)
            make.width.lessThanOrEqualToSuperview().offset(-R.Size.ContentSpaceLarge*2)
        }
        
        applyContentMode()
    }
    
    private func setupDatas() {
        gamesUpdateToken = games.observe(keyPaths: [
            \Game.gameCover,
             \Game.icon,
             \Game.banner,
             \Game.aliasName,
             \Game.onlineCoverUrl,
             \Game.latestPlayDate,
             \Game.latestPlayDuration,
             \Game.totalPlayDuration
        ]) { [weak self] changes in
            guard let self else { return }
            switch changes {
            case .update(_, let deletions, let insertions, let modifications):
                if !deletions.isEmpty {
                    self.reloadAll(keepFocus: false)
                } else if !insertions.isEmpty || !modifications.isEmpty {
                    self.reloadAll(keepFocus: true)
                }
            default:
                break
            }
        }
        reloadAll(keepFocus: false)
    }
    
    private func setupNotifications() {
        let center = NotificationCenter.default
        let reloadNames: [Notification.Name] = [
            R.NotificationName.PlatformVisibleChange,
            R.NotificationName.GameSortChange,
            R.NotificationName.GameCategoryChange,
            R.NotificationName.PlatformOrderChange,
            R.NotificationName.PlatformSelectionChange,
            R.NotificationName.GameCoverChange,
            R.NotificationName.GameListStyleChange,
            R.NotificationName.HideGameRating
        ]
        for name in reloadNames {
            notificationTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reloadAll(keepFocus: true)
            })
        }
        
        //结束游戏后刷新游玩时长信息
        notificationTokens.append(center.addObserver(forName: R.NotificationName.StopPlayGame, object: nil, queue: .main) { [weak self] _ in
            self?.updateFocusedGameInfo()
        })
        
        //厂商排序变化
        notificationTokens.append(center.addObserver(forName: R.NotificationName.ManufacturerOrderUpdate, object: nil, queue: .main) { [weak self] _ in
            self?.reloadAll(keepFocus: true)
        })
        
        notificationTokens.append(center.addObserver(forName: R.NotificationName.GameMetadataChange, object: nil, queue: .main) { [weak self] notification in
            guard let self, !R.Style.GameHideRating else { return }
            guard let gameId = notification.object as? String else { return }
            if self.isCarouselEnabled,
               let row = self.displayGames.firstIndex(where: { $0.id == gameId }) {
                self.carouselView.reloadItems(at: [IndexPath(row: row, section: 0)])
            } else if let indexPath = self.listIndexPath(for: gameId) {
                self.listView.reloadItems(at: [indexPath])
            }
        })

        let inputChange: (Notification) -> Void = { [weak self] _ in
            self?.updateTipsButton()
        }
        notificationTokens.append(center.addObserver(forName: .externalGameControllerDidConnect, object: nil, queue: .main, using: inputChange))
        notificationTokens.append(center.addObserver(forName: .externalGameControllerDidDisconnect, object: nil, queue: .main, using: inputChange))
        notificationTokens.append(center.addObserver(forName: .externalKeyboardDidConnect, object: nil, queue: .main, using: inputChange))
        notificationTokens.append(center.addObserver(forName: .externalKeyboardDidDisconnect, object: nil, queue: .main, using: inputChange))
        
        notificationTokens.append(center.addObserver(forName: R.NotificationName.ShowFilterForLandscapeMode, object: nil, queue: .main) { [weak self] notification in
            guard let self else { return }
            self.showManufacturerFilterSheet()
        })
    }

    /// Hide when nothing is connected; Command glyph for keyboard-only, Select glyph when a gamepad is present.
    private func updateTipsButton() {
        let connected = ExternalGameControllerManager.shared.connectedControllers
        guard !connected.isEmpty else {
            tipsButton.isHidden = true
            return
        }
        tipsButton.isHidden = false
        let hasGamepad = connected.contains { $0.inputType != .keyboard }
        let icon: ASIcon = hasGamepad
            ? .symbolImage(R.image.sel_iconSymbols(), colors: [R.Color.LabelSecondary])
            : .symbol(.command, colors: [R.Color.LabelSecondary])
        tipsButton.setIcon(icon)
    }
    
    //MARK: - 数据管线
    
    ///平台是否可见 虚拟类型映射回原平台配置
    private static func isPlatformVisible(_ gameType: GameType) -> Bool {
        var platform = gameType.localizedShortName
        if gameType == .chm {
            platform = GameType.gb.localizedShortName
        } else if gameType == .win95 || gameType == .win98 {
            platform = GameType.dos.localizedShortName
        } else if gameType == .turbografx_16 || gameType == .turbografx_cd || gameType == .supergrafx {
            platform = GameType.pce.localizedShortName
        } else if gameType == .ngpc {
            platform = GameType.ngp.localizedShortName
        } else if gameType == .ws {
            platform = GameType.wsc.localizedShortName
        }
        return Settings.defalut.getPlatformVisible(platform: platform)
    }
    
    ///厂商是否包含该类型（含虚拟类型的特殊映射）
    private static func manufacturerAllows(_ gameType: GameType, manufacturer: Manufacturer) -> Bool {
        switch gameType {
        case .chm:
            return manufacturer == .modRetro
        case .win95, .win98:
            return manufacturer.gameTypes.contains(.dos)
        case .turbografx_16, .turbografx_cd, .supergrafx:
            return manufacturer.gameTypes.contains(.pce)
        case .ngpc:
            return manufacturer.gameTypes.contains(.ngp)
        case .ws:
            return manufacturer.gameTypes.contains(.wsc)
        default:
            return manufacturer.gameTypes.contains(gameType)
        }
    }
    
    ///与GameListView一致的平台展示顺序
    private static func predefinedGameTypeOrder() -> [GameType] {
        var order = System.allGameTypes
        order.append(.unknown)
        order.insert(.chm, at: order.firstIndex(of: .gb)!)
        order.insert(.win95, at: order.firstIndex(of: .dos)!)
        order.insert(.win98, at: order.firstIndex(of: .win95)!)
        order.insert(.turbografx_16, at: order.firstIndex(of: .pce)!)
        order.insert(.turbografx_cd, at: order.firstIndex(of: .turbografx_16)!)
        order.insert(.supergrafx, at: order.firstIndex(of: .turbografx_cd)!)
        order.insert(.ngpc, at: order.firstIndex(of: .ngp)!)
        order.insert(.ws, at: order.firstIndex(of: .wsc)! + 1)
        return order
    }
    
    private func sortGames(_ list: [Game]) -> [Game] {
        let sortType = GameSortType(rawValue: Theme.defalut.getExtraInt(key: ExtraKey.gameSortType.rawValue) ?? 0) ?? .title
        let sortOrder = GameSortOrder(rawValue: Theme.defalut.getExtraInt(key: ExtraKey.gameSortOrder.rawValue) ?? 0) ?? .ascending
        return list.sorted { game1, game2 in
            switch sortType {
            case .title:
                return sortOrder == .ascending ? game1.name < game2.name : game1.name > game2.name
            case .latestPlayed:
                let time1 = game1.latestPlayDate ?? .distantPast
                let time2 = game2.latestPlayDate ?? .distantPast
                if time1 == time2 {
                    return sortOrder == .ascending ? game1.name < game2.name : game1.name > game2.name
                }
                return sortOrder == .ascending ? time1 < time2 : time1 > time2
            case .addTime:
                return sortOrder == .ascending ? game1.importDate < game2.importDate : game1.importDate > game2.importDate
            case .playTime:
                if game1.totalPlayDuration == game2.totalPlayDuration {
                    return sortOrder == .ascending ? game1.name < game2.name : game1.name > game2.name
                }
                return sortOrder == .ascending ?
                game1.totalPlayDuration < game2.totalPlayDuration :
                game1.totalPlayDuration > game2.totalPlayDuration
            }
        }
    }
    
    /// Rebuild manufacturer → gameType groups, then both the carousel list and sectioned rows.
    private func rebuildDatas() {
        var grouped: [GameType: [Game]] = [:]
        for game in games {
            grouped[game.effectiveGameType, default: []].append(game)
        }
        
        for type in Array(grouped.keys) where !Self.isPlatformVisible(type) {
            grouped[type] = nil
        }
        
        if let manufacturer = selectedManufacturer {
            grouped = grouped.filter { Self.manufacturerAllows($0.key, manufacturer: manufacturer) }
        }
        
        availableGameTypes = Self.predefinedGameTypeOrder().filter { grouped.keys.contains($0) }
        
        if let selectedGameType, !availableGameTypes.contains(selectedGameType) {
            self.selectedGameType = nil
        }
        
        func matchesSearch(_ game: Game) -> Bool {
            guard let searchString, !searchString.isEmpty else { return true }
            return (game.displayName + game.fileExtension).contains(searchString, caseSensitive: false)
        }
        
        let sectionTypes: [GameType]
        if let selectedGameType {
            sectionTypes = [selectedGameType]
        } else {
            sectionTypes = availableGameTypes
        }
        
        displaySections = sectionTypes.compactMap { type in
            let games = (isCarouselEnabled ? (grouped[type] ?? []) : sortGames(grouped[type] ?? []) ).filter(matchesSearch)
            return games.isEmpty ? nil : (type, games)
        }
        displayGames = displaySections.flatMap { $0.games }
        if isCarouselEnabled {
            displayGames = sortGames(displayGames)
        }
    }
    
    private func reloadAll(keepFocus: Bool) {
        guard !games.isInvalidated else { return }
        let focusId = keepFocus && isCarouselEnabled ? focusedGame?.id : nil
        rebuildDatas()
        applyContentMode()
        
        settlingBackgroundPage = nil
        appliedCarouselBackground = nil
        
        if isCarouselEnabled {
            applyCarouselPagingMode()
            carouselLayout.invalidateLayoutInBatchUpdate()
            carouselView.reloadData()
            
            if let focusId, let index = displayGames.firstIndex(where: { $0.id == focusId }) {
                carouselLayout.setCurrentPage(index, animated: false)
            } else if carouselView.numberOfItems(inSection: 0) > 0 {
                carouselLayout.setCurrentPage(0, animated: false)
            }
            updateFocusedGameInfo()
            DispatchQueue.main.async { [weak self] in
                self?.updateInfoPanelPosition()
                self?.syncCarouselFocusTargets()
            }
        } else {
            infoPanelView.isHidden = true
            applyShaderBackground(force: true)
        }
        // List stays in the hierarchy under the carousel. Filter changes
        // displaySections immediately, but a bounds change (sheet safe area,
        // info-panel constraints while swiping) re-solves the compositional
        // layout against the previous section count. Reload here so those
        // indexes still exist.
        listView.collectionViewLayout.invalidateLayout()
        listView.reloadData()
    }
    
    //MARK: - navigation交互
    
    /// First filter level: manufacturers that have visible games. Brand style uses the logo.
    private func showManufacturerFilterSheet() {
        let manufacturers = Theme.defalut.manufacturerOrder.filter { manufacturer in
            games.contains { game in
                let type = game.effectiveGameType
                return Self.isPlatformVisible(type) && Self.manufacturerAllows(type, manufacturer: manufacturer)
            }
        }
        guard manufacturers.count > 0 else { return }
        
        var selectedIndex = 0
        if let selectedManufacturer, let index = manufacturers.firstIndex(of: selectedManufacturer) {
            selectedIndex = index + 1
        }
        let useBrandIcon = R.Style.GamesGroupTitleStyle == .brand
        var cells = [ASListPage.Cell.normal([
            .title(.largeText(R.string.localizable.all())),
            .radio(.init(isSelected: selectedIndex == 0))
        ])]
        cells.append(contentsOf: manufacturers.enumerated().map { offset, manufacturer in
            let content: ASListPage.Cell.Style = useBrandIcon
            ? .icon(.image(manufacturer.highlightImage), iconSize: .fixHeight(manufacturer.iconSize))
                : .title(.largeText(manufacturer.title))
            return .normal([
                content,
                .radio(.init(isSelected: selectedIndex == offset + 1))
            ])
        })
        
        OptionsSheetView.show(icon: .symbol(.line3HorizontalDecrease),
                              title: R.string.localizable.filterTitle(),
                              cellOptions: cells) { [weak self] index in
            guard let self, let index else { return }
            let manufacturer: Manufacturer? = index == 0 ? nil : manufacturers[index - 1]
            if let manufacturer {
                let manufacturerChanged = manufacturer != self.selectedManufacturer
                self.selectedManufacturer = manufacturer
                if manufacturerChanged {
                    self.selectedGameType = nil
                    self.reloadAll(keepFocus: false)
                }
                self.updateFilterButton()
                // Several game types: open the second sheet.
                if self.availableGameTypes.count > 1 {
                    self.showGameTypeFilterSheet(manufacturer: manufacturer)
                }
            } else {
                // All clears both filters.
                guard self.selectedManufacturer != nil || self.selectedGameType != nil else { return }
                self.selectedManufacturer = nil
                self.selectedGameType = nil
                self.updateFilterButton()
                self.reloadAll(keepFocus: false)
            }
        }
    }
    
    /// Second filter level: pick a game type. The first row stays "All".
    private func showGameTypeFilterSheet(manufacturer: Manufacturer) {
        let gameTypes = availableGameTypes
        var selectedIndex = 0
        if let selectedGameType, let index = gameTypes.firstIndex(of: selectedGameType) {
            selectedIndex = index + 1
        }
        var cells = [ASListPage.Cell.normal([
            .title(.largeText(R.string.localizable.all())),
            .radio(.init(isSelected: selectedIndex == 0))
        ])]
        cells.append(contentsOf: gameTypes.enumerated().map { offset, gameType in
            gameType.listCell(appending: .radio(.init(isSelected: selectedIndex == offset + 1)))
        })
        
        OptionsSheetView.show(icon: .symbol(.line3HorizontalDecrease),
                              title: manufacturer.title,
                              cellOptions: cells) { [weak self] index in
            guard let self, let index else { return }
            let gameType: GameType? = index == 0 ? nil : gameTypes[index - 1]
            if gameType != self.selectedGameType {
                self.selectedGameType = gameType
                self.reloadAll(keepFocus: false)
            }
            self.updateFilterButton()
        }
    }
    
    func restoreManufacturer(_ manufacturer: Manufacturer?) {
        guard manufacturer != selectedManufacturer else { return }
        selectedManufacturer = manufacturer
        selectedGameType = nil
        updateFilterButton()
        reloadAll(keepFocus: false)
    }

    private func updateFilterButton() {
        if let selectedGameType {
            filterButton.setGameType(selectedGameType)
        } else if let selectedManufacturer {
            filterButton.setManufacturer(selectedManufacturer)
        } else {
            filterButton.resetDefault()
        }
    }
    
    private func startSearch(text: String) {
        searchString = text.isEmpty ? nil : text
        reloadAll(keepFocus: false)
    }
    
    private func stopSearch() {
        if searchString != nil {
            searchString = nil
            reloadAll(keepFocus: false)
        }
    }
    
    private func updateNavigationViewConstraints() {
        navigationView.snp.remakeConstraints { make in
            if UIDevice.isPhoneDuoOuter && UIDevice.currentOrientation == .landscapeRight {
                if let cameraArea = DuoLayoutKit.sideStrip()?.cameraArea() {
                    make.leading.equalToSuperview().inset(cameraArea.width - R.Size.ContentSpaceMedium)
                    make.top.equalToSuperview().offset((cameraArea.height - R.Size.NavigationHeight)/2)
                } else {
                    make.leading.equalToSuperview().inset(R.Size.iPhoneDuoOuterCameraEdge + R.Size.iPhoneDuoOuterCameraSize.width - R.Size.ContentSpaceMedium)
                    make.top.equalToSuperview().offset(R.Size.iPhoneDuoOuterCameraEdge)
                }
                make.trailing.equalToSuperview()
            } else {
                if UIDevice.isPhoneDuo {
                    make.leading.trailing.equalToSuperview()
                } else {
                    make.leading.trailing.equalTo(safeAreaLayoutGuide)
                }
                make.top.equalToSuperview().offset(R.Size.ContentInsetTop(window: hostingWindow))
            }
            make.height.equalTo(R.Size.NavigationHeight)
        }
    }
    
    //MARK: - Focused info and background
    
    private enum AppliedCarouselBackground: Equatable {
        case shader
        case gameImage(String)
    }
    
    func updateFocusedGameInfo() {
        guard isCarouselEnabled else {
            infoPanelView.isHidden = true
            applyShaderBackground()
            return
        }
        guard let game = focusedGame else {
            infoPanelView.isHidden = true
            applyShaderBackground()
            DispatchQueue.main.async { [weak self] in
                self?.syncCarouselFocusTargets()
            }
            return
        }
        
        infoPanelView.isHidden = false
        
        titleLabel.title = game.displayName
        if let timeAgo = game.latestPlayDate?.timeAgo() {
            subTitleLabel.title = R.string.localizable.readyGameInfoSubTitle(timeAgo, Date.timeDuration(milliseconds: Int(game.totalPlayDuration)))
        } else {
            subTitleLabel.title = R.string.localizable.readyGameInfoNeverPlayed()
        }
        
        if shouldApplyBackgroundForCurrentPage {
            applyCarouselBackground(for: carouselLayout.currentPage)
        }
        DispatchQueue.main.async { [weak self] in
            self?.syncCarouselFocusTargets()
        }
    }
    
    /// Banner if the focused game has one; otherwise fall back to the live Shader.
    private func updateBackground(for game: Game, force: Bool = false) {
        let next: AppliedCarouselBackground
        let background: LandscapeBackgroundView.Background
        if let bannerImage = game.bannerImage {
            next = .gameImage(game.id)
            background = .image(bannerImage, effects: .default)
        } else {
            next = .shader
            background = .shader(reload: false)
        }
        guard force || next != appliedCarouselBackground else { return }
        appliedCarouselBackground = next
        NotificationCenter.default.post(name: R.NotificationName.LandscapeBackgroundChange,
                                        object: background)
    }
    
    private func applyCarouselBackground(for page: Int, force: Bool = false) {
        guard isCarouselEnabled, page >= 0, page < displayGames.count else {
            applyShaderBackground(force: force)
            return
        }
        updateBackground(for: displayGames[page], force: force)
    }
    
    private func applyShaderBackground(force: Bool = false) {
        guard force || appliedCarouselBackground != .shader else { return }
        appliedCarouselBackground = .shader
        NotificationCenter.default.post(name: R.NotificationName.LandscapeBackgroundChange,
                                        object: LandscapeBackgroundView.Background.shader(reload: false))
    }
    
    /// Keep the last committed background while cards fly past; apply as soon as the destination is known.
    private var shouldApplyBackgroundForCurrentPage: Bool {
        if let settlingBackgroundPage {
            return carouselLayout.currentPage == settlingBackgroundPage
        }
        return !carouselView.isDragging && !carouselView.isDecelerating
    }
    
    private func finishCarouselBackgroundSettling() {
        let page = settlingBackgroundPage ?? carouselLayout.currentPage
        settlingBackgroundPage = nil
        applyCarouselBackground(for: page)
    }
    
    private func focusCarouselPage(_ page: Int, animated: Bool) {
        settlingBackgroundPage = page
        applyCarouselBackground(for: page)
        carouselLayout.setCurrentPage(page, animated: animated)
    }
    
    private enum ThemeSheetRow {
        case dynamicBackground
        case enableCarousel
        case carouselStyle
        case backgroundMusic
        case soundEffects
        case more
    }
    
    private func themeSheetRows() -> [ThemeSheetRow] {
        var rows: [ThemeSheetRow] = [.dynamicBackground, .enableCarousel]
        if isCarouselEnabled {
            rows.append(.carouselStyle)
        }
        rows.append(contentsOf: [.backgroundMusic, .soundEffects, .more])
        return rows
    }
    
    private func themeSheetCells() -> [ASListPage.Cell] {
        themeSheetRows().map { row in
            switch row {
            case .dynamicBackground:
                return .iconTitleChevronCell(icon: .symbolImage(R.image.advance_shader_iconSymbols()),
                                             title: R.string.localizable.dynamicBackground(),
                                             chevronTitle: ShaderToy.getUsingShaderToy().title)
            case .enableCarousel:
                return .iconTitleDetailSwitchCell(icon: .symbol(.squareStack3dUpFill),
                                                  title: R.string.localizable.enableCarouselStyle(),
                                                  state: isCarouselEnabled ? .on : .off,
                                                  enablePressEffect: false)
            case .carouselStyle:
                return .iconTitleChevronCell(icon: .symbol(.squareStack),
                                             title: R.string.localizable.carouselStyle())
            case .backgroundMusic:
                return .iconTitleChevronCell(icon: .symbol(.musicNote),
                                             title: R.string.localizable.backgroundMusic(),
                                             chevronTitle: BackgroundMusicKit.shared.displayName)
            case .soundEffects:
                return .iconTitleChevronCell(icon: .symbol(.speakerWave2),
                                             title: R.string.localizable.soundEffects(),
                                             chevronTitle: FocusSoundEffects.shared.displayName)
            case .more:
                return .iconTitleChevronCell(icon: .symbolImage(R.image.themeRegular_iconSymbols()),
                                             title: R.string.localizable.moreSettingTitle())
            }
        }
    }
    
    private func showThemeSheet() {
        ASSheetView.show(.init(style: .simpleList(icon: .symbolImage(R.image.themeRegular_iconSymbols()),
                                                  title: R.string.localizable.themeSettingTitle(),
                                                  options: themeSheetCells().map { [$0] })),
                         action: { [weak self] action, updation in
            guard let self else { return .dismiss() }
            
            if action.isTapBackground || action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            
            guard let normal = action.listPageValue?.normalItemValue else { return .none }
            let rows = self.themeSheetRows()
            let index = normal.indexPath.section
            guard rows.indices.contains(index) else { return .none }
            
            switch rows[index] {
            case .enableCarousel:
                guard let isOn = normal.subActions?.extraValue as? Bool else { return .none }
                LandscapeCarouselStyle.isCarouselEnabled = isOn
                self.reloadAll(keepFocus: true)
                updation?(.simpleList(icon: .symbolImage(R.image.themeRegular_iconSymbols()),
                                      title: R.string.localizable.themeSettingTitle(),
                                      options: self.themeSheetCells().map { [$0] }))
                return .none
            case .dynamicBackground:
                return .dismiss { self.showDynamicBackgroundSheet() }
            case .carouselStyle:
                return .dismiss { self.showCarouselStyleSheet() }
            case .backgroundMusic:
                return .dismiss { self.showBackgroundMusicSheet() }
            case .soundEffects:
                return .dismiss { self.showSoundEffectsSheet() }
            case .more:
                return .dismiss { ThemeSettingView.show() }
            }
        })
    }
    
    private func showDynamicBackgroundSheet() {
        let usingShaderToy = ShaderToy.getUsingShaderToy()
        var sections = [ASListPage.Section]()
        let buildInShaderToys = ShaderToy.getBuildInShaderToys()
        sections.append(.init(cells: buildInShaderToys.map({
            var isSelected = false
            if usingShaderToy.style == $0.style {
                if usingShaderToy.style == .custom, usingShaderToy.customFileName == $0.customFileName {
                    isSelected = true
                } else if usingShaderToy.style != .custom {
                    isSelected = true
                }
            }
            return .iconTitleDetailRadioCell(icon: $0.icon,
                                             iconSize: R.Size.ButtonSmall,
                                             title: $0.title,
                                             detail: $0.author == nil ? nil : "@\($0.author!)",
                                             isSelected: isSelected)
        }), header: .texts([.smallText(R.string.localizable.dynamicBackgroundDesc(), numberOfLines: 0)], pin: false)))
        
        let customShaderToys = ShaderToy.getCustomShaderToys()
        if customShaderToys.count > 0 {
            sections.append(.init(cells: customShaderToys.map({
                var isSelected = false
                if usingShaderToy.style == $0.style, usingShaderToy.customFileName == $0.customFileName {
                    isSelected = true
                }
                return .iconTitleDetailRadioCell(icon: $0.icon,
                                                 iconSize: R.Size.ButtonSmall,
                                                 title: $0.title,
                                                 isSelected: isSelected)
            })))
        }
        
        let listPage = ASListPage(navigation: .defaultNavigation(title: R.string.localizable.dynamicBackground(),
                                                                 titleIcon: .symbolImage(R.image.advance_shader_iconSymbols())),
                                  sections: sections,
                                  bottom: .large(title: R.string.localizable.addDynamicBackground(),
                                                 titleColor: R.Color.LabelPrimary.forceStyle(.dark),
                                                 titleAlignment: .center,
                                                 background: R.Color.Main),
                                  backgroundColor: .clear)
        
        ASSheetView.show(.init(style: .listPage(listPage)), action: { [weak self] action, updation in
            guard let self else { return .dismiss() }
            
            if action.isTapBackground || action.listPageValue?.navigationValue?.isTapClose == true {
                self.showThemeSheet()
                return .dismiss()
            }
            
            if let indexPath = action.listPageValue?.normalItemValue?.indexPath {
                if indexPath.section == 0 {
                    //build in
                    let shaderToy = buildInShaderToys[indexPath.row]
                    Settings.defalut.updateExtra(key: ExtraKey.landscapeShaderToy.rawValue, value: shaderToy.style.rawValue)
                    NotificationCenter.default.post(name: R.NotificationName.LandscapeBackgroundChange,
                                                    object: LandscapeBackgroundView.Background.shader(reload: true))
                } else if indexPath.section == 1 {
                    //custom
                    let shaderToy = customShaderToys[indexPath.row]
                    if let shaderToyFileName = shaderToy.customFileName {
                        Settings.defalut.updateExtra(key: ExtraKey.landscapeShaderToy.rawValue, value: shaderToyFileName)
                        NotificationCenter.default.post(name: R.NotificationName.LandscapeBackgroundChange,
                                                        object: LandscapeBackgroundView.Background.shader(reload: true))
                    }
                }
            } else if action.listPageValue?.isBottom == true {
                //add Shader
                guard let uttype = UTType(filenameExtension: "glsl") else { return .none }
                return .dismiss(completion: { [weak self] in
                    guard let self else { return }
                    FilesImporter.shared.presentImportController(supportedTypes: [uttype], manualHandle: { [weak self] urls in
                        guard let self else { return }
                        urls.forEach({
                            let toUrl = URL(fileURLWithPath: R.Path.Assets.appendingPathComponent($0.lastPathComponent))
                            try? FileManager.safeCopyItem(at: $0, to: toUrl, shouldReplace: true)
                        })
                        self.showDynamicBackgroundSheet()
                    }, cancelHandle: { [weak self] in
                        self?.showDynamicBackgroundSheet()
                    }, in: self.hostingWindowScene)
                })
            }
            return .dismiss()
        })
        
    }
    
    private func showBackgroundMusicSheet() {
        let builtInTracks = BackgroundMusicKit.shared.builtInTracks
        let customTracks = BackgroundMusicKit.shared.customTracks
        let selectedTitle = BackgroundMusicKit.shared.selectedTitle
        
        func radioCell(for track: BackgroundMusicKit.Track) -> ASListPage.Cell {
            .iconTitleDetailRadioCell(title: track.title,
                                      detail: track.author.isEmpty ? nil : "@\(track.author) · CC0",
                                      isSelected: selectedTitle == track.title)
        }
        
        var sections = [ASListPage.Section]()
        var builtInCells = [ASListPage.Cell]()
        builtInCells.append(.iconTitleDetailRadioCell(title: R.string.localizable.off(),
                                                      isSelected: selectedTitle == nil))
        builtInCells.append(contentsOf: builtInTracks.map { radioCell(for: $0) })
        sections.append(.init(cells: builtInCells,
                              header: .texts([.smallText(R.string.localizable.backgroundMusicDesc(), numberOfLines: 0)], pin: false)))
        if !customTracks.isEmpty {
            sections.append(.init(cells: customTracks.map { radioCell(for: $0) }))
        }
        
        let listPage = ASListPage(navigation: .defaultNavigation(title: R.string.localizable.backgroundMusic(),
                                                                 titleIcon: .symbol(.musicNote)),
                                  sections: sections,
                                  bottom: .large(title: R.string.localizable.addBackgroundMusic(),
                                                 titleColor: R.Color.LabelPrimary.forceStyle(.dark),
                                                 titleAlignment: .center,
                                                 background: R.Color.Main),
                                  backgroundColor: .clear)
        
        ASSheetView.show(.init(style: .listPage(listPage)), action: { [weak self] action, _ in
            guard let self else { return .dismiss() }
            
            if action.isTapBackground || action.listPageValue?.navigationValue?.isTapClose == true {
                self.showThemeSheet()
                return .dismiss()
            }
            
            if let indexPath = action.listPageValue?.normalItemValue?.indexPath {
                if indexPath.section == 0 {
                    if indexPath.row == 0 {
                        BackgroundMusicKit.shared.select(title: nil)
                    } else if builtInTracks.indices.contains(indexPath.row - 1) {
                        BackgroundMusicKit.shared.select(title: builtInTracks[indexPath.row - 1].title)
                    }
                } else if indexPath.section == 1, customTracks.indices.contains(indexPath.row) {
                    BackgroundMusicKit.shared.select(title: customTracks[indexPath.row].title)
                }
            } else if action.listPageValue?.isBottom == true {
                return .dismiss(completion: { [weak self] in
                    guard let self else { return }
                    FilesImporter.shared.presentImportController(supportedTypes: BackgroundMusicKit.importTypes, manualHandle: { [weak self] urls in
                        guard let self else { return }
                        try? FileManager.default.createDirectory(atPath: R.Path.Assets, withIntermediateDirectories: true)
                        urls.forEach {
                            let fileName = BackgroundMusicKit.resolvedImportFileName(for: $0)
                            let toUrl = URL(fileURLWithPath: R.Path.Assets.appendingPathComponent(fileName))
                            try? FileManager.safeCopyItem(at: $0, to: toUrl, shouldReplace: true)
                        }
                        self.showBackgroundMusicSheet()
                    }, cancelHandle: { [weak self] in
                        self?.showBackgroundMusicSheet()
                    }, in: self.hostingWindowScene)
                })
            }
            return .dismiss()
        })
    }
    
    private func showSoundEffectsSheet() {
        let packs = FocusSoundEffects.shared.packs
        let selectedName = FocusSoundEffects.shared.selectedPackName
        var cells = [ASListPage.Cell]()
        cells.append(.iconTitleDetailRadioCell(title: R.string.localizable.off(),
                                               isSelected: selectedName == nil))
        cells.append(contentsOf: packs.map { pack in
            .iconTitleDetailRadioCell(title: pack.name,
                                      detail: FocusSoundEffects.licenseDetail,
                                      isSelected: selectedName == pack.name)
        })
        let listPage = ASListPage(navigation: .defaultNavigation(title: R.string.localizable.soundEffects(),
                                                                 titleIcon: .symbol(.speakerWave2)),
                                  sections: [.init(cells: cells)],
                                  backgroundColor: .clear)
        ASSheetView.show(.init(style: .listPage(listPage)), action: { action, _ in
            if action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            guard let indexPath = action.listPageValue?.normalItemValue?.indexPath else {
                return .dismiss()
            }
            if indexPath.row == 0 {
                FocusSoundEffects.shared.select(packName: nil)
            } else if packs.indices.contains(indexPath.row - 1) {
                FocusSoundEffects.shared.select(packName: packs[indexPath.row - 1].name)
            }
            return .dismiss()
        }, dismiss: { [weak self] in
            self?.showThemeSheet()
        })
    }
    
    //MARK: - 主题（轮播样式切换）
    
    private func showCarouselStyleSheet() {
        let scaleLayouts = ScaleTransformViewOptions.Layout.allCases.filter({ $0 != .blur })
        let stackLayouts = StackTransformViewOptions.Layout.allCases.filter({ $0 != .blur })
        let snapshotLayouts = SnapshotTransformViewOptions.Layout.allCases
        let currentStyle = LandscapeCarouselStyle.current
        
        func radioCell(icon: ASIcon, title: String, selected: Bool) -> ASListPage.Cell {
            .normal([
                .icon(icon, iconSize: .fixSize(CGSize(R.Size.ButtonSmall))),
                .title(.largeText(title)),
                .radio(.init(isSelected: selected))
            ])
        }
        
        let sections: [ASListPage.Section] = [
            .init(cells: scaleLayouts.map {
                radioCell(icon: $0.icon,
                          title: LandscapeCarouselStyle.displayTitle(for: $0.rawValue),
                          selected: currentStyle == .scale && LandscapeCarouselStyle.currentScaleLayout == $0)
            }, header: .defaultHeader(title: "Scale")),
            .init(cells: stackLayouts.map {
                radioCell(icon: $0.icon,
                          title: LandscapeCarouselStyle.displayTitle(for: $0.rawValue),
                          selected: currentStyle == .stack && LandscapeCarouselStyle.currentStackLayout == $0)
            }, header: .defaultHeader(title: "Stack")),
            .init(cells: snapshotLayouts.map {
                radioCell(icon: $0.icon,
                          title: LandscapeCarouselStyle.displayTitle(for: $0.rawValue),
                          selected: currentStyle == .snapshot && LandscapeCarouselStyle.currentSnapshotLayout == $0)
            }, header: .defaultHeader(title: "Snapshot"))
        ]
        
        let listPage = ASListPage(navigation: .defaultNavigation(title: R.string.localizable.carouselStyle(),
                                                                 titleIcon: .symbol(.squareStack),
                                                                 tools: [.symbol(.sliderHorizontal3)]),
                                  sections: sections,
                                  backgroundColor: .clear)
        
        ASSheetView.show(.init(style: .listPage(listPage)), action: { [weak self] action, _ in
            guard let self else { return .dismiss() }
            if action.listPageValue?.navigationValue?.isTapClose == true || action.isTapBackground {
                self.showThemeSheet()
                return .dismiss()
            }
            
            if let _ = action.listPageValue?.navigationValue?.tapToolsValue {
                self.showCarouselConfigSheet()
                return .dismiss()
            }
            
            guard let indexPath = action.listPageValue?.normalItemValue?.indexPath else { return .none }
            
            switch indexPath.section {
            case 0:
                let layout = scaleLayouts[indexPath.row]
                guard !(currentStyle == .scale && LandscapeCarouselStyle.currentScaleLayout == layout) else {
                    return .dismiss()
                }
                LandscapeCarouselStyle.select(style: .scale, scaleLayout: layout)
            case 1:
                let layout = stackLayouts[indexPath.row]
                guard !(currentStyle == .stack && LandscapeCarouselStyle.currentStackLayout == layout) else {
                    return .dismiss()
                }
                LandscapeCarouselStyle.select(style: .stack, stackLayout: layout)
            case 2:
                let layout = snapshotLayouts[indexPath.row]
                guard !(currentStyle == .snapshot && LandscapeCarouselStyle.currentSnapshotLayout == layout) else {
                    return .dismiss()
                }
                LandscapeCarouselStyle.select(style: .snapshot, snapshotLayout: layout)
                //Snapshot切片在生成时固化 切换Layout需提升版本强制重建
                LandscapeCarouselStyle.snapshotOptionsVersion += 1
            default:
                return .dismiss()
            }
            
            return .dismiss { [weak self] in
                self?.reloadAll(keepFocus: true)
            }
        })
    }
    
    //MARK: - 配置（轮播样式options调整）
    
    ///配置入口：单层listPage平铺当前样式全部options
    private func showCarouselConfigSheet() {
        let style = LandscapeCarouselStyle.current
        let flatItems = Self.flatCarouselOptionItems(style: style)
        let listPage = makeCarouselOptionsListPage(style: style, flatItems: flatItems)
        
        ASSheetView.show(.init(style: .listPage(listPage),
                               panGestureShouldBegin: { gesture in
            //避免拖动slider时触发sheet下滑关闭
            return !(gesture.view is UISlider)
        }), action: { [weak self] action, updation in
            guard let self else { return .dismiss() }
            
            if action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            
            guard let normal = action.listPageValue?.normalItemValue else { return .none }
            let indexPath = normal.indexPath
            
            //最后一节为Reset：清除当前Layout持久化并恢复出厂值
            if indexPath.section >= flatItems.count {
                style.resetOptions()
                self.refreshCarouselForOptionChange()
                let refreshed = Self.flatCarouselOptionItems(style: style)
                updation?(.listPage(self.makeCarouselOptionsListPage(style: style, flatItems: refreshed)))
                return .none
            }
            
            let entry = flatItems[indexPath.section]
            let item = entry.item
            
            //slider / switch 子控件回调
            if let subActions = normal.subActions {
                switch item.kind {
                case .number:
                    if let progress = subActions.extraValue as? Float,
                       let value = item.numberValue(fromProgress: progress) {
                        item.update(number: value)
                        self.refreshCarouselForOptionChange()
                    }
                    return .none
                case .toggle:
                    if let isOn = subActions.extraValue as? Bool {
                        item.update(toggle: isOn)
                        //3D等Enabled开关重新开启会以默认值新建子结构 重放持久化子项
                        style.applyPersistedOptions()
                        self.refreshCarouselForOptionChange()
                    }
                    return .none
                default:
                    return .none
                }
            }
            
            //optionalNumber / selection 保持二级弹窗
            switch item.kind {
            case .optionalNumber:
                return .dismiss { [weak self] in
                    self?.showCarouselOptionalPicker(item: item)
                }
            case .selection(let titles, _, _):
                return .dismiss { [weak self] in
                    self?.showCarouselSelectionSheet(item: item, titles: titles)
                }
            default:
                return .none
            }
        }, dismiss: { [weak self] in
            self?.showCarouselStyleSheet()
        })
    }
    
    ///将分组options展平为「一节一项」并在分组首项附带header标题
    private static func flatCarouselOptionItems(style: LandscapeCarouselStyle) -> [(item: LandscapeCarouselOptionItem, header: String?)] {
        var result = [(item: LandscapeCarouselOptionItem, header: String?)]()
        for section in style.optionSections {
            for (index, item) in section.items.enumerated() {
                result.append((item, index == 0 ? section.title : nil))
            }
        }
        return result
    }
    
    ///构建配置用listPage：number用slider、toggle用switch、其余用chevron二级入口
    private func makeCarouselOptionsListPage(style: LandscapeCarouselStyle,
                                             flatItems: [(item: LandscapeCarouselOptionItem, header: String?)]) -> ASListPage {
        var sections = flatItems.map { entry -> ASListPage.Section in
            let cell: ASListPage.Cell
            let itemLayout: ASViewLayout
            switch entry.item.kind {
            case .number:
                let item = entry.item
                cell = .iconTitleProgressCell(title: item.title,
                                              progress: .init(value: item.numberProgress,
                                                              interaction: .enabled,
                                                              showValue: true,
                                                              valueDisplayFormatter: { item.numberDisplayFormatter($0) }))
                itemLayout = .fixedHeight(R.Size.ItemHeightExtraLarge)
            case .toggle:
                cell = .iconTitleDetailSwitchCell(title: entry.item.title,
                                                  state: entry.item.currentBool ? .on : .off,
                                                  enablePressEffect: false)
                itemLayout = .fixedHeight(R.Size.ItemHeightLarge)
            case .optionalNumber, .selection:
                cell = .iconTitleChevronCell(title: entry.item.title,
                                             chevronTitle: entry.item.displayValue)
                itemLayout = .fixedHeight(R.Size.ItemHeightLarge)
            }
            return .init(cells: [cell],
                         header: entry.header.map { .defaultHeader(title: $0) },
                         itemLayout: itemLayout)
        }
        
        sections.append(.init(cells: [.iconTitleChevronCell(title: "Reset to Default",
                                                            titleColor: R.Color.Red)],
                              header: .defaultHeader(title: "Reset"),
                              itemLayout: .fixedHeight(R.Size.ItemHeightLarge)))
        
        return ASListPage(navigation: .defaultNavigation(title: "\(style.layoutTitle) Options",
                                                         titleIcon: .symbol(.sliderHorizontal3)),
                          sections: sections,
                          backgroundColor: .clear)
    }
    
    ///可空数值配置项的picker 首行None表示不设置
    private func showCarouselOptionalPicker(item: LandscapeCarouselOptionItem) {
        guard case .optionalNumber(let values, _, let decimals, _) = item.kind else { return }
        let datas = ["None"] + values.map { LandscapeCarouselOptionItem.format($0, decimals: decimals) }
        var selectedIndex = 0
        if let currentValue = item.currentOptionalNumber,
           let index = values.firstIndex(where: { abs($0 - currentValue) < 0.00001 }) {
            selectedIndex = index + 1
        }
        
        ASSheetView.show(.init(style: .picker(title: item.title,
                                              datas: datas,
                                              selectedIndex: selectedIndex)),
                         action: { [weak self] action, _ in
            guard let self else { return .dismiss() }
            if let pickerValue = action.pickerValue {
                item.update(optionalNumber: pickerValue.index == 0 ? nil : values[pickerValue.index - 1])
                self.refreshCarouselForOptionChange()
            }
            return .none
        }, dismiss: { [weak self] in
            self?.showCarouselConfigSheet()
        })
    }
    
    ///枚举单选配置项
    private func showCarouselSelectionSheet(item: LandscapeCarouselOptionItem, titles: [String]) {
        OptionsSheetView.show(icon: .symbol(.sliderHorizontal3),
                              title: item.title,
                              options: titles,
                              selectedIndex: item.currentSelectionIndex) { [weak self] index in
            guard let self else { return }
            if let index {
                item.update(selection: index)
                self.refreshCarouselForOptionChange()
            }
            self.showCarouselConfigSheet()
        }
    }
    
    ///配置变化后实时刷新轮播效果
    private func refreshCarouselForOptionChange() {
        if LandscapeCarouselStyle.current == .snapshot {
            //Snapshot的切片在快照生成时固化 需要提升版本号并重建
            LandscapeCarouselStyle.snapshotOptionsVersion += 1
            reloadAll(keepFocus: true)
        } else {
            carouselLayout.invalidateLayoutInBatchUpdate()
        }
    }
    
    //MARK: - List layout (carousel disabled)
    
    /// Match GameListView cover math; one horizontally scrolling row per platform.
    private func createListLayout() -> UICollectionViewLayout {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.contentInsetsReference = UIDevice.isPhoneDuo ? .none : .safeArea
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] sectionIndex, env in
            // Nil here is an internal UIKit exception once the list still has
            // content for this section. A filter can shrink displaySections
            // before the hidden list finishes its deferred bounds resolve.
            guard let self, self.displaySections.indices.contains(sectionIndex) else {
                return Self.placeholderListSection()
            }
            let gameType = self.displaySections[sectionIndex].gameType
            let itemSpacing = R.Size.ContentSpaceMedium - R.Size.GamesListSelectionEdge * 2
            let sectionInsetTop = R.Size.ContentSpaceTiny
            let sectionInsetBottom = R.Size.ContentSpaceMedium
            let hideTitle = R.Style.GamesHideTitle
            
            var column: CGFloat
            if UIDevice.isPad || UIDevice.isTV {
                column = UIDevice.isPadMini ? 5 : 6
            } else {
                column = UIDevice.isStandardPhone ? 4 : 5
            }
            
            let totleSpacing = (R.Size.ContentSpaceMedium - R.Size.GamesListSelectionEdge) * 2 + itemSpacing * (column - 1)
            let itemEstimatedWidth = max((env.container.contentSize.width - totleSpacing) / column, 1)
            let coverWidth = max(itemEstimatedWidth - R.Size.GamesListSelectionEdge * 2, 1)
            let coverHeight = coverWidth / R.Size.GameCoverRatio(gameType: gameType)
            let titleHeight = hideTitle ? 0 : (R.Size.ContentSpaceSmall + R.Font.Footnote().lineHeight)
            let itemEstimatedHeight = R.Size.GamesListSelectionEdge + coverHeight + titleHeight + R.Size.GamesListSelectionEdge
            self.listCoverSizes[gameType] = CGSize(width: coverWidth, height: coverHeight)
            
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(itemEstimatedWidth),
                                                                                 heightDimension: .absolute(itemEstimatedHeight)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(itemEstimatedWidth),
                                                                                              heightDimension: .absolute(itemEstimatedHeight)),
                                                           subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.orthogonalScrollingBehavior = .continuous
            section.interGroupSpacing = itemSpacing
            let groupHorizontalInset = R.Size.ContentSpaceMedium - R.Size.GamesListSelectionEdge
            section.contentInsets = NSDirectionalEdgeInsets(top: sectionInsetTop,
                                                            leading: groupHorizontalInset,
                                                            bottom: sectionInsetBottom,
                                                            trailing: groupHorizontalInset)
            section.supplementariesFollowContentInsets = false
            
            let headerItem = NSCollectionLayoutBoundarySupplementaryItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                                                                            heightDimension: .estimated(R.Size.ItemHeightSmall)),
                                                                         elementKind: UICollectionView.elementKindSectionHeader,
                                                                         alignment: .top)
            section.boundarySupplementaryItems = [headerItem]
            return section
        }, configuration: configuration)
    }
    
    /// Used when the solver asks for a section the current filter no longer has.
    private static func placeholderListSection() -> NSCollectionLayoutSection {
        let size = NSCollectionLayoutSize(widthDimension: .absolute(1), heightDimension: .absolute(1))
        let item = NSCollectionLayoutItem(layoutSize: size)
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [item])
        return NSCollectionLayoutSection(group: group)
    }
    
    /// Avoid `=== listView` / `=== carouselView` in data source — those lazy vars re-enter during init.
    private func isListCollectionView(_ collectionView: UICollectionView) -> Bool {
        collectionView.collectionViewLayout is UICollectionViewCompositionalLayout
    }
    
    private func isCarouselCollectionView(_ collectionView: UICollectionView) -> Bool {
        collectionView.collectionViewLayout is CollectionViewPagingLayout
    }
    
    private func applyContentMode() {
        let enabled = isCarouselEnabled
        carouselView.isHidden = !enabled
        carouselView.isUserInteractionEnabled = enabled
        listView.isHidden = enabled
        listView.isUserInteractionEnabled = !enabled
        if enabled {
            if carouselView.dataSource == nil {
                carouselView.dataSource = self
                carouselView.delegate = self
            }
            infoPanelView.isUserInteractionEnabled = true
            applyCarouselPagingMode()
        } else {
            // Paging layout observes bounds and async performBatchUpdates.
            // A hidden carousel with a live dataSource crashes when games are
            // inserted (8→9, 0 inserted) after returning from Import.
            carouselView.dataSource = nil
            carouselView.delegate = nil
            infoPanelView.isHidden = true
            infoPanelView.alpha = 1
            infoPanelView.isUserInteractionEnabled = false
            lastPanelAnchor = .zero
        }
    }
    
    private func listGame(at indexPath: IndexPath) -> Game? {
        guard displaySections.indices.contains(indexPath.section),
              displaySections[indexPath.section].games.indices.contains(indexPath.item) else {
            return nil
        }
        return displaySections[indexPath.section].games[indexPath.item]
    }
    
    private func listIndexPath(for gameId: String) -> IndexPath? {
        for (section, entry) in displaySections.enumerated() {
            if let row = entry.games.firstIndex(where: { $0.id == gameId }) {
                return IndexPath(item: row, section: section)
            }
        }
        return nil
    }
    
    private func showListGameEditSheet(game: Game) {
        GameOptionsView.show(scene: .common,
                             games: [game],
                             shouldHide: {
            $0 == .genHomeMenu || $0 == .delete
        })
    }
    
    //MARK: - Carousel paging & info panel
    
    /// Between `.fast` (0.99) and `.normal` (0.998). Full-width cards need a short tail, not a long coast.
    private static let carouselDecelerationRate = UIScrollView.DecelerationRate(rawValue: 0.991)
    
    /// Continuous scroll with page-aligned landing: UIKit owns bounce/deceleration.
    private func applyCarouselPagingMode() {
        carouselView.isPagingEnabled = false
        carouselView.decelerationRate = Self.carouselDecelerationRate
        carouselView.alwaysBounceHorizontal = true
        infoPanelView.alpha = 1
        infoPanelView.isUserInteractionEnabled = true
    }
    
    /// Normalized flick speed in pt/ms. UIKit reports pt/s on most builds.
    private func carouselFlickSpeed(_ velocityX: CGFloat) -> CGFloat {
        var speed = abs(velocityX)
        if speed > 20 {
            speed /= 1000
        }
        return speed
    }
    
    /// Discrete flick bands: 1...5 pages, and only an all-out flick jumps to the end.
    /// Thresholds are shifted +2 bands from the previous curve (old 3-page force = new 1-page).
    private func carouselPagesForVelocity(_ velocityX: CGFloat, pageCount: Int) -> Int {
        let speed = carouselFlickSpeed(velocityX)
        if speed < 0.25 {
            return 0
        }
        if speed < 2.0 {
            return 1
        }
        if speed < 2.8 {
            return 2
        }
        if speed < 3.2 {
            return 3
        }
        if speed < 3.4 {
            return 4
        }
        if speed < 3.5 {
            return 5
        }
        return pageCount
    }
    
    /// Page count comes from flick bands only. Proposed offset is used for direction, not distance.
    private func carouselTargetPage(offset: CGFloat,
                                    proposedOffset: CGFloat,
                                    velocityX: CGFloat,
                                    pageWidth: CGFloat,
                                    pageCount: Int) -> Int {
        guard pageCount > 0, pageWidth > 0 else { return 0 }
        let speed = carouselFlickSpeed(velocityX)
        
        guard speed >= 0.25 else {
            return min(max(Int((offset / pageWidth).rounded()), 0), pageCount - 1)
        }
        
        let direction: Int
        if abs(proposedOffset - offset) > 0.5 {
            direction = proposedOffset > offset ? 1 : -1
        } else {
            direction = velocityX > 0 ? -1 : 1
        }
        
        let pages = max(carouselPagesForVelocity(velocityX, pageCount: pageCount), 1)
        let raw = direction > 0
            ? Int(floor(offset / pageWidth)) + pages
            : Int(ceil(offset / pageWidth)) - pages
        return min(max(raw, 0), pageCount - 1)
    }
    
    /// Info panel follows the focused cover's bottom edge and stays centered under it.
    private func updateInfoPanelPosition() {
        guard isCarouselEnabled else { return }
        let index = carouselLayout.currentPage
        guard index >= 0, index < displayGames.count,
              let cell = carouselView.cellForItem(at: IndexPath(item: index, section: 0)) as? GameLandscapeCarouselCell,
              let cardSuperview = cell.cardView.superview else { return }
        
        // cardView.frame is the post-transform bounds; the focused card is near identity.
        let cardFrame = convert(cell.cardView.frame, from: cardSuperview)
        guard cardFrame.width > 0, cardFrame.height > 0 else { return }
        
        let anchor = CGPoint(x: cardFrame.midX, y: cardFrame.maxY + R.Size.ContentSpaceMedium)
        guard anchor != lastPanelAnchor else { return }
        lastPanelAnchor = anchor
        
        infoPanelView.snp.updateConstraints { make in
            make.centerX.equalTo(self.snp.leading).offset(anchor.x)
            make.top.equalTo(self.snp.top).offset(anchor.y)
        }
    }
    // MARK: - Carousel FocusKit

    private var currentCarouselFocusView: UIView? {
        let index = carouselLayout.currentPage
        guard index >= 0,
              carouselView.numberOfItems(inSection: 0) > index,
              let cell = carouselView.cellForItem(at: IndexPath(item: index, section: 0)) as? GameLandscapeCarouselCell else {
            return nil
        }
        return cell.focusContentView
    }

    /// Current cover is the only focusable target. Left/right change pages via the paging layout.
    /// Do not put press/focus lift on `cardView` — the carousel layout owns that transform.
    private func syncCarouselFocusTargets() {
        guard isCarouselEnabled else { return }
        let current = carouselLayout.currentPage
        for indexPath in carouselView.indexPathsForVisibleItems {
            guard let cell = carouselView.cellForItem(at: indexPath) as? GameLandscapeCarouselCell else { continue }
            let isCurrent = indexPath.item == current
            if cell.enablePressEffect != isCurrent {
                cell.enablePressEffect = isCurrent
            }
            cell.isFocusable = false

            let focusView = cell.focusContentView
            focusView.isFocusable = isCurrent
            if isCurrent {
                bindCarouselCardFocus(focusView)
            } else {
                focusView.focusCommands = []
                focusView.onFocusConfirm = nil
            }
        }
    }

    private func bindCarouselCardFocus(_ cardView: UIView) {
        let moveTitle = R.string.localizable.focusHintMove()
        cardView.focusCommands = [
            FocusCommand(key: .left, title: moveTitle, handler: { [weak self] in
                guard let self else { return true }
                return self.shiftCarouselPage(Locale.isRTLLanguage ? 1 : -1)
            }),
            FocusCommand(key: .right, title: moveTitle, handler: { [weak self] in
                guard let self else { return true }
                return self.shiftCarouselPage(Locale.isRTLLanguage ? -1 : 1)
            })
        ]
        cardView.onFocusConfirm = { [weak self] in
            self?.confirmCurrentCarouselItem()
            return true
        }
    }

    @discardableResult
    private func shiftCarouselPage(_ offset: Int) -> Bool {
        let count = carouselView.numberOfItems(inSection: 0)
        let next = carouselLayout.currentPage + offset
        guard count > 0, next >= 0, next < count else { return true }
        focusCarouselPage(next, animated: true)
        return true
    }

    private func confirmCurrentCarouselItem() {
        let index = max(carouselLayout.currentPage, 0)
        collectionView(carouselView, didSelectItemAt: IndexPath(item: index, section: 0))
    }

    private func transferCarouselCardFocusIfNeeded() {
        guard let focused = FocusSystem.shared.currentFocusedView, isCarouselCard(focused) else { return }
        guard let card = currentCarouselFocusView, card !== focused else { return }
        FocusSystem.shared.focus(card)
    }

    private func isCarouselCard(_ view: UIView) -> Bool {
        var node: UIView? = view
        while let current = node {
            if current is GameLandscapeCarouselCell { return true }
            node = current.superview
        }
        return false
    }
    
    // MARK: - Others
    func scrollToLastGame() {
        guard games.count > 0 else { return }
        if isCarouselEnabled {
            carouselLayout.setCurrentPage(games.count - 1, animated: true)
        } else {
            let lastSection = listView.lastSection
            let itemCounts = collectionView(listView, numberOfItemsInSection: lastSection)
            if itemCounts > 0 {
                listView.safeScrollToItem(at: IndexPath(row: itemCounts-1, section: lastSection), at: .bottom, animated: true)
            }
        }
    }
    
    func scrollToFirstGame() {
        guard games.count > 0 else { return }
        if isCarouselEnabled {
            carouselLayout.setCurrentPage(0, animated: true)
        } else {
            listView.safeScrollToItem(at: IndexPath(row: 0, section: 0), at: .top, animated: true)
        }
    }
}

//MARK: - UICollectionViewDataSource
extension GameListLandscapeView: UICollectionViewDataSource {
    ///轮播cell的封面尺寸 底部为聚焦信息面板预留空间
    private var carouselCoverHeight: CGFloat {
        if #available(iOS 27.1, tvOS 27.1, *), DuoTabletopKit.isTabletopMode {
            return 152
        }
        if UIDevice.isPhone && !UIDevice.isPhoneDuoInnerFullScreen {
            let carouselHeight = carouselView.bounds.height > 0 ? carouselView.bounds.height : 300
            return max(carouselHeight - GameLandscapeCarouselCell.infoPanelReserve - R.Size.ContentSpaceLarge, 100) * (UIDevice.isPhoneDuoOuter ? 0.8 : 1.0)
        } else {
            return R.Size.ApplicationWindowSize.height/3
        }
    }
    
    private func sizedCard(ratio: CGFloat) -> CGSize {
        let coverHeight = carouselCoverHeight
        var coverWidth = coverHeight * ratio
        let maxWidth = max(bounds.width * 0.4, sizeScaled(100))
        coverWidth = min(coverWidth, maxWidth)
        return CGSize(width: coverWidth, height: coverHeight)
    }
    
    private func cardSize(for game: Game) -> CGSize {
        sizedCard(ratio: R.Size.GameCoverRatio(gameType: game.effectiveGameType))
    }
    
    private var showsEmptyCard: Bool { displayGames.isEmpty }
    
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        if isListCollectionView(collectionView) {
            return displaySections.count
        }
        return 1
    }
    
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if isListCollectionView(collectionView) {
            guard displaySections.indices.contains(section) else { return 0 }
            return displaySections[section].games.count
        }
        return showsEmptyCard ? 1 : displayGames.count
    }
    
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if isListCollectionView(collectionView) {
            let cell = collectionView.dequeueReusableCell(withClass: GameCollectionViewCell.self, for: indexPath)
            if let game = listGame(at: indexPath) {
                let gameType = displaySections[indexPath.section].gameType
                cell.setData(game: game,
                             isSelect: false,
                             highlightString: nil,
                             coverSize: listCoverSizes[gameType] ?? .zero,
                             showTitle: !R.Style.GamesHideTitle,
                             indexPath: indexPath)
                cell.isFocusable = true
                cell.onFocusConfirm = { [weak self] in
                    guard let self else { return true }
                    game.handleTapAction(in: self.hostingWindowScene)
                    return true
                }
            }
            return cell
        }
        
        let cell = collectionView.dequeueReusableCell(withClass: LandscapeCarouselStyle.current.cellClass, for: indexPath)
        if showsEmptyCard {
            cell.setEmptyPlaceholder(cardSize: sizedCard(ratio: 0.7))
        } else {
            cell.setData(game: displayGames[indexPath.row], cardSize: cardSize(for: displayGames[indexPath.row]))
        }
        return cell
    }
    
    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        guard isListCollectionView(collectionView),
              kind == UICollectionView.elementKindSectionHeader,
              displaySections.indices.contains(indexPath.section) else {
            return UICollectionReusableView()
        }
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withClass: GamesCollectionReusableView.self, for: indexPath)
        let entry = displaySections[indexPath.section]
        header.setData(gameType: entry.gameType,
                       gamesCount: entry.games.count,
                       allowsFold: false)
        header.backgroundColor = .clear
        header.didTapGameCount = nil
        header.gamesCountButton.isFocusable = false
        header.didTapPlatform = {
            if entry.gameType != .unknown {
                ASWebView.show(url: R.URLs.History(gameType: entry.gameType))
            }
        }
        return header
    }
}

//MARK: - UICollectionViewDelegate
extension GameListLandscapeView: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard isCarouselCollectionView(collectionView),
              let card = cell as? TransformableView,
              collectionView.bounds.width > 0 else { return }

        // Paging layout can calculate attributes before the new cell is available.
        // A reused cover must not keep its previous page's transform or stacking order.
        let offset = (collectionView.contentOffset.x + collectionView.contentInset.left) / collectionView.bounds.width
        let progress = CGFloat(indexPath.item) - offset
        cell.contentView.layoutIfNeeded()
        card.transform(progress: progress)
        cell.layer.zPosition = CGFloat(card.zPosition(progress: progress))
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        if isListCollectionView(collectionView) {
            if let game = listGame(at: indexPath) {
                game.handleTapAction(in: hostingWindowScene)
            }
            return false
        }
        return true
    }
    
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard isCarouselCollectionView(collectionView) else { return }
        if showsEmptyCard {
            UIDevice.generateHaptic()
            guard HomeTabBar.allowsImport else { return }
            NotificationCenter.default.post(name: R.NotificationName.HomeSelectionChange, object: HomeTabBar.BarSelection.imports)
            return
        }
        // Tap a side card to focus it; tap the focused card to start the game.
        if indexPath.row != carouselLayout.currentPage {
            focusCarouselPage(indexPath.row, animated: true)
        } else if let game = focusedGame {
            UIDevice.generateHaptic()
            game.handleTapAction(in: hostingWindowScene)
        }
    }
    
    func scrollViewWillEndDragging(_ scrollView: UIScrollView,
                                   withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard let collectionView = scrollView as? UICollectionView,
              isCarouselCollectionView(collectionView),
              !showsEmptyCard else { return }
        let pageWidth = scrollView.bounds.width
        let pageCount = collectionView.numberOfItems(inSection: 0)
        guard pageWidth > 0, pageCount > 0 else { return }
        
        let targetPage = carouselTargetPage(offset: scrollView.contentOffset.x,
                                            proposedOffset: targetContentOffset.pointee.x,
                                            velocityX: velocity.x,
                                            pageWidth: pageWidth,
                                            pageCount: pageCount)
        // Keep system deceleration; only pin the destination to a card.
        targetContentOffset.pointee = CGPoint(x: CGFloat(targetPage) * pageWidth, y: 0)
        // Apply the landing card's background now so cards flying past do not flash theirs.
        settlingBackgroundPage = targetPage
        applyCarouselBackground(for: targetPage)
    }
    
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard let collectionView = scrollView as? UICollectionView,
              isCarouselCollectionView(collectionView) else { return }
        settlingBackgroundPage = nil
    }
    
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard let collectionView = scrollView as? UICollectionView,
              isCarouselCollectionView(collectionView) else { return }
        if !decelerate {
            finishCarouselBackgroundSettling()
        }
    }
    
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard let collectionView = scrollView as? UICollectionView,
              isCarouselCollectionView(collectionView) else { return }
        finishCarouselBackgroundSettling()
        syncCarouselFocusTargets()
        transferCarouselCardFocusIfNeeded()
    }
    
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard let collectionView = scrollView as? UICollectionView,
              isCarouselCollectionView(collectionView) else { return }
        finishCarouselBackgroundSettling()
        syncCarouselFocusTargets()
        transferCarouselCardFocusIfNeeded()
    }
    
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let collectionView = scrollView as? UICollectionView,
              isCarouselCollectionView(collectionView) else { return }
        updateInfoPanelPosition()
    }
}

//MARK: - CollectionViewPagingLayoutDelegate
extension GameListLandscapeView: CollectionViewPagingLayoutDelegate {
    func onCurrentPageChanged(layout: CollectionViewPagingLayout, currentPage: Int) {
        guard isCarouselEnabled else { return }
        updateFocusedGameInfo()
        updateInfoPanelPosition()
        syncCarouselFocusTargets()
        transferCarouselCardFocusIfNeeded()
        if !FocusSystem.shared.hasExternalInput {
            UIDevice.generateHaptic(style: .light)
        }
    }
}

// MARK: - UIGestureRecognizerDelegate
extension GameListLandscapeView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Long-press should win over the cell tap.
        return false
    }
}

#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
extension GameListLandscapeView {
    func debugSearch(_ text: String) {
        startSearch(text: text)
    }

    func debugGame(_ collection: UICollectionView, at path: IndexPath) -> Game? {
        if collection === listView { return listGame(at: path) }
        guard collection === carouselView, displayGames.indices.contains(path.item) else { return nil }
        return displayGames[path.item]
    }

    func debugLongPress(_ collection: UICollectionView, at path: IndexPath) -> Bool {
        guard let game = debugGame(collection, at: path), !game.isInvalidated else { return false }
        showListGameEditSheet(game: game)
        return true
    }
}
#endif
