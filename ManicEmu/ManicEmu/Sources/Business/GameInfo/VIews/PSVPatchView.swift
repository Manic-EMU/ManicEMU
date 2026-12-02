//
//  PSVPatchView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/30.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import UniformTypeIdentifiers

/// Community Vita3K patches for one game, plus a Vita3K .txt patch the player imports.
class PSVPatchView: BaseView {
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
        var navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.psvPatches(),
                                                                 titleIcon: .symbolImage(UIImage(systemName: "puzzlepiece.extension")))
        navigation.enableClose = true
        let patches = PSVEmulatorBridge.patches(for: titleID)
        let downloaded = PSVEmulatorBridge.patchesDownloaded()
        var list = ASListPage.Section(cells: [
            .iconTitleChevronCell(title: R.string.localizable.psvUpdatePatches())
        ])
        var patchSection = ASListPage.Section(cells: patches.map { patch in
            let version = patch.appVersion.isEmpty
                ? R.string.localizable.psvPatchAnyVersion()
                : R.string.localizable.psvPatchForVersion(patch.appVersion)
            let detail = patch.versionMatches ? version : R.string.localizable.psvPatchVersionMismatch(PSVEmulatorBridge.appVersion(titleID: titleID))
            return .iconTitleDetailSwitchCell(icon: .symbolImage(UIImage(systemName: "puzzlepiece.extension")),
                                              title: patch.name,
                                              detail: detail,
                                              detailColor: patch.versionMatches ? R.Color.LabelSecondary : .systemOrange,
                                              state: patch.enabled ? .on : .off)
        })
        if !downloaded {
            patchSection.footer = footer(R.string.localizable.psvPatchesEmptyHint())
        } else if patches.isEmpty {
            patchSection.footer = footer(R.string.localizable.psvNoPatchesForGame())
        }
        let imported = !PSVEmulatorBridge.importedPatchFiles(titleID: titleID).isEmpty
        var fileSection = ASListPage.Section(cells: [
            .iconTitleChevronCell(icon: .symbolImage(UIImage(systemName: imported ? "trash" : "square.and.arrow.up"),
                                                    colors: imported ? [R.Color.Red] : [R.Color.LabelPrimary]),
                                 title: imported ? R.string.localizable.psvDeleteImportedPatches() : R.string.localizable.psvImportPatchFile(),
                                 titleColor: imported ? R.Color.Red : R.Color.LabelPrimary)
        ])
        fileSection.footer = footer(R.string.localizable.psvPatchFooter())
        return ASListPage(navigation: navigation,
                          sections: [list, patchSection, fileSection],
                          backgroundColor: .clear,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
    }
    
    private func footer(_ text: String) -> ASListPage.Supplementary {
        .texts([.init(attributes: .init(text: text,
                                       color: R.Color.LabelSecondary,
                                       font: R.Font.Footnote(),
                                       numberOfLines: 0))], pin: false)
    }
    
    private func handleAction(_ action: ASListPage.Action) {
        if let navigationValue = action.navigationValue, navigationValue.isTapClose {
            hide()
            return
        }
        guard let indexPath = action.normalItemValue?.indexPath else { return }
        if indexPath.section == 1,
           let state = action.normalItemValue?.subActions?.itemStyle.switchValue?.state {
            let patches = PSVEmulatorBridge.patches(for: titleID)
            guard indexPath.row < patches.count else { return }
            PSVEmulatorBridge.setPatchEnabled(patches[indexPath.row].key, enabled: state == .on)
            return
        }
        guard action.normalItemValue?.subActions == nil else { return }
        if indexPath.section == 0 {
            UIView.makeLoading()
            PSVEmulatorBridge.updateCommunityContent { [weak self] result in
                UIView.hideLoading()
                switch result {
                case .success(let update):
                    UIView.makeToast(message: R.string.localizable.psvPatchesDownloaded(update.patches, update.games, update.cheatFiles))
                    self?.reload()
                case .failure:
                    UIView.makeToast(message: R.string.localizable.psvPatchesDownloadFailed())
                }
            }
        } else if indexPath.section == 2 {
            if PSVEmulatorBridge.importedPatchFiles(titleID: titleID).isEmpty {
                importPatch()
            } else {
                PSVEmulatorBridge.deleteImportedPatches(titleID: titleID)
                UIView.makeToast(message: R.string.localizable.psvPatchDeleted())
                reload()
            }
        }
    }
    
    private func importPatch() {
        let type = UTType(filenameExtension: "txt") ?? .plainText
        FilesImporter.shared.presentImportController(supportedTypes: [type],
                                                     allowsMultipleSelection: false,
                                                     manualHandle: { [weak self] urls in
            guard let self, let url = urls.first else { return }
            do {
                _ = try PSVEmulatorBridge.importPatchFile(titleID: self.titleID, from: url)
                UIView.makeToast(message: R.string.localizable.psvPatchImported())
                self.reload()
            } catch {
                UIView.makeToast(message: R.string.localizable.psvModInstallFailed())
            }
        }, in: hostingWindowScene)
    }
    
    private func reload() {
        listView.updatePage(getListPage())
    }
}

extension PSVPatchView: ShowableView {
    static func show(game: Game, hideCompletion: (() -> Void)? = nil) {
        Self.show(parameters: game)?.hideCompletion = hideCompletion
    }
    
    func didHide() {
        hideCompletion?()
    }
}
