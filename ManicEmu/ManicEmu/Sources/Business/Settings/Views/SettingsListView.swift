//
//  SettingsListView.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/2/28.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import RealmSwift
#if os(iOS)
import MessageUI
#endif

class SettingsListView: BaseView {
    enum SectionIndex: Int, CaseIterable {
        case top, general, advance, support, others, moreFromManic, bottom
        var title: String {
            switch self {
            case .top, .bottom:
                ""
            case .general:
                R.string.localizable.generalSettingTitle()
            case .advance:
                R.string.localizable.advanceSettingTitle()
            case .support:
                R.string.localizable.supportSettingTitle()
            case .others:
                R.string.localizable.othersSettingTitle()
            case .moreFromManic:
                R.string.localizable.moreFromManic()
            }
        }
    }
    
    private var listPageView: ASListPageView? = nil
    private let topView = SettingsTopView()
    private let bottomView = SettingsBottomView()
    
    private var membershipNotification: Any? = nil
    private var iCloudDriveSyncChangeNotification: Any? = nil
    private var iCloudEnableChangeNotification: Any? = nil
    private var libraryMergeNotification: Any? = nil
    
    var didTapDetailView: ((UIView)->Void)? = nil
    
    private var settingsUpdateToken: NotificationToken? = nil
    private lazy var items: [SectionIndex: [SettingItem]] = {
        var datas = [SectionIndex: [SettingItem]]()
        //Settings that update outside of the settings page will be monitored.
        settingsUpdateToken = Settings.defalut.observe(keyPaths: [\Settings.airPlay]) { [weak self] change in
            guard let self = self else { return }
            switch change {
            case .change(let object, let properties):
                for property in properties {
                    if let itemType = SettingItem.ItemType(rawValue: property.name) {
                        self.reloadCell(for: .init(type: itemType))
                    }
                }
            default:
                break
            }
        }
        
        #if os(tvOS)
        // Apple TV hides haptics, AirPlay, JIT, mail and sharing. Web pages open as QR codes.
        for section in SectionIndex.allCases {
            switch section {
            case .general:
                datas[section] = [.init(type: .appearance),
                                  .init(type: .theme),
                                  .init(type: .quickGame),
                                  .init(type: .autoSaveState),
                                  .init(type: .skin),
                                  .init(type: .coverScraping)]
            case .advance:
                var advance: [SettingItem] = [.init(type: .tvMode), .init(type: .tvDocuments)]
                // Transfer is the host's library. Syncing it would publish that snapshot and pull this Apple TV's cloud library in.
#if !SIDE_LOAD
                if TVStorage.shared.currentMode == .local {
                    advance.append(.init(type: .iCloud))
                }
#endif
                advance.append(contentsOf: [.init(type: .fullScreenWhenConnectController),
                                            .init(type: .bios),
                                            .init(type: .onlinePlay),
                                            .init(type: .rumble),
                                            .init(type: .retro),
                                            .init(type: .shaders),
                                            .init(type: .globalCoreSwitch)])
                datas[section] = advance
            case .support:
                datas[section] = [.init(type: .FAQ)]
            case .others:
                datas[section] = [.init(type: .about),
                                  .init(type: .clearCache),
                                  .init(type: .resetTips),
                                  .init(type: .language),
                                  .init(type: .userAgreement),
                                  .init(type: .privacyPolicy)]
            default:
                datas[section] = []
            }
        }
        return datas
        #else
        for section in SectionIndex.allCases {
            if section == .top || section == .bottom || section == .moreFromManic {
                datas[section] = []
                
            } else if section == .general {
                datas[section] = [.init(type: .appearance),
                                  .init(type: .theme),
                                  .init(type: .quickGame),
                                  .init(type: .autoSaveState),
                                  .init(type: .skin),
                                  .init(type: .coverScraping)]
                
            } else if section == .advance {
#if SIDE_LOAD
                datas[section] = [.init(type: .airPlay),
                                  .init(type: .appleTV),
                                  .init(type: .tvController),
                                  .init(type: .fullScreenWhenConnectController),
                                  .init(type: .bios),
                                  .init(type: .respectSilentMode),
                                  .init(type: .onlinePlay),
                                  .init(type: .rumble),
                                  .init(type: .skinSound),
                                  .init(type: .retro),
                                  .init(type: .triggerPro),
                                  .init(type: .jit),
                                  .init(type: .shaders),
                                  .init(type: .globalCoreSwitch),
                ]
#else
                datas[section] = [.init(type: .airPlay),
                                  .init(type: .iCloud),
                                  .init(type: .appleTV),
                                  .init(type: .tvController),
                                  .init(type: .fullScreenWhenConnectController),
                                  .init(type: .bios),
                                  .init(type: .respectSilentMode),
                                  .init(type: .onlinePlay),
                                  .init(type: .rumble),
                                  .init(type: .skinSound),
                                  .init(type: .retro),
                                  .init(type: .triggerPro),
                                  .init(type: .jit),
                                  .init(type: .shaders),
                                  .init(type: .globalCoreSwitch),
                ]
#endif
            } else if section == .support {
                datas[section] = [.init(type: .FAQ),
                                  .init(type: .feedback),
                                  .init(type: .qq),
                                  .init(type: .discord)]
                
            } else if section == .others {
                datas[section] = [.init(type: .about),
                                  .init(type: .shareApp),
                                  .init(type: .clearCache),
                                  .init(type: .resetTips),
                                  .init(type: .language),
                                  .init(type: .userAgreement),
                                  .init(type: .privacyPolicy),
                                  .init(type: .featuredPartners)]
                
            }
        }
        return datas
        #endif
    }()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        
        topView.membershipView.addTapGesture { [weak self] gesture in
            self?.showMemberShip()
        }
        
