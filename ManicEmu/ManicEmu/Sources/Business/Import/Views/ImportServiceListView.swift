//
//  ImportServiceListView.swift
//  ManicEmu
//
//  Created by Max on 2025/1/20.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import RealmSwift

class ImportServiceListView: BaseView {
    
    var didTapAddService: (() -> Void)? = nil
    
    private lazy var importNavigationView: ImportNavigationView = {
        let view = ImportNavigationView()
        view.addServiceButton.didTapButton = { [weak self] in
            guard let self = self else { return }
            self.didTapAddService?()
        }
        
        view.toolsView.didTapButton = { [weak self] index in
            guard let self = self else { return }
            if index == 0 {
                // Downloads
                DownloadManageView.show()
            } else if index == 1 {
                // Import guide
                ASWebView.show(url: R.URLs.GameImportGuide)
            }
            else if index == 2 {
                // More: URL games and fetching from other emulators are iOS only.
#if !os(tvOS)
                ChevronSheetView.show(sections: [
                    (header: R.string.localizable.addGameLink(),
                     cells: [.iconTitleChevronCell(icon: .symbolImage(R.image.link_iconSymbols()),
                                                   title: R.string.localizable.addGameLink())]),
                    (header: R.string.localizable.fetchGamesFromOtherEmulators(),
                     cells: [
                        .iconTitleChevronCell(title: R.string.localizable.fetchGamesFromMeloNX()),
                        .iconTitleChevronCell(title: R.string.localizable.fetchGamesFromXeniOS()),
                        .iconTitleChevronCell(title: R.string.localizable.fetchGamesFromDukeX()),
                        .iconTitleChevronCell(title: R.string.localizable.fetchGamesFromARMSX2()),
                        .iconTitleChevronCell(title: R.string.localizable.fetchGamesFromMeloCafe())
                     ])
                ], completion: { indexPath in
                    guard let indexPath else { return }
                    if indexPath.section == 0 {
                        AddUrlGameView.show()
                        return
                    }
                    let types: [EmulatorInteractionKit.EmulatorType] = [.meloNX, .xeniOS, .dukeX, .armsx2, .melocafe]
                    if types.indices.contains(indexPath.row) {
                        EmulatorInteractionKit.fetchGames(type: types[indexPath.row])
                    }
                })
#endif
            }
        }
        
        return view
    }()
    
    private lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: createLayout())
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.register(cellWithClass: ImportMottoCollectionViewCell.self)
        view.register(cellWithClass: ImportFileCollectionViewCell.self)
        view.register(cellWithClass: ImportServiceListCollectionViewCell.self)
        view.register(supplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withClass: ImportFooterCollectionReusableView.self)
        view.showsVerticalScrollIndicator = false
        view.dataSource = self
        view.delegate = self
        view.contentInset = getCollectionViewContentInset()
        view.isFocusable = true
        if UIDevice.isPhoneDuo {
            view.insetsLayoutMarginsFromSafeArea = false
        }
        return view
    }()
    
    // Files has its own section
#if os(tvOS)
    private let fileService = ImportService.genService(type: .files, detail: R.string.localizable.tvImportServiceListFilesDetail())
#else
    private let fileService = ImportService.genService(type: .files, detail: R.string.localizable.importServiceListFilesDetail())
