//
//  iCloudSettingView.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/11/15.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import RealmSwift

#if !SIDE_LOAD
class ICloudSettingView: BaseView {
    
    private enum MainRow {
        case master
        case progress
        case platform
        case games
        case romWiFiOnly
        case romSizeLimit
        case repair
        case cloudFiles
        case driveCleanup
    }
    
    private enum SectionKind {
        case master
        case progress
        case cloudFiles
        case romSettings
        case repair
        case driveCleanup
    }
    
    private let showClose: Bool
    private var iCloudDriveSyncChangeNotification: Any?
    /// Sections in display order, rebuilt with every page so taps map to the right row.
    private var sectionKinds: [SectionKind] = []
    /// Bytes left in the legacy iCloud Drive `Documents`; nil until measured.
    private static var cachedLegacyDriveSize: Int64?
    private var legacyDriveSizeWorkItem: DispatchWorkItem?
    
    private lazy var listPageView: ASListPageView = {
        let view = ASListPageView(getListPage())
        view.didActionOccurred = { [weak self] action in
            self?.handleAction(action)
        }
        return view
    }()
    
    deinit {
        legacyDriveSizeWorkItem?.cancel()
        if let iCloudDriveSyncChangeNotification {
            NotificationCenter.default.removeObserver(iCloudDriveSyncChangeNotification)
        }
    }
    
