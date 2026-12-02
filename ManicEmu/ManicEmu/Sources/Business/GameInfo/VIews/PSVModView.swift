//
//  PSVModView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/30.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import UniformTypeIdentifiers

/// Installs a rePatch mod for one Vita game, or removes the one already installed.
class PSVModView: BaseView {
    private let game: Game
    private var hideCompletion: (() -> Void)?
    
    private lazy var listView: ASListPageView = {
        let view = ASListPageView(getListPage())
        view.didActionOccurred = { [weak self] action in
            self?.handleAction(action)
        }
        return view
    }()
    
    required init?(parameters: Any...) {
        guard let game = parameters.first as? Game, game.gameType == .psv else { return nil }
        self.game = game
        super.init(frame: .zero)
        addSubview(listView)
        listView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
    
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private var titleID: String { game.psvTitleID }
    
    private func getListPage() -> ASListPage {
        var navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.psvManageMods(),
                                                                 titleIcon: .symbolImage(UIImage(systemName: "shippingbox")))
        navigation.enableClose = true
        var cells: [ASListPage.Cell] = [
            .iconTitleChevronCell(icon: .symbolImage(UIImage(systemName: "square.and.arrow.up")),
                                 title: R.string.localizable.psvInstallMod())
        ]
        if PSVEmulatorBridge.modInstalled(titleID: titleID) {
            cells.append(.iconTitleChevronCell(icon: .symbolImage(UIImage(systemName: "trash"), colors: [R.Color.Red]),
                                               title: R.string.localizable.psvDeleteMods(),
                                               titleColor: R.Color.Red))
        }
        var section = ASListPage.Section(cells: cells)
        section.footer = .texts([.init(attributes: .init(text: R.string.localizable.psvModFooter(),
                                                        color: R.Color.LabelSecondary,
                                                        font: R.Font.Footnote(),
                                                        numberOfLines: 0))], pin: false)
        return ASListPage(navigation: navigation,
                          sections: [section],
                          backgroundColor: .clear,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
    }
    
    private func handleAction(_ action: ASListPage.Action) {
        if let navigationValue = action.navigationValue, navigationValue.isTapClose {
            hide()
            return
        }
        guard action.normalItemValue?.subActions == nil, let row = action.normalItemValue?.indexPath.row else { return }
        if row == 0 {
            install()
        } else {
            PSVEmulatorBridge.deleteMod(titleID: titleID)
            UIView.makeToast(message: R.string.localizable.psvModDeleted())
            listView.updatePage(getListPage())
        }
    }
    
    private func install() {
        var types = [UTType.folder]
        if let zip = UTType(filenameExtension: "zip") {
            types.append(zip)
        }
        FilesImporter.shared.presentImportController(supportedTypes: types,
                                                     allowsMultipleSelection: false,
                                                     manualHandle: { [weak self] urls in
            guard let self, let url = urls.first else { return }
            let titleID = self.titleID
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let count = try PSVEmulatorBridge.installMod(titleID: titleID, from: url)
                    DispatchQueue.main.async {
                        UIView.makeToast(message: R.string.localizable.psvModInstalled(count))
                        self.listView.updatePage(self.getListPage())
                    }
                } catch {
                    DispatchQueue.main.async {
                        UIView.makeToast(message: R.string.localizable.psvModInstallFailed())
                    }
                }
            }
        }, in: hostingWindowScene)
    }
}

extension PSVModView: ShowableView {
    static func show(game: Game, hideCompletion: (() -> Void)? = nil) {
        Self.show(parameters: game)?.hideCompletion = hideCompletion
    }
    
    func didHide() {
        hideCompletion?()
    }
}