#endif
    
    private var serviceUpdateToken: NotificationToken? = nil
    /// Context-menu API shows a custom sheet and returns nil, so UIKit would otherwise treat the long-press as a tap.
    private var suppressSelectionFromLongPress = false
    private var isPresentingServiceLongPressMenu = false
    private var services: [ImportService] = {
        var services: [ImportService] = []
#if os(tvOS)
        services.append(ImportService.genService(type: .multiDisc))
        
        services.append(ImportService.genService(type: .samba))
        
        services.append(ImportService.genService(type: .webdav))
        
        services.append(ImportService.genService(type: .romm))
#else
        services.append(ImportService.genService(type: .wifi, detail: WebServer.shard.isRunning ? R.string.localizable.importServiceListWiFiOnDetail(WebServer.shard.ipAddress) : R.string.localizable.importServiceListWiFiOffDetail()))
        
        services.append(ImportService.genService(type: .paste, detail: R.string.localizable.importServiceListPasteDetail()))
        
        services.append(ImportService.genService(type: .multiDisc))
        
        services.append(ImportService.genService(type: .romPatcher))
#endif
        return services
    }()
    
    private var stopGameNotification: Any? = nil
    
    deinit {
        if let stopGameNotification {
            NotificationCenter.default.removeObserver(stopGameNotification)
        }
    }
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        //访问数据库
        let realm = Database.realm
        let objects = realm.objects(ImportService.self).where { !$0.isDeleted }
        serviceUpdateToken = objects.observe(keyPaths: [\ImportService.detail]) { [weak self] changes in
            guard let self = self else { return }
            if case .update(_, let deletions, let insertions, let modifications) = changes {
                Log.debug("更新服务列表")
                if !deletions.isEmpty || !insertions.isEmpty {
                    self.updateServices(objects: objects)
                }
                if !modifications.isEmpty {
                    self.collectionView.reloadData()
                }
            }
        }
        updateServices(objects: objects)
        
        addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        
        addSubview(importNavigationView)
        updateNavigationViewConstraints()
        
        stopGameNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.StopPlayGame, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(delay: 0.35, execute: { [weak self] in
                guard let self else { return }
                if let cell = self.collectionView.cellForItem(at: IndexPath(row: 0, section: 0)) as? ImportMottoCollectionViewCell {
                    cell.updateViews(isLandscape: isLandscapeLayout)
                }
                self.collectionView.reloadData()
            })
        }
    }
    
    private func updateNavigationViewConstraints() {
        importNavigationView.snp.remakeConstraints { make in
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
#if os(tvOS)
                make.leading.trailing.equalTo(safeAreaLayoutGuide)
#else
                make.leading.trailing.equalToSuperview()
#endif
                make.top.equalToSuperview().offset(R.Size.ContentInsetTop(window: hostingWindow))
            }
            make.height.equalTo(R.Size.NavigationHeight)
        }
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        if UIDevice.isPhone {
            importNavigationView.snp.updateConstraints { make in
                make.top.equalToSuperview().offset(R.Size.ContentInsetTop(window: hostingWindow))
            }
        }
        if UIDevice.isPhoneDuo {
            updateNavigationViewConstraints()
        }
        
        if UIDevice.isPad || UIDevice.isTV {
            collectionView.contentInset = getCollectionViewContentInset()
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private var isLandscapeLayout: Bool {
        var isLandscape = preferredLayoutStyle == .landscape
        if isLandscape, (UIDevice.isPad || UIDevice.isTV), !isWindowHasEnoughSpaceforIpadMultiColumnLayout {
            isLandscape = false
        }
        return isLandscape
    }
    
    private func createLayout() -> UICollectionViewLayout {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.contentInsetsReference = UIDevice.isPhoneDuo ? .none : .safeArea
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] sectionIndex, env in
            guard let self else { return nil }
            let isLandscape = self.isLandscapeLayout
            let widthDimension: NSCollectionLayoutDimension
            if sectionIndex == 0 {
                widthDimension = .fractionalWidth(isLandscape ? 0.5 : 1)
            } else {
                widthDimension = .fractionalWidth(isLandscape ? 0.25 : 0.5)
            }
            
            let heightDimension: NSCollectionLayoutDimension
            if sectionIndex == 0 {
                heightDimension = .estimated(sizeScaled(100.0))
            } else {
                heightDimension = .absolute(sizeScaled(154.0))
            }
            
            //item
            let itemLayoutSize = NSCollectionLayoutSize(widthDimension: widthDimension,
                                                        heightDimension: heightDimension)
            let item = NSCollectionLayoutItem(layoutSize: itemLayoutSize)
            
            //group
            let count: Int
            if sectionIndex == 0 {
                count = isLandscape ? 2 : 1
            } else {
                count = isLandscape ? 4 : 2
            }
            let groupLayoutSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                         heightDimension: heightDimension)
            let group: NSCollectionLayoutGroup = NSCollectionLayoutGroup.horizontal(layoutSize: groupLayoutSize,
                                                                                    subitem: item,
                                                                                    count: count)
            group.interItemSpacing = .fixed(R.Size.ContentSpaceMedium)
            
            //section布局
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = sectionIndex == 0 ? R.Size.ContentSpaceSmall : R.Size.ContentSpaceMedium
            section.contentInsets = NSDirectionalEdgeInsets(top: sectionIndex == 0 ? 0 : R.Size.ContentSpaceMedium,
                                                            leading: R.Size.ContentSpaceHuge,
                                                            bottom: sectionIndex == 0 ? 0 : R.Size.ContentSpaceMedium,
                                                            trailing: R.Size.ContentSpaceHuge)
            
            
            if sectionIndex == 1 {
                let footerItem = NSCollectionLayoutBoundarySupplementaryItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                                                                                heightDimension: .estimated(sizeScaled(150.0))),
                                                                             elementKind: UICollectionView.elementKindSectionFooter,
                                                                             alignment: .bottom)
                section.boundarySupplementaryItems.append(footerItem)
            }
            return section
            
        }, configuration: configuration)
        return layout
    }
    
    private func updateServices(objects: Results<ImportService>) {
        services.removeSubrange(4...)
        services.append(contentsOf: objects.map({ $0 }))
        collectionView.reloadSections([1])
    }
    
    private func getCollectionViewContentInset() -> UIEdgeInsets {
        var top = R.Size.ContentInsetTop(window: hostingWindow)
        if isLandscapeLayout {
            top += (R.Size.NavigationHeight + R.Size.ContentSpaceLarge)
        }
        if UIDevice.isPhoneDuoOuter && UIDevice.currentOrientation == .landscapeRight {
            top += R.Size.ContentSpaceLarge
        }
        let bottom = R.Size.ContentInsetBottom(window: hostingWindow) + R.Size.HomeTabBarSize.height + R.Size.ContentSpaceLarge
        return .insets(top: top, bottom: bottom)
    }
}

