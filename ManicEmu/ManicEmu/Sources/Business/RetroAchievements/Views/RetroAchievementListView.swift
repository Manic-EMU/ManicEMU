//
//  RetroAchievementListView.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/8/19.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

enum AchievementBackground {
    static func add(to container: UIView, local: Bool) {
        let artwork = UIImageView(image: local ? R.image.local_retro_bg() : R.image.retro_bg())
        artwork.contentMode = .scaleAspectFill
        artwork.clipsToBounds = local
        container.addSubview(artwork)
        artwork.snp.makeConstraints { make in
            make.top.equalToSuperview()
            make.leading.lessThanOrEqualToSuperview()
            make.trailing.greaterThanOrEqualToSuperview()
            make.centerX.equalToSuperview()
        }

        guard local else { return }
        // Fade the original pattern into the sheet color before the game title.
        let background = R.Color.BackgroundPrimary
        let light = background.forceStyle(.light)
        let dark = background.forceStyle(.dark)
        let fade = GradientView()
        fade.setupGradient(
            colors: [
                UIColor(.dm, light: light.withAlphaComponent(0.58), dark: dark.withAlphaComponent(0.68)),
                UIColor(.dm, light: light.withAlphaComponent(0.72), dark: dark.withAlphaComponent(0.78)),
                background.withAlphaComponent(0.94),
                background
            ],
            locations: [0, 0.24, 0.58, 0.86],
            direction: .topToBottom
        )
        artwork.addSubview(fade)
        fade.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
}

class RetroAchievementListView: BaseView {
    private lazy var collectionView: BlankSlateCollectionView = {
        let view = BlankSlateCollectionView(frame: .zero, collectionViewLayout: createLayout())
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.register(cellWithClass: RetroAchievementsListCell.self)
        view.showsVerticalScrollIndicator = false
        view.dataSource = self
        view.contentInset = .insets(top: 90,
                                    bottom: R.Size.ContentInsetBottom(window: hostingWindow))
        let blankView = BlankSlateEmptyView(image: .symbolImage(.gamecontrollerFill).applySymbolConfig(size: 70, color: R.Color.LabelSecondary), title: R.string.localizable.achievementsNotSupport(game.displayName))
        blankView.label.isHidden = true
        view.blankSlateView = blankView
        if UIDevice.isPhoneDuo {
            view.contentInsetAdjustmentBehavior = .never
            view.insetsLayoutMarginsFromSafeArea = false
        }
        return view
    }()
    
    private lazy var navigationView: ASNavigationView = {
        let view = ASNavigationView(.defaultNavigation())
        view.didTapClose = { [weak self] in
            guard let self else { return }
            if self.showAsSheet {
                self.hide()
            }
        }
        return view
    }()
    
    private var game: Game
    private var cheevosGame: CheevosGame? = nil
    private var quitGamingNotification: Any? = nil
    private var didClose: (()->Void)? = nil
    
    required init?(parameters: Any...) {
        guard let game = parameters.compactMap({ $0 as? Game }).first else {
            return nil
        }
        self.game = game
        super.init(frame: .zero)
        
        let local = LocalAchievements.shared.supports(game)
        AchievementBackground.add(to: self, local: local)
        
        addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        
        addSubview(navigationView)
        updateNavigationViewConstraints()
        
        if local {
            cheevosGame = LocalAchievements.shared.gameInfo(for: game)
            if cheevosGame == nil, let blank = collectionView.blankSlateView as? BlankSlateEmptyView {
                blank.label.text = R.string.localizable.localAchievementsUnavailable()
                blank.label.isHidden = false
            }
            collectionView.reloadData()
            return
        }

#if os(iOS) && !SIMULATOR
        if PlayViewController.isGaming, let live = PS2EmulatorBridge.shared.achievementSnapshot(for: game) {
            cheevosGame = live
            collectionView.reloadData()
            return
        }
#endif
        let gamePath = game.romUrl.path
        let didShowLoading: Bool
        if let cached = CheevosBridge.cachedGameInfo(forPath: gamePath) {
            cheevosGame = cached
            collectionView.reloadData()
            didShowLoading = false
        } else {
            UIView.makeLoading()
            didShowLoading = true
        }
        
        CheevosBridge.getCheevosGameInfo(gamePath,
                                         consoleId: game.retroAchievementsConsoleId,
                                         reuseInGameClient: PlayViewController.isGaming && !game.isPCSX2Core) { [weak self] result, cheevosGame in
            guard let self else { return }
            if didShowLoading {
                UIView.hideLoading()
            }
            if let cheevosGame {
                self.cheevosGame = cheevosGame
                self.collectionView.reloadData()
                return
            }
            // Keep a stale cache on screen; only show errors when nothing is available.
            guard self.cheevosGame == nil, let blankView = self.collectionView.blankSlateView as? BlankSlateEmptyView else {
                return
            }
            blankView.label.isHidden = false
            if result == GetGameInfoResult.noLoaded {
                blankView.label.text = R.string.localizable.achievementsNotSupport(self.game.displayName)
            } else if result == GetGameInfoResult.noLogin {
                blankView.label.text = R.string.localizable.achievementsLoginFail()
            } else if result == GetGameInfoResult.serverError {
                blankView.label.text = R.string.localizable.achievementsServerError()
            } else if result == GetGameInfoResult.unknown {
                blankView.label.text = R.string.localizable.errorUnknown()
            }
            
            if let _ = AchievementsUser.getUser(),
               result != GetGameInfoResult.serverError,
               self.game.enableAchievements {
                UIView.makeAlert(detail: R.string.localizable.achievementsDataLoadFail() + "\n" + R.string.localizable.disableAchievementsAlert(),
                                 confirmTitle: R.string.localizable.confirmTitle(),
                                 confirmAction: {
                    if PlayViewController.isGaming {
                        UIView.makeAlert(detail: R.string.localizable.toggleAchievementsAlert(),
                                         confirmTitle: R.string.localizable.confirmTitle(),
                                         confirmAction: {
                            self.game.enableAchievements = false
                            NotificationCenter.default.post(name: R.NotificationName.QuitGaming, object: nil)
                        })
                    } else {
                        self.game.enableAchievements = false
                    }
                })
            }
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        if let quitGamingNotification {
            NotificationCenter.default.removeObserver(quitGamingNotification)
        }
    }
    
    private func createLayout() -> UICollectionViewLayout {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.contentInsetsReference = UIDevice.isPhoneDuo ? .none : .safeArea
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { sectionIndex, env in
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                                                 heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1098)), subitems: [item])
            group.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
            