        let listView = ASListPageView(getListPage())
        listView.didActionOccurred = { [weak self] action in
            self?.handleAction(action)
        }
        addSubview(listView)
        listView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        listPageView = listView
        
        membershipNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.MembershipChange, object: nil, queue: .main) { [weak self] notification in
            self?.reloadData()
        }
        
        iCloudDriveSyncChangeNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.iCloudDriveSyncChange, object: nil, queue: .main) { [weak self] _ in
            self?.reloadCell(for: .init(type: .iCloud))
        }
        
        iCloudEnableChangeNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.iCloudEnableChange, object: nil, queue: .main) { [weak self] _ in
            self?.reloadCell(for: .init(type: .iCloud))
        }
        
        #if os(tvOS)
        // The list is built once. A later host snapshot updates the live Realm object, so rebuild the rows.
        libraryMergeNotification = NotificationCenter.default.addObserver(forName: ManicTransferProtocol.libraryDidMerge, object: nil, queue: .main) { [weak self] _ in
            self?.reloadData()
        }
        #endif
    }
    
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        if let membershipNotification {
            NotificationCenter.default.removeObserver(membershipNotification)
        }
        if let iCloudDriveSyncChangeNotification {
            NotificationCenter.default.removeObserver(iCloudDriveSyncChangeNotification)
        }
        if let iCloudEnableChangeNotification {
            NotificationCenter.default.removeObserver(iCloudEnableChangeNotification)
        }
        if let libraryMergeNotification {
            NotificationCenter.default.removeObserver(libraryMergeNotification)
        }
    }
    
    private func getNavigation() -> ASListPage.Navigation? {
        if UIDevice.isTV {
            return nil
        }
        if (UIDevice.isPhone && !UIDevice.isPhoneDuoInnerFullScreen), preferredLayoutStyle == .landscape {
            return nil
        }
        var navigationText = ASText.extraLargeText(R.string.localizable.tabbarTitleSettings())
        navigationText.attributes?.alignment = .center
        let navigation = ASListPage.Navigation(title: navigationText,
                                               enableClose: false)
        return navigation
    }
    
    private func getListPage() -> ASListPage {
        var sections = [ASListPage.Section]()
        for sectionIndex in items.keys.sorted(by: { $0.rawValue < $1.rawValue } ) {
            let settingItems = items[sectionIndex]!
            switch sectionIndex {
            case .top:
                sections.append(ASListPage.Section(cells: [.custom(topView)],
                                                   decoration: .init(enable: false),
                                                   itemLayout: .fixedHeight(((UIDevice.isPhone && !UIDevice.isPhoneDuoInnerFullScreen) && preferredLayoutStyle == .landscape) ? sizeScaled(165.0) : sizeScaled(301.0))))
                
            case .general, .advance, .support, .others:
                if settingItems.isEmpty {
                    // Keep the slot so section indexes still match SectionIndex.
                    sections.append(ASListPage.Section(cells: [], decoration: .init(enable: false)))
                    continue
                }
                var header: ASListPage.Supplementary? = nil
                if !sectionIndex.title.isEmpty {
                    header = .defaultHeader(title: sectionIndex.title)
                }
                let section = ASListPage.Section(cells: settingItems.map({ $0.cellData }), header: header)
                sections.append(section)
                
            case .moreFromManic:
                #if os(tvOS)
                sections.append(ASListPage.Section(cells: [], decoration: .init(enable: false)))
                #else
                let promo = SettingsBitBopPromoView()
                sections.append(ASListPage.Section(cells: [.custom(promo)],
                                                   header: .defaultHeader(title: sectionIndex.title),
                                                   decoration: .init(enable: false),
                                                   itemLayout: .fixedHeight(100)))
                #endif
                
            case .bottom:
                var cellHeight = sizeScaled(479.0)
#if SIDE_LOAD
                cellHeight += sizeScaled(76)
#endif
                sections.append(ASListPage.Section(cells: [ASListPage.Cell.custom(bottomView)],
                                                   decoration: .init(enable: false),
                                                   itemLayout: .fixedHeight(cellHeight)))
                
            }
        }
        
        let listBottomInset = R.Size.ContentSpaceLarge + R.Size.HomeTabBarSize.height + R.Size.ContentSpaceLarge
        let pageTopInset: CGFloat
        pageTopInset = (UIDevice.isPhone && !UIDevice.isPhoneDuoInnerFullScreen) && preferredLayoutStyle == .landscape ? 0 : R.Size.ContentInsetTop(window: hostingWindow)
        return ASListPage(navigation: getNavigation(),
                          sections: sections,
                          backgroundColor: .clear,
                          listInsets: .insets(bottom: listBottomInset),
                          pageInsets: .insets(top: pageTopInset))
    }
    
    private func showMemberShip(featuresType: FeaturesType = .advance) {
#if !SIDE_LOAD
        topViewController(in: hostingWindowScene)?.present(PurchaseViewController(featuresType: featuresType), animated: true)
#endif
    }
    
    @discardableResult
    private func upateSwitchSettings(extraValue: Any?,
                                     cellData: ASListPage.Cell,
                                     indexPath: IndexPath,
                                     settingsUpdation: ((Bool) -> Void)? = nil) -> Bool? {
        if let value = extraValue as? Bool {
            Settings.change { _ in
                settingsUpdation?(value)
            }
            listPageView?.updateCellData(cellData.updateNormalSwitch(state: value ? .on : .off), indexPath: indexPath, reloadView: false)
            return value
        }
        return nil
    }
    
    private func reloadData() {
        listPageView?.updatePage(getListPage())
    }
    
    func refreshCacheSize() {
        CacheManager.measure { [weak self] size in
            self?.updateCacheSize(size)
        }
    }

    private func updateCacheSize(_ size: String?) {
        guard let row = items[.others]?.firstIndex(where: { $0.type == .clearCache }) else { return }
        let item = SettingItem(type: .clearCache, cacheSize: size)
        items[.others]?[row] = item
        reloadCell(for: item)
    }

    private func reloadCell(for item: SettingItem) {
        var section: SectionIndex? = nil
        var row: Int? = nil
        for (sectionIndex, items) in items {
            if let itemIndex = items.firstIndex(where: { $0.type == item.type }) {
                section = sectionIndex
                row = itemIndex
                break
            }
        }
        
        if let section, let row {
            listPageView?.updateCellData(item.cellData, indexPath: IndexPath(row: row, section: section.rawValue))
        }
    }
    
    private func handleAction(_ action: ASListPage.Action) {
        switch action {
        case .normalItem(let indexPath, let cellData, let subActions):
            if let sectionIndex = SectionIndex(rawValue: indexPath.section) {
                switch sectionIndex {
                case .top:
                    break
                    
                case .general, .advance, .support, .others:
                    if let item = items[sectionIndex]?[indexPath.row] {
                        guard let _ = hostingWindow else { return }
                        switch item.type {
                        case .retro:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(RetroAchievementsLaunchView(loginedAction: .jumpProfile, showClose: false))
                            } else {
                                RetroAchievementsLaunchView.show(loginedAction: .jumpProfile)
                            }
                            
                        case .onlinePlay:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(OnlinePlaySettingView(showClose: false))
                            } else {
                                OnlinePlaySettingView.show()
                            }
                            
                        case .bios:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(BIOSSelectionView(showClose: false))
                            } else {
                                BIOSSelectionView.show()
                            }
                            
                        case .theme:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(ThemeSettingView(showClose: false))
                            } else {
                                ThemeSettingView.show()
                            }
                            
                        case .FAQ:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(ASWebView(url: R.URLs.FAQ, showClose: false))
                            } else {
                                ASWebView.show(url: R.URLs.FAQ)
                            }
                            
                        case .feedback:
#if !os(tvOS)
                            if MFMailComposeViewController.canSendMail() {
                                let mailController = MFMailComposeViewController()
                                mailController.setToRecipients([R.Strings.SupportEmail])
                                mailController.mailComposeDelegate = self
                                topApplicationViewController()?.present(mailController, animated: true)
                            } else {
                                UIView.makeToast(message: R.string.localizable.noEmailSetting())
                            }
#endif
                            
                        case .shareApp:
#if !os(tvOS)
                            ShareManager.shareApp(senderForIpad: UIDevice.isPad ? self : nil, in: hostingWindowScene)
#endif
                            break
                            
                        case .qq:
                            UIApplication.shared.open(R.URLs.JoinQQ)
                            
                        case .discord:
                            UIApplication.shared.open(R.URLs.JoinDiscord)
                            
                        case .clearCache:
                            UIView.makeLoading()
                            CacheManager.clear { [weak self] remaining, failed in
                                self?.updateCacheSize(remaining)
                                UIView.hideLoading()
                                if failed {
                                    UIView.makeToast(message: R.string.localizable.clearCacheFailed())
                                }
                            }
                            
                        case .resetTips:
                            R.DefaultKey.TipsDefaultKeys.forEach({
                                UserDefaults.standard.set(false, forKey: $0)
                            })
                            UIView.makeToast(message: R.string.localizable.resetTipsSuccess())
                            
                        case .language:
                            if let settingsUrl = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(settingsUrl)
                            }
                            
                        case .userAgreement:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(ASWebView(url: R.URLs.TermsOfUse, showClose: false))
                            } else {
                                ASWebView.show(url: R.URLs.TermsOfUse)
                            }
                            
                        case .privacyPolicy:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(ASWebView(url: R.URLs.PrivacyPolicy, showClose: false))
                            } else {
                                ASWebView.show(url: R.URLs.PrivacyPolicy)
                            }
                            
                        case .about:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(ASWebView(url: R.URLs.AboutUS, showClose: false))
                            } else {
                                ASWebView.show(url: R.URLs.AboutUS)
                            }
                            
                        case .triggerPro:
#if !os(tvOS)
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(TriggerProManageView(showClose: false))
                            } else {
                                TriggerProManageView.show()
                            }
#endif
                            
                        case .skin:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(SkinSettingsView(showClose: false))
                            } else {
                                SkinSettingsView.show()
                            }
                            
                        case .iCloud:
#if !SIDE_LOAD
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(ICloudSettingView(showClose: false))
                            } else {
                                ICloudSettingView.show()
                            }
#endif
                            
                        case .jit:
#if !os(tvOS)
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(JITSettingView(showClose: false))
                            } else {
                                JITSettingView.show()
                            }
#endif
                            break
                        
                        case .tvMode:
                            #if os(tvOS)
                            TVSceneDelegate.requestModeSwitch()
                            #endif
                            break
                            
                        case .tvDocuments:
                            #if os(tvOS)
                            TVDocumentsManager.present()
                            #endif
                            break
                            
                        case .tvController:
                            #if !os(tvOS)
                            TVControllerViewController.show(in: self.hostingWindowScene)
                            #endif
                        case .appleTV:
                            #if !os(tvOS)
                            TVHostView.show()
                            #endif
                            break
                            
                        case .shaders:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(ShaderListView(initType: .normal, showClose: false))
                            } else {
                                ShaderListView.show(initType: .normal)
                            }
                            
                        case .featuredPartners:
                            let partners: [(name: String, icon: ASIcon, detail: String, url: URL)] = [
                                ("PlayCase", .image(R.image.partner_playcase(), color: .label),
                                 R.string.localizable.playCasePartnerDetail(), R.URLs.PlayCasePromo),
                                ("MeloCafe", .image(R.image.partner_melocafe()),
                                 R.string.localizable.meloCafePartnerDetail(), R.URLs.MeloCafeWebsite),
                                ("ARMSX2", .image(R.image.partner_armsx2(), cornerStyle: .radius(R.Size.CornerRadiusTiny)),
                                 R.string.localizable.armsx2PartnerDetail(), R.URLs.ARMSX2Website),
                                ("PokeDaisy", .image(R.image.partner_pokedaisy(), cornerStyle: .radius(R.Size.CornerRadiusTiny)),
                                 R.string.localizable.pokeDaisyPartnerDetail(), R.URLs.PokeDaisyWebsite)
                            ]
                            let cells = partners.map { partner in
                                ASListPage.Cell.normal([
                                    .icon(partner.icon, iconSize: .fixSize(CGSize(R.Size.ButtonSmall))),
                                    .title(.largeText(partner.name)),
                                    .detail(.smallText(partner.detail, numberOfLines: 0)),
                                    .chevron(.init())
                                ])
                            }
                            ChevronSheetView.show(icon: item.icon, title: item.title, cellOptions: cells) { index in
                                guard let index, partners.indices.contains(index) else { return }
                                UIApplication.shared.open(partners[index].url)
                            }
                            
                        case .globalCoreSwitch:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                didTapDetailView?(GlobalCoreSwitchView(showClose: false))
                            } else {
                                GlobalCoreSwitchView.show()
                            }
                            
                        case .quickGame:
                            upateSwitchSettings(extraValue: subActions?.extraValue, cellData: cellData, indexPath: indexPath) {
                                Settings.defalut.quickGame = $0
                            }
                            
                        case .airPlay:
                            if let extraValue = subActions?.extraValue {
                                upateSwitchSettings(extraValue: extraValue, cellData: cellData, indexPath: indexPath) {
                                    Settings.defalut.airPlay = $0
                                }
                            } else {
                                showMemberShip(featuresType: .airplay)
                            }
                            
                        case .fullScreenWhenConnectController:
                            upateSwitchSettings(extraValue: subActions?.extraValue, cellData: cellData, indexPath: indexPath) {
                                Settings.defalut.fullScreenWhenConnectController = $0
                            }
                            
                        case .autoSaveState:
                            upateSwitchSettings(extraValue: subActions?.extraValue, cellData: cellData, indexPath: indexPath) {
                                Settings.defalut.autoSaveState = $0
                            }
                            
                        case .respectSilentMode:
                            upateSwitchSettings(extraValue: subActions?.extraValue, cellData: cellData, indexPath: indexPath) {
                                Settings.defalut.respectSilentMode = $0
                            }
                            
                        case .rumble:
                            let value = upateSwitchSettings(extraValue: subActions?.extraValue, cellData: cellData, indexPath: indexPath)
                            Settings.defalut.updateExtra(key: ExtraKey.rumble.rawValue, value: value)
                            
                        case .appearance:
                            if let index = subActions?.extraValue as? Int {
                                Settings.appearance = Settings.Appearance(rawValue: index) ?? .dark
                                listPageView?.updateCellData(cellData.updateNormalSegment(index: index), indexPath: indexPath)
                            }
                            
                        case .skinSound:
                            let value = upateSwitchSettings(extraValue: subActions?.extraValue, cellData: cellData, indexPath: indexPath)
                            Settings.defalut.updateExtra(key: ExtraKey.skinSoundEffects.rawValue, value: value)
                            
                        case .coverScraping:
                            if isWindowHasEnoughSpaceforIpadMultiColumnLayout {
                                let realm = Database.realm
                                let games = realm.objects(Game.self).where({ !$0.isDeleted })
                                if games.count > 0 {
                                    didTapDetailView?(GameCoverScrapingView(games: Array(games),
                                                                            showClose: false))
                                } else {
                                    UIView.makeToast(message: R.string.localizable.transferPakNoGames())
                                }
                            } else {
                                GameCoverScrapingView.show()
                            }
                            
                        default:
                            break
                        }
                    }
                    
                case .moreFromManic, .bottom:
                    break
                }
            }
        default:
            break
        }
    }
}