extension ImportServiceListView: ViewTransition {
    func viewAlongsideTransition() {
        if let cell = collectionView.cellForItem(at: IndexPath(row: 0, section: 0)) as? ImportMottoCollectionViewCell {
            cell.updateViews(isLandscape: isLandscapeLayout)
        }
        if UIDevice.isPhone {
            importNavigationView.snp.updateConstraints { make in
                make.top.equalToSuperview().offset(UIDevice.isPhone && isLandscapeLayout ? 0 : R.Size.ContentInsetTop(window: hostingWindow))
            }
        }
        collectionView.contentInset = getCollectionViewContentInset()
        collectionView.reloadData({ [weak self] in
            self?.collectionView.scrollToTop()
        })
    }
}

extension ImportServiceListView: UICollectionViewDataSource {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 2
    }
    
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return section == 0 ? 2 : services.count
    }
    
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.section == 0 {
            if indexPath.row == 0 {
                let cell = collectionView.dequeueReusableCell(withClass: ImportMottoCollectionViewCell.self, for: indexPath)
                return cell
            } else {
                let cell = collectionView.dequeueReusableCell(withClass: ImportFileCollectionViewCell.self, for: indexPath)
                cell.setData(service: fileService)
                return cell
            }
        } else {
            let cell = collectionView.dequeueReusableCell(withClass: ImportServiceListCollectionViewCell.self, for: indexPath)
            let service = services[indexPath.row]
            cell.setData(service: service)
#if os(tvOS)
            // The built-in RomM tile adds an account and has no linked games.
            cell.focusCommands = service.type == .romm && service.realm != nil ? [
                FocusCommand(key: .a, pressType: .longPress, title: R.string.localizable.rommServiceOptions()) { [weak self] in
                    guard !service.isInvalidated, !service.isDeleted else { return }
                    self?.presentServiceLongPressMenu(service)
                }
            ] : []
#endif
            if service.type == .wifi {
                let enableSelectedEffect = WebServer.shard.isRunning ? true : false
                cell.enablePressEffect = enableSelectedEffect
                cell.didValueChange = { [weak service, weak self, weak cell] isOn in
                    let enableSelectedEffect = WebServer.shard.isRunning ? true : false
                    if isOn {
                        cell?.enablePressEffect = enableSelectedEffect
                        WebServer.shard.start(in: self?.hostingWindowScene)
                        service?.detail = R.string.localizable.importServiceListWiFiOnDetail(WebServer.shard.ipAddress)
                    } else {
                        cell?.enablePressEffect = enableSelectedEffect
                        WebServer.shard.stop()
                        service?.detail = R.string.localizable.importServiceListWiFiOffDetail()
                    }
                    DispatchQueue.main.asyncAfter(delay: 0.35) {
                        self?.collectionView.reloadItems(at: [indexPath])
                    }
                }
            } else {
                cell.enablePressEffect = true
                cell.didValueChange = nil
            }
            return cell
        }
    }
    
    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let footer = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withClass: ImportFooterCollectionReusableView.self, for: indexPath)
        footer.channelButton.addTapGesture { gesture in
            if Locale.prefersCN {
                UIApplication.shared.open(R.URLs.JoinQQ)
            } else {
                UIApplication.shared.open(R.URLs.JoinDiscord)
            }
        }
        footer.channelButton.onFocusConfirm = {
#if os(tvOS)
            if Locale.prefersCN {
                ASWebView.show(url: R.URLs.JoinQQ)
            } else {
                ASWebView.show(url: R.URLs.JoinDiscord)
            }
#else
            if Locale.prefersCN {
                UIApplication.shared.open(R.URLs.JoinQQ)
            } else {
                UIApplication.shared.open(R.URLs.JoinDiscord)
            }
#endif
            
            return true
        }
        return footer
    }
}