    required init?(parameters: Any...) {
        self.showClose = parameters.compactMap({ $0 as? Bool }).first ?? true
        super.init(frame: .zero)
        addSubview(listPageView)
        listPageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        iCloudDriveSyncChangeNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.iCloudDriveSyncChange, object: nil, queue: .main) { [weak self] notification in
            self?.handleProgressNotification(notification)
        }
        refreshLegacyDriveSize()
    }
    
    convenience init(showClose: Bool = true) {
        self.init(parameters: showClose)!
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func reloadList() {
        listPageView.updatePage(getListPage())
    }
    
    private var isSyncEnabled: Bool {
        Settings.defalut.iCloudSyncEnable && PurchaseManager.isMember
    }
    
    private func getListPage() -> ASListPage {
        var navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.iCloudTitle(),
                                                                 titleIcon: .symbolImage(R.image.icloudsync_iconSymbols()))
        navigation.enableClose = showClose
        
        var kinds: [SectionKind] = [.master]
        var sections: [ASListPage.Section] = [
            ASListPage.Section(cells: [masterCell()],
                               header: .texts([.smallText(R.string.localizable.iCloudLegacyIncompatibleWarning(),
                                                          color: R.Color.Yellow,
                                                          numberOfLines: 0)], pin: false),
                               footer: .texts([.smallText(R.string.localizable.iCloudDesc(), numberOfLines: 0)], pin: false))
        ]
        if isSyncEnabled {
            var progressSection = ASListPage.Section(cells: [progressCell(FilesSyncManager.shared.progress)])
            progressSection.itemLayout = .fixedHeight(R.Size.ItemHeightExtraLarge)
            sections.append(progressSection)
            kinds.append(.progress)
            sections.append(ASListPage.Section(cells: [
                .iconTitleDetailChevronCell(icon: .symbolImage(R.image.folder_iconSymbols()),
                                            title: R.string.localizable.iCloudFileManager())
            ]))
            kinds.append(.cloudFiles)
            kinds.append(.romSettings)
            sections.append(ASListPage.Section(cells: [
                .iconTitleDetailChevronCell(icon: .symbolImage(R.image.category_iconSymbols()),
                                            title: R.string.localizable.iCloudROMPlatformConfig()),
                .iconTitleDetailChevronCell(icon: .symbolImage(R.image.games_iconSymbols()),
                                            title: R.string.localizable.iCloudROMGameConfig()),
                romWiFiOnlyCell(),
                romSizeLimitCell()
            ], header: .defaultHeader(title: R.string.localizable.iCloudROMSyncSetting()),
               footer: .texts([.smallText(R.string.localizable.iCloudROMSyncDesc(), numberOfLines: 0),
                               .smallText(R.string.localizable.iCloudROMTransferLimitDesc(), numberOfLines: 0)], pin: false)))
            sections.append(ASListPage.Section(cells: [
                .iconTitleDetailChevronCell(icon: .symbolImage(R.image.refresh_iconSymbols()),
                                            title: R.string.localizable.iCloudRepairSync())
            ], footer: .texts([.smallText(R.string.localizable.iCloudRepairSyncDesc(), numberOfLines: 0)], pin: false)))
            kinds.append(.repair)
        }
        #if !os(tvOS)
        // Shown while old-version data is still in iCloud Drive, even after a delete if an
        // older device has uploaded files again.
        if let size = Self.cachedLegacyDriveSize, size > 0 {
            let sizeText = FileType.humanReadableFileSize(UInt64(size)) ?? ""
            sections.append(ASListPage.Section(cells: [
                .iconTitleDetailChevronCell(icon: .symbolImage(R.image.delete_iconSymbols(), colors: [R.Color.Red]),
                                            title: R.string.localizable.iCloudDriveCleanupTitle(),
                                            titleColor: R.Color.Red,
                                            chevronTitle: sizeText)
            ], footer: .texts([.smallText(R.string.localizable.iCloudDriveCleanupDesc(sizeText), numberOfLines: 0)], pin: false)))
            kinds.append(.driveCleanup)
        }
        #endif
        sectionKinds = kinds
        
        return ASListPage(navigation: navigation,
                          sections: sections,
                          backgroundColor: .clear,
                          listInsets: .insets(bottom: R.Size.ContentInsetBottomForSettingPage(showAsDetail: ((UIDevice.isPad || UIDevice.isTV) && !showClose) || UIDevice.isPhoneDuoInnerFullScreen)),
                          pageInsets: .insets(top: showClose ? R.Size.SheetGrabberTopInset : R.Size.ContentInsetTop(window: hostingWindow)))
    }
    
    private func masterCell() -> ASListPage.Cell {
        let enabled = Settings.defalut.iCloudSyncEnable
        let state: ASSwitch.State
        if !PurchaseManager.isMember {
            state = .disabled
        } else {
            state = enabled ? .on : .off
        }
        let detail = !(enabled && PurchaseManager.isMember) ? R.string.localizable.iCloudNotEnable() : nil
        return .iconTitleDetailSwitchCell(icon: .symbolImage(R.image.icloudsync_iconSymbols()),
                                          title: R.string.localizable.iCloudTitle(),
                                          detail: detail,
                                          state: state,
                                          enablePressEffect: false)
    }
    
    private func romWiFiOnlyCell() -> ASListPage.Cell {
        .iconTitleDetailSwitchCell(icon: .symbolImage(R.image.online_iconSymbols()),
                                   title: R.string.localizable.iCloudROMWiFiOnly(),
                                   state: FilesSyncPolicy.isROMWiFiOnly ? .on : .off,
                                   enablePressEffect: false)
    }
    
    private func romSizeLimitCell() -> ASListPage.Cell {
        .iconTitleDetailChevronCell(icon: .symbolImage(R.image.disc_iconSymbols()),
                                    title: R.string.localizable.iCloudROMSizeLimit(),
                                    chevronTitle: Self.romSizeLimitTitle(FilesSyncPolicy.romSizeLimit))
    }
    
    /// Units read the same in every locale, so only the unlimited case is localized.
    private static func romSizeLimitTitle(_ bytes: Int64) -> String {
        guard bytes > 0 else { return R.string.localizable.iCloudROMSizeLimitUnlimited() }
        let gigabyte: Int64 = 1024 * 1024 * 1024
        if bytes % gigabyte == 0 {
            return "\(bytes / gigabyte) GB"
        }
        return "\(bytes / (1024 * 1024)) MB"
    }
    
    private func showROMSizeLimitConfig() {
        let options = FilesSyncPolicy.romSizeLimitOptions
        let current = FilesSyncPolicy.romSizeLimit
        let cells: [[ASListPage.Cell]] = options.map { limit in
            [.iconTitleDetailRadioCell(title: Self.romSizeLimitTitle(limit),
                                       isSelected: limit == current)]
        }
        let sheetStyle: ASSheet.Style = .simpleList(icon: .symbolImage(R.image.disc_iconSymbols()),
                                                    title: R.string.localizable.iCloudROMSizeLimit(),
                                                    detail: .smallText(R.string.localizable.iCloudROMSizeLimitDesc(), numberOfLines: 0),
                                                    options: cells)
        ASSheetView.show(.init(style: sheetStyle), action: { [weak self] action, _ in
            guard let index = action.listPageValue?.normalItemValue?.indexPath.section,
                  index < options.count else {
                return .dismiss()
            }
            let limit = options[index]
            return .dismiss(completion: {
                guard limit != FilesSyncPolicy.romSizeLimit else { return }
                FilesSyncPolicy.setROMSizeLimit(limit)
                self?.reloadList()
                // A larger ceiling can release ROMs that were previously held back.
                FilesSyncManager.shared.handleROMTransferLimitsChange()
            })
        })
    }
    
    /// Measures the legacy Drive `Documents` off the main thread. The container lookup can block.
    private func refreshLegacyDriveSize() {
        #if !os(tvOS)
        legacyDriveSizeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            let size = FilesSyncLegacyDrive.documentsSize()
            DispatchQueue.main.async {
                guard let self, Self.cachedLegacyDriveSize != size else { return }
                Self.cachedLegacyDriveSize = size
                self.reloadList()
            }
        }
        legacyDriveSizeWorkItem = work
        DispatchQueue.global(qos: .utility).async(execute: work)
        #endif
    }
    
    private func progressCell(_ progress: FilesSyncProgress) -> ASListPage.Cell {
        let title: String
        if let reason = progress.blockedReason {
            switch reason {
            case .quotaExceeded:
                title = R.string.localizable.iCloudSyncQuotaExceeded()
            case .network:
                title = R.string.localizable.iCloudSyncWaitingNetwork()
            case .account:
                title = R.string.localizable.iCloudSyncAccountUnavailable()
            case .zoneDeleted:
                title = R.string.localizable.iCloudSyncZoneDeletedTitle()
            }
        } else if progress.needsAppUpdate, !progress.isBusy {
            title = R.string.localizable.iCloudSyncNeedsAppUpdate()
        } else {
            switch progress.phase {
            case .idle:
                title = R.string.localizable.iCloudSynced()
            case .paused:
                title = R.string.localizable.iCloudSyncPaused()
            case .unavailable:
                title = R.string.localizable.iCloudNotEnable()
            case .scanning, .syncing:
                if let name = progress.currentFileName?.components(separatedBy: "/").last, !name.isEmpty {
                    title = R.string.localizable.iCloudSyncing() + " · " + name
                } else {
                    title = R.string.localizable.iCloudSyncing()
                }
            }
        }
        return .iconTitleProgressCell(icon: .symbolImage(R.image.icloudsync_iconSymbols()),
                                      title: title,
                                      progress: .init(value: progress.fraction,
                                                      interaction: .disabled(.small)))
    }
    
    private func handleProgressNotification(_ notification: Notification) {
        guard isSyncEnabled else { return }
        let progress = (notification.object as? FilesSyncProgress) ?? FilesSyncManager.shared.progress
        guard let section = sectionKinds.firstIndex(of: .progress), section < listPageView.sections.count else {
            reloadList()
            return
        }
        listPageView.updateCellData(progressCell(progress), indexPath: IndexPath(row: 0, section: section))
    }
    
    private func row(at indexPath: IndexPath) -> MainRow? {
        guard indexPath.section < sectionKinds.count else { return nil }
        switch sectionKinds[indexPath.section] {
        case .master:
            return .master
        case .progress:
            return .progress
        case .cloudFiles:
            return .cloudFiles
        case .romSettings:
            switch indexPath.row {
            case 0: return .platform
            case 1: return .games
            case 2: return .romWiFiOnly
            case 3: return .romSizeLimit
            default: return nil
            }
        case .repair:
            return .repair
        case .driveCleanup:
            return .driveCleanup
        }
    }
    
    private func handleAction(_ action: ASListPage.Action) {
        if action.navigationValue?.isTapClose == true {
            hide()
            return
        }
        guard let value = action.normalItemValue, let row = row(at: value.indexPath) else { return }
        switch row {
        case .master:
            if value.subActions?.extraValue == nil {
                topViewController(in: hostingWindowScene)?.present(PurchaseViewController(featuresType: .iCloud), animated: true)
                return
            }
            guard let isOn = value.subActions?.extraValue as? Bool else { return }
            if isOn {
                UIView.makeAlert(title: R.string.localizable.iCloudTipsTitle(),
                                 detail: R.string.localizable.iCloudTipsDetail(),
                                 confirmTitle: R.string.localizable.iCloudConfirm(),
                                 cancelAction: { [weak self] in
                    self?.listPageView.updateCellData(value.cellData.updateNormalSwitch(state: .off), indexPath: value.indexPath)
                }, confirmAction: { [weak self] in
                    Settings.defalut.iCloudSyncEnable = true
                    if let iCloudServiceEnable = SyncManager.shared.iCloudServiceEnable, !iCloudServiceEnable {
                        UIView.makeAlert(title: R.string.localizable.iCloudDisableTitle(),
                                         detail: R.string.localizable.iCloudDisableDetail(),
                                         cancelTitle: R.string.localizable.confirmTitle())
                    }
                    self?.reloadList()
                }, tapBackgroundAction: { [weak self] in
                    self?.listPageView.updateCellData(value.cellData.updateNormalSwitch(state: .off), indexPath: value.indexPath)
                })
            } else {
                Settings.defalut.iCloudSyncEnable = false
                reloadList()
            }
        case .progress:
            if FilesSyncManager.shared.progress.blockedReason == .zoneDeleted {
                FilesSyncManager.shared.presentZoneDeletedPrompt()
            }
        case .cloudFiles:
            showCloudFiles()
        case .platform:
            showPlatformConfig()
        case .games:
            showGameConfig()
        case .romWiFiOnly:
            guard let isOn = value.subActions?.extraValue as? Bool else { return }
            FilesSyncPolicy.setROMWiFiOnly(isOn)
            listPageView.updateCellData(value.cellData.updateNormalSwitch(state: isOn ? .on : .off),
                                        indexPath: value.indexPath)
            // Leaving Wi-Fi-only can release ROMs that were held back on cellular.
            FilesSyncManager.shared.handleROMTransferLimitsChange()
        case .romSizeLimit:
            showROMSizeLimitConfig()
        case .repair:
            repairSync()
        case .driveCleanup:
            confirmDeleteLegacyDrive()
        }
    }
    
    /// Opens the CloudKit mirror as a directory tree. Tombstones are records, not files.
    private func showCloudFiles() {
        let files = FilesSyncCloudMirror.entries.values.compactMap { entry -> FileBrowserView.ReadOnlyFile? in
            guard entry.state == .present else { return nil }
            let modifiedAt = entry.mtime > 0 ? Date(timeIntervalSince1970: entry.mtime) : nil
            return FileBrowserView.ReadOnlyFile(relativePath: entry.path, size: entry.size, modifiedAt: modifiedAt)
        }
        FileBrowserView.showReadOnly(files: files, navigationTitle: R.string.localizable.iCloudFileManager())
    }
    
    private func confirmDeleteLegacyDrive() {
        var detail = R.string.localizable.iCloudDriveCleanupConfirmDetail()
        let pending = FilesSyncManager.shared.legacyPendingCount
        if pending > 0 {
            detail += "\n\n" + R.string.localizable.iCloudDriveCleanupPendingWarning(pending)
        }
        UIView.makeAlert(title: R.string.localizable.iCloudDriveCleanupConfirmTitle(),
                         detail: detail,
                         confirmTitle: R.string.localizable.iCloudDriveCleanupConfirm(),
                         confirmTitleColor: R.Color.Red,
                         confirmAction: { [weak self] in
            UIView.makeLoading()
            FilesSyncManager.shared.deleteLegacyDrive { error in
                UIView.hideLoading {
                    UIView.makeToast(message: error == nil
                                     ? R.string.localizable.iCloudDriveCleanupDone()
                                     : R.string.localizable.iCloudDriveCleanupFailed())
                }
                guard error == nil else { return }
                Self.cachedLegacyDriveSize = 0
                self?.reloadList()
            }
        })
    }
    
    private func showPlatformConfig() {
        let gameTypes = FilesSyncPolicy.configurableROMGameTypes()
        guard gameTypes.count > 0 else { return }
        
        let cells: [[ASListPage.Cell]] = gameTypes.map { gameType in
            switch gameType.display {
            case .title(let title):
                return [.iconTitleDetailSwitchCell(title: title,
                                                   state: FilesSyncPolicy.isPlatformROMSyncEnabled(gameType) ? .on : .off,
                                                   enablePressEffect: false)]
            case .icon(let icon, let iconSize):
                return [.iconTitleDetailSwitchCell(icon: icon,
                                                   iconSize: iconSize,
                                                   state: FilesSyncPolicy.isPlatformROMSyncEnabled(gameType) ? .on : .off,
                                                   enablePressEffect: false)]
            }
        }
        
        var sheetStyle: ASSheet.Style = .simpleList(icon: .symbolImage(R.image.category_iconSymbols()),
                                                    title: R.string.localizable.iCloudROMPlatformConfig(),
                                                    detail: .smallText(R.string.localizable.iCloudROMSyncDesc(), numberOfLines: 0),
                                                    options: cells)
        
        ASSheetView.show(.init(style: sheetStyle), action: { action, updation in
            guard let normalItemValue = action.listPageValue?.normalItemValue else {
                return .dismiss()
            }
            guard let isOn = normalItemValue.subActions?.extraValue as? Bool else {
                return .none
            }
            let index = normalItemValue.indexPath.section
            guard index < gameTypes.count else { return .dismiss() }
            let gameType = gameTypes[index]
            Self.applyPlatformROMSync(gameType: gameType, enabled: isOn)
            if case let .simpleList(icon, title, detail, options, cancelEnable) = sheetStyle {
                var next = options
                next[index][0] = normalItemValue.cellData.updateNormalSwitch(state: isOn ? .on : .off)
                sheetStyle = .simpleList(icon: icon, title: title, detail: detail, options: next, cancelEnable: cancelEnable)
                updation?(sheetStyle)
            }
            return .none
        })
    }
    
    private func showGameConfig() {
        let realm = Database.realm
        let games = realm.objects(Game.self).where({ !$0.isDeleted && $0.gameType != .symbian })
        let configurable = Set(FilesSyncPolicy.configurableROMGameTypes())
        guard games.contains(where: { configurable.contains($0.gameType) }) else {
            UIView.makeToast(message: R.string.localizable.transferPakNoGames())
            return
        }
        
        var datas = [[Game]]()
        var sections = [ASListPage.Section]()
        let groupGames = Dictionary(grouping: Array(games), by: { $0.gameType })
        System.allGameTypes.forEach { sortGameType in
            guard configurable.contains(sortGameType), let games = groupGames[sortGameType] else { return }
            datas.append(games)
            let cells = games.map { game in
                ASListPage.Cell.iconTitleDetailSwitchCell(icon: game.gameCoverIcon,
                                                          iconSize: .fixSize(CGSize(R.Size.ButtonMedium)),
                                                          title: game.displayName,
                                                          detail: game.fileName,
                                                          state: FilesSyncPolicy.shouldSyncROM(game) ? .on : .off,
                                                          enablePressEffect: false)
            }
            var headerTitle = sortGameType.localizedShortName
            if R.Style.GamesGroupTitleStyle == .fullName {
                headerTitle = sortGameType.localizedName
            }
            sections.append(ASListPage.Section(cells: cells, header: .defaultHeader(title: headerTitle)))
        }
        
        let navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.iCloudROMGameConfig(),
                                                                 titleIcon: .symbolImage(R.image.games_iconSymbols()))
        let listPage = ASListPage(navigation: navigation, sections: sections)
        var sheetStyle: ASSheet.Style = .listPage(listPage)
        
        ASSheetView.show(.init(style: sheetStyle), action: { action, updation in
            if action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            guard let normalItemValue = action.listPageValue?.normalItemValue else {
                return .dismiss()
            }
            guard let isOn = normalItemValue.subActions?.extraValue as? Bool else {
                return .none
            }
            let indexPath = normalItemValue.indexPath
            guard indexPath.section < datas.count, indexPath.row < datas[indexPath.section].count else {
                return .dismiss()
            }
            let game = datas[indexPath.section][indexPath.row]
            Self.applyGameROMSync(game: game, enabled: isOn)
            if case var .listPage(listPage) = sheetStyle {
                listPage.sections[indexPath.section].cells[indexPath.row] = normalItemValue.cellData.updateNormalSwitch(state: isOn ? .on : .off)
                sheetStyle = .listPage(listPage)
                updation?(sheetStyle)
            }
            return .none
        })
    }
    
    private static func applyPlatformROMSync(gameType: GameType, enabled: Bool) {
        let wasEnabled = FilesSyncPolicy.isPlatformROMSyncEnabled(gameType)
        guard wasEnabled != enabled else { return }
        FilesSyncPolicy.setPlatformROMSyncEnabled(gameType, enabled: enabled)
        var targets: [Game] = []
        Game.change { realm in
            let games = realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == gameType }
            for game in games {
                FilesSyncPolicy.setGameROMSyncEnabled(game, enabled: enabled)
                targets.append(game)
            }
        }
        guard FilesSyncPolicy.isDriveSyncAvailable, !targets.isEmpty else { return }
        if enabled {
            for game in targets {
                FilesSyncManager.shared.uploadROMFiles(for: game)
            }
        } else {
            FilesSyncManager.shared.noteROMSyncTurnedOff(for: targets)
            confirmRemoveCloudROMs(games: targets)
        }
    }
    
    private static func confirmRemoveCloudROMs(games: [Game]) {
        guard !games.isEmpty, FilesSyncPolicy.isDriveSyncAvailable else { return }
        let ids = games.map(\.id)
        UIView.makeAlert(title: R.string.localizable.iCloudROMRemoveDriveTitle(),
                         detail: R.string.localizable.iCloudROMRemoveDriveDetail(),
                         cancelTitle: R.string.localizable.iCloudROMKeepDrive(),
                         confirmTitle: R.string.localizable.iCloudROMRemoveDriveConfirm(),
                         confirmAction: {
            let realm = Database.realm
            let targets = ids.compactMap { id -> Game? in
                guard let game = realm.object(ofType: Game.self, forPrimaryKey: id), !game.isDeleted else { return nil }
                return game
            }
            FilesSyncManager.shared.excludeCloudROMs(for: targets)
        })
    }
    
    private func repairSync() {
        let started = FilesSyncManager.shared.repair { [weak self] event in
            self?.handleRepairEvent(event)
        }
        if started {
            UIView.makeLoading()
        }
    }
    
    private func handleRepairEvent(_ event: FilesSyncRepairEvent) {
        switch event {
        case .alreadyRunning:
            UIView.makeToast(message: R.string.localizable.iCloudRepairSyncInProgress())
        case .notStarted:
            UIView.hideLoading {
                UIView.makeToast(message: R.string.localizable.iCloudRepairSyncNotReady())
            }
        case .scanFinished(let stats):
            UIView.hideLoading {
                if stats.queued == 0 {
                    UIView.makeToast(message: R.string.localizable.iCloudRepairSyncAlreadyDone())
                }
            }
        case .completed(let uploaded, let downloaded, let remaining):
            if uploaded == 0 && downloaded == 0 && remaining == 0 {
                return
            }
            if remaining > 0 {
                UIView.makeToast(message: R.string.localizable.iCloudRepairSyncResultPending(uploaded, downloaded, remaining))
            } else {
                UIView.makeToast(message: R.string.localizable.iCloudRepairSyncResult(uploaded, downloaded))
            }
        }
    }
    
    private static func applyGameROMSync(game: Game, enabled: Bool) {
        Game.change { _ in
            FilesSyncPolicy.setGameROMSyncEnabled(game, enabled: enabled)
        }
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        if enabled {
            FilesSyncManager.shared.uploadROMFiles(for: game)
        } else {
            FilesSyncManager.shared.noteROMSyncTurnedOff(for: [game])
            confirmRemoveCloudROMs(games: [game])
        }
    }
}

extension ICloudSettingView: ShowableView {}
#endif