extension SettingsListView: ViewTransition {
    func viewAlongsideTransition() {
        if UIDevice.isPhone {
            topView.removeFromSuperview()
            topView.updateViewsConstraints()
            reloadData()
        }
    }
}

#if !os(tvOS)
extension SettingsListView: MFMailComposeViewControllerDelegate {
    func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: (any Error)?) {
        switch result {
        case .sent:
            UIView.makeToast(message: R.string.localizable.sendEmailSuccess())
            controller.dismiss(animated: true)
        case .failed:
            var errorMsg = ""
            if let error = error {
                errorMsg += "\n" + error.localizedDescription
            }
            UIView.makeToast(message: R.string.localizable.sendEmailFailed(errorMsg))
        default:
            controller.dismiss(animated: true)
        }
        
    }
}
#endif

/// Settings promo for BitBop. Layout follows the Settings-BitBop card: 100pt, 20pt corners, logo on the right.
private final class SettingsBitBopPromoView: BaseView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = R.Size.CornerRadiusLarge
        clipsToBounds = true
        isFocusable = true
        focusEffectStyle = .roundCorner
        
        let backgroundView = UIImageView(image: R.image.bitbop_bg())
        backgroundView.contentMode = .scaleAspectFill
        addSubview(backgroundView)
        backgroundView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        
        let logoView = UIImageView(image: R.image.bitbop_logo())
        logoView.contentMode = .scaleAspectFill
        logoView.layer.cornerRadius = R.Size.CornerRadiusMedium
        logoView.clipsToBounds = true
        addSubview(logoView)
        logoView.snp.makeConstraints { make in
            make.trailing.equalToSuperview().inset(12)
            make.centerY.equalToSuperview()
            make.size.equalTo(60)
        }
        
        let titleLabel = UILabel()
        titleLabel.text = R.string.localizable.bitBopPromoTitle()
        titleLabel.font = R.Font.Body(emphasis: true)
        titleLabel.textColor = R.Color.LabelPrimary
        titleLabel.numberOfLines = 1
        addSubview(titleLabel)
        titleLabel.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(12)
            make.trailing.equalTo(logoView.snp.leading).offset(-12)
            make.top.equalToSuperview().offset(11)
        }
        
        let detailLabel = UILabel()
        detailLabel.text = R.string.localizable.bitBopPromoDetail()
        detailLabel.font = R.Font.Caption()
        detailLabel.textColor = R.Color.LabelSecondary
        detailLabel.numberOfLines = 2
        addSubview(detailLabel)
        detailLabel.snp.makeConstraints { make in
            make.leading.trailing.equalTo(titleLabel)
            make.top.equalToSuperview().offset(31)
        }
        
        let tryNowLabel = UILabel()
        tryNowLabel.text = R.string.localizable.bitBopTryNow()
        tryNowLabel.font = R.Font.Caption()
        tryNowLabel.textColor = R.Color.BitBop
        let tryNowView = UIView()
        tryNowView.isUserInteractionEnabled = false
        tryNowView.backgroundColor = R.Color.BitBop.withAlphaComponent(0.1)
        tryNowView.layer.cornerRadius = 12
        tryNowView.addSubview(tryNowLabel)
        tryNowLabel.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(10)
            make.centerY.equalToSuperview()
        }
        addSubview(tryNowView)
        tryNowView.snp.makeConstraints { make in
            make.leading.equalTo(titleLabel)
            make.top.equalToSuperview().offset(65)
            make.height.equalTo(24)
        }
        
        let button = UIButton(type: .custom)
        button.accessibilityLabel = R.string.localizable.bitBopPromoTitle()
        button.addAction(UIAction { _ in
            UIDevice.generateHaptic()
            BitBopKit.openBitBop()
        }, for: .primaryActionTriggered)
        addSubview(button)
        button.snp.makeConstraints { $0.edges.equalToSuperview() }
    }
    
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
extension SettingsListView {
    func debugSettingID(_ page: ASListPageView, _ path: IndexPath) -> String? {
        guard page === listPageView, let section = SectionIndex(rawValue: path.section),
              let rows = items[section], rows.indices.contains(path.item) else { return nil }
        return "settings." + rows[path.item].type.rawValue
    }
}
#endif