extension ImportServiceListView: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        if suppressSelectionFromLongPress {
            suppressSelectionFromLongPress = false
            return false
        }
        return true
    }
    
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if suppressSelectionFromLongPress {
            suppressSelectionFromLongPress = false
            return
        }
        if indexPath.section == 0, indexPath.row == 1 {
            //files
            FilesImporter.shared.presentImportController(in: hostingWindowScene)
            return
        }
        
        guard indexPath.section == 1 else { return }
        let service = services[indexPath.row]
        switch service.type {
        case .wifi:
#if !os(tvOS)
            if WebServer.shard.isRunning {
                UIPasteboard.general.string = WebServer.shard.ipAddress
                UIView.makeToast(message: R.string.localizable.ipCopy())
            }
#endif
            break
            
        case .paste:
#if !os(tvOS)
            // Read the pasteboard
            PasteImporter.paste(in: hostingWindowScene)
#endif
            break
            
        case .googledrive, .dropbox, .onedrive, .baiduyun, .aliyun:
            
            if !PurchaseManager.isMember {
                topViewController(in: hostingWindowScene)?.present(PurchaseViewController(featuresType: .import), animated: true)
                return
            }
            
            // Open the file browser
            if let provider = service.cloudDriveProvider {
                UIView.makeLoading()
                CloudDriveConnetor.shard.renewToken(service: service, provider: provider) {
                    UIView.hideLoading()
                    FileBrowserView.show(provider: provider, navigationTitle: service.title)
                }
            }
            
        case .samba, .webdav, .romm:
            
            if !PurchaseManager.isMember {
                topViewController(in: hostingWindowScene)?.present(PurchaseViewController(featuresType: .import), animated: true)
                return
            }
            
#if os(tvOS)
            
            if let _ = service.host {
                if let provider = service.lanDriveProvider {
                    FileBrowserView.show(provider: provider, navigationTitle: service.title)
                }
            } else {
                LanServiceEditView.show(serviceType: service.type)
            }
            
#else
            if let provider = service.lanDriveProvider {
                FileBrowserView.show(provider: provider, navigationTitle: service.title)
            }
#endif
            
        case .multiDisc:
            // Multi-disc helper
            MultiDiscBuilderView.show()
            
        case .romPatcher:
#if !os(tvOS)
            RomPatcherView.show()
#endif
            break
            
        default:
            break
        }
    }
    