            return section
        }, configuration: configuration)
        return layout
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        if UIDevice.isPhoneDuo {
            updateNavigationViewConstraints()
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
                make.top.equalToSuperview().offset(R.Size.SheetGrabberTopInset)
            }
            make.height.equalTo(R.Size.NavigationHeight)
        }
    }
}

extension RetroAchievementListView: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return cheevosGame == nil ? 0 : 1
    }
    
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withClass: RetroAchievementsListCell.self, for: indexPath)
        cell.setDatas(game: game, retroGame: cheevosGame)
        cell.enableSwitchButton.onChange { [weak self] value in
            guard let self else { return }
            if PlayViewController.isGaming {
                UIView.makeAlert(detail: R.string.localizable.toggleAchievementsAlert(),
                                 confirmTitle: R.string.localizable.confirmTitle(),
                                 enableForceHide: false, cancelAction: {
                    self.collectionView.reloadData()
                }, confirmAction: {
                    self.game.enableAchievements = value
                    NotificationCenter.default.post(name: R.NotificationName.QuitGaming, object: nil)
                })
            } else {
                self.game.enableAchievements = value
            }
        }
        cell.hardcoreSwitchButton.onChange { [weak self] value in
            guard let self else { return }
            if PlayViewController.isGaming {
                //游戏中
                if value {
                    //开启硬核
                    if self.game.enableAchievements {
                        //从软核切换到硬核 需要重置游戏
                        UIView.makeAlert(detail: R.string.localizable.toggleHardcoreAlert(),
                                         confirmTitle: R.string.localizable.confirmTitle(),
                                         enableForceHide: false, cancelAction: {
                            self.collectionView.reloadData()
                        }, confirmAction: {
                            self.game.enableHarcore = value
                            NotificationCenter.default.post(name: R.NotificationName.QuitGaming, object: nil)
                        })
                    } else {
                        //未启用RetroAchievements
                        UIView.makeAlert(detail: R.string.localizable.toggleAchievementsAlert(),
                                         confirmTitle: R.string.localizable.confirmTitle(),
                                         enableForceHide: false, cancelAction: {
                            self.collectionView.reloadData()
                        }, confirmAction: {
                            self.game.enableAchievements = value
                            NotificationCenter.default.post(name: R.NotificationName.QuitGaming, object: nil)
                        })
                    }
                } else {
                    //关闭硬核
                    UIView.makeAlert(detail: R.string.localizable.turnOffHardcoreAlert(),
                                     confirmTitle: R.string.localizable.confirmTitle(),
                                     enableForceHide: false, cancelAction: {
                        self.collectionView.reloadData()
                    } ,confirmAction: {
                        self.game.enableHarcore = false
                        NotificationCenter.default.post(name: R.NotificationName.TurnOffHardcore, object: nil)
                    })
                }
            } else {
                self.game.enableHarcore = value
                if !self.game.enableAchievements, value {
                    self.game.enableAchievements = true
                    self.collectionView.reloadData()
                }
            }
        }
        cell.alwaysShowProgressButton.onChange { [weak self] value in
            guard let self else { return }
            self.game.updateExtra(key: ExtraKey.alwaysShowProgress.rawValue, value: value)
            if !value {
                //关闭了进度常驻 则需要发送通知
                NotificationCenter.default.post(name: R.NotificationName.TurnOffAlwaysShowProgress, object: nil)
            }
        }
        return cell
    }
}

extension RetroAchievementListView: ShowableView {
    static func show(game: Game, didClose: (() -> Void)? = nil) {
        let view = Self.show(parameters: game)
        view?.didClose = didClose
    }
    
    func dataForShow(_ defaultData: ASSheet) -> ASSheet {
        var sheet = defaultData
        sheet.enableBackgroundDecoration = false
        sheet.fullScreenForLandscape = true
        return sheet
    }
    
    func didHide() {
        didClose?()
    }
}