#if !os(tvOS)
    //Long press to bring up an interactive menu (iOS 15 compatible)
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        return contextMenuConfiguration(for: collectionView, at: indexPath)
    }
    
    //Long press to bring up an interactive menu (iOS 16+)
    @available(iOS 16.0, tvOS 16.0, *)
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first else { return nil }
        return contextMenuConfiguration(for: collectionView, at: indexPath)
    }
    
    //Unified context menu configuration logic
    private func contextMenuConfiguration(for collectionView: UICollectionView, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1 else { return nil }
        let service = services[indexPath.row]
        guard service.type != .wifi && service.type != .paste && service.type != .multiDisc && service.type != .romPatcher else { return nil }
        
        suppressSelectionFromLongPress = true
        if !isPresentingServiceLongPressMenu {
            isPresentingServiceLongPressMenu = true
            presentServiceLongPressMenu(service)
            DispatchQueue.main.async { [weak self] in
                self?.isPresentingServiceLongPressMenu = false
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.suppressSelectionFromLongPress = false
        }
        return nil
    }
#endif
    
    private func presentServiceLongPressMenu(_ service: ImportService) {
        if service.type == .romm {
            var cells: [ASListPage.Cell] = [
                .iconTitleChevronCell(icon: .symbol(.arrowDown),
                                      title: R.string.localizable.rommPullFromService()),
                .iconTitleChevronCell(icon: .symbol(.arrowUp),
                                      title: R.string.localizable.rommPushToService())
            ]
#if SIDE_LOAD
            let autoSyncIndex = cells.count
            cells.append(.iconTitleDetailSwitchCell(icon: .symbol(.arrowTriangle2Circlepath),
                                                    title: R.string.localizable.rommAutoSyncSaves(),
                                                    state: service.rommAutoSyncEnabled ? .on : .off,
                                                    enablePressEffect: false))
#endif
            let deleteIndex = cells.count
            cells.append(.iconTitleChevronCell(icon: .symbolImage(R.image.delete_iconSymbols(), colors: [R.Color.Red]),
                                               title: R.string.localizable.importServiceDelete(),
                                               titleColor: R.Color.Red))
            func sheetStyle() -> ASSheet.Style {
                .simpleList(icon: .symbolImage(R.image.ellipsis_iconSymbols()),
                            title: R.string.localizable.moreSettingTitle(),
                            options: cells.map { [$0] })
            }
            ASSheetView.show(.init(style: sheetStyle()), action: { [weak self] action, update in
                guard !service.isInvalidated, !service.isDeleted,
                      let item = action.listPageValue?.normalItemValue else { return .dismiss() }
                let index = item.indexPath.section
#if SIDE_LOAD
                if index == autoSyncIndex {
                    guard let enabled = item.subActions?.extraValue as? Bool else { return .none }
                    service.rommAutoSyncEnabled = enabled
                    if !enabled { RommLibrary.shared.cancelAutoSync(service: service) }
                    cells[index] = item.cellData.updateNormalSwitch(state: enabled ? .on : .off)
                    update?(sheetStyle())
                    return .none
                }
#endif
                return .dismiss { [weak self] in
                    guard let self, !service.isInvalidated, !service.isDeleted else { return }
                    switch index {
                    case 0, 1:
                        self.confirmRommTransfer(service: service, pull: index == 0)
                    case deleteIndex:
                        self.deleteImportService(service)
                    default:
                        break
                    }
                }
            })
        } else {
            ChevronSheetView.show(cellOptions: [.iconTitleChevronCell(icon: .symbolImage(R.image.delete_iconSymbols(), colors: [R.Color.Red]),
                                                                      title: R.string.localizable.importServiceDelete(),
                                                                      titleColor: R.Color.Red)],
                                  completion: { [weak self] index in
                if index != nil {
                    self?.deleteImportService(service)
                }
            })
        }
    }
    
    private func deleteImportService(_ service: ImportService) {
#if SIDE_LOAD
        if service.type == .romm { RommLibrary.shared.cancelAutoSync(service: service) }
#endif
        ImportService.change { realm in
            if Settings.defalut.iCloudSyncEnable {
                service.isDeleted = true
            } else {
                realm.delete(service)
            }
        }
    }
    
    private func confirmRommTransfer(service: ImportService, pull: Bool) {
        let count = RommLibrary.shared.linkedGameCount(service: service)
        guard count > 0 else {
            UIView.makeToast(message: R.string.localizable.rommNoLinkedGames())
            return
        }
        let detail = pull
        ? R.string.localizable.rommPullConfirmDetail(count)
        : R.string.localizable.rommPushConfirmDetail(count)
        UIView.makeAlert(detail: detail,
                         confirmTitle: R.string.localizable.confirmTitle(),
                         confirmAction: {
            Task {
                await MainActor.run { UIView.makeLoading() }
                let summary = pull
                ? await RommLibrary.shared.pull(service: service)
                : await RommLibrary.shared.push(service: service)
                await MainActor.run {
                    UIView.hideLoading()
                    if summary.succeeded == 0 && summary.failed > 0 {
                        UIView.makeToast(message: R.string.localizable.rommTransferFailed())
                    } else if summary.failed == 0 {
                        UIView.makeToast(message: R.string.localizable.rommTransferSuccess(summary.succeeded))
                    } else {
                        UIView.makeToast(message: R.string.localizable.rommTransferPartial(summary.succeeded, summary.failed))
                    }
                }
            }
        })
    }
}
