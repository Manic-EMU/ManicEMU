//
//  NativeCoreConfigsView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/27.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import RealmSwift

/// Shared editor for the native PS2 and Wii U cores.
class NativeCoreConfigsView: BaseView {
    private static let pickerThreshold = 10

    private let games: [Game]
    private let gameType: GameType
    private let defaultCore: Int
    private var gameConfigs: [String: String] = [:]
    private var gameTypeConfigs: [String: String] = [:]
    private var changeConfigs = [String: String]()
    private var hideCompletion: (([String: String]) -> Void)? = nil

    private lazy var listView: ASListPageView = {
        let view = ASListPageView(getListPage())
        view.didActionOccurred = { [weak self] action in
            self?.handleAction(action)
        }
        return view
    }()

    required init?(parameters: Any...) {
        let games = Self.extractGames(from: parameters)
        guard let firstGame = games.first, firstGame.isPCSX2Core || firstGame.isMeloCafeCore else { return nil }
        let filtered = games.filter({ !$0.isExternalWiiU && !$0.isExternalPS2 && $0.gameType == firstGame.gameType && $0.activeCoreIndex == firstGame.activeCoreIndex })
        guard filtered.count > 0 else { return nil }
        self.games = filtered
        self.gameType = firstGame.gameType
        self.defaultCore = firstGame.activeCoreIndex
        super.init(frame: .zero)
        loadStoreConfigs()
        addSubview(listView)
        listView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }

    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func extractGames(from parameters: [Any]) -> [Game] {
        var result = [Game]()
        for parameter in parameters {
            if let game = parameter as? Game {
                result.append(game)
            } else if let games = parameter as? [Game] {
                result.append(contentsOf: games)
            } else if let nested = parameter as? [Any] {
                result.append(contentsOf: extractGames(from: nested))
            }
        }
        return result
    }

    private func loadStoreConfigs() {
        gameConfigs = [:]
        if games.count == 1, let game = games.first {
            gameConfigs = NativeCoreSettings.gameConfigs(gameId: game.id, defaultCore: defaultCore)
        }
        gameTypeConfigs = NativeCoreSettings.typeConfigs(gameType: gameType, defaultCore: defaultCore)
    }

    private func currentValue(for option: NativeCoreSettings.Option) -> String {
        if gameType == .wiiu {
            return gameConfigs[option.storeKey] ?? gameTypeConfigs[option.storeKey] ?? option.fallback
        }
        return PS2CoreSettings.value(option: option, gameConfigs: gameConfigs, typeConfigs: gameTypeConfigs)
    }

    private var groups: [NativeCoreSettings.Group] {
        if gameType == .wiiu { return WiiUCoreSettings.groups }
        return defaultCore == 1 ? PS2CoreSettings.armsx2Groups : PS2CoreSettings.groups
    }

    private var workingConfigs: [String: String] {
        gameTypeConfigs.merging(gameConfigs, uniquingKeysWith: { _, new in new })
    }

    private var referenceGameConfigs: [String: String] {
        games.count == 1 ? gameConfigs : workingConfigs
    }

    private func isGameTypeDefaultConfig() -> Bool {
        guard !gameTypeConfigs.isEmpty else { return false }
        return gameTypeConfigs == workingConfigs
    }

    private func getListPage() -> ASListPage {
        var navigation = ASListPage.Navigation.defaultNavigation(title: gameType.coreConfigTitle,
                                                                 titleIcon: gameType.coreConfigIcon,
                                                                 tools: [.symbolImage(R.image.ellipsis_iconSymbols())])
        navigation.enableClose = true
        let sections = groups.enumerated().map { index, group in
            var section = ASListPage.Section(cells: group.options.map { option in
                let detail = option.label(for: currentValue(for: option))
                if detail.count > 20 {
                    return .iconTitleDetailChevronCell(title: option.title, detail: detail)
                }
                return .iconTitleDetailChevronCell(title: option.title, chevronTitle: detail)
            })
            var headerTexts = [ASText]()
            if index == 0 {
                headerTexts.append(.init(attributes: .init(text: R.string.localizable.coreConfigsAlert(),
                                                           color: R.Color.LabelSecondary,
                                                           font: R.Font.Footnote(),
                                                           numberOfLines: 0)))
            }
            if !group.title.isEmpty {
                headerTexts.append(.init(attributes: .init(text: group.title,
                                                           color: R.Color.LabelSecondary,
                                                           font: R.Font.Subheadline(emphasis: true))))
            }
            if !group.info.isEmpty {
                headerTexts.append(.init(attributes: .init(text: group.info,
                                                           color: R.Color.LabelSecondary,
                                                           font: R.Font.Footnote(),
                                                           numberOfLines: 0)))
            }
            if headerTexts.count > 0 {
                section.header = .texts(headerTexts, pin: false)
            }
            return section
        }
        return ASListPage(navigation: navigation,
                          sections: sections,
                          backgroundColor: .clear,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
    }

    private func handleAction(_ action: ASListPage.Action) {
        if let (indexPath, cellData, _) = action.normalItemValue {
            guard indexPath.section < groups.count else { return }
            let options = groups[indexPath.section].options
            guard indexPath.row < options.count else { return }
            showEditor(for: options[indexPath.row], cellData: cellData, indexPath: indexPath)
        } else if let navigationValue = action.navigationValue {
            if navigationValue.isTapClose {
                hide()
            } else if navigationValue.tapToolsValue != nil {
                showMoreMenu()
            }
        }
    }

    private func showEditor(for option: NativeCoreSettings.Option, cellData: ASListPage.Cell, indexPath: IndexPath) {
        let labels = option.choices.map(\.title)
        let value = currentValue(for: option)
        let selectedIndex = option.choices.firstIndex(where: { $0.value == value })
        if option.choices.count <= Self.pickerThreshold {
            OptionsSheetView.show(icon: gameType.coreConfigIcon,
                                  title: option.title,
                                  detail: option.detail,
                                  options: labels,
                                  selectedIndex: selectedIndex) { [weak self] index in
                guard let self, let index, index != selectedIndex else { return }
                self.commitChange(option: option, choice: option.choices[index], cellData: cellData, indexPath: indexPath)
            }
        } else {
            var pickedIndex: Int? = nil
            ASSheetView.show(.init(style: .picker(title: option.title,
                                                  detail: option.detail,
                                                  datas: labels,
                                                  selectedIndex: selectedIndex ?? 0)),
                             action: { action, _ in
                if let pickerValue = action.pickerValue {
                    pickedIndex = pickerValue.index
                }
                return .none
            }, dismiss: { [weak self] in
                guard let self, let pickedIndex, pickedIndex != selectedIndex else { return }
                self.commitChange(option: option, choice: option.choices[pickedIndex], cellData: cellData, indexPath: indexPath)
            })
        }
    }

    private func commitChange(option: NativeCoreSettings.Option, choice: NativeCoreSettings.Choice, cellData: ASListPage.Cell, indexPath: IndexPath) {
        persistChange(key: option.storeKey, value: choice.value)
        listView.updateCellData(cellData.updateNormalChevron(title: choice.title), indexPath: indexPath)
        changeConfigs[option.storeKey] = choice.value
        if gameType == .ps2 {
            PS2CoreSettings.apply([option.storeKey: choice.value], armsx2: defaultCore == 1)
        }
        UIDevice.generateHaptic()
    }

    private func persistChange(key: String, value: String) {
        gameConfigs[key] = value
        if games.count == 1, let game = games.first {
            NativeCoreSettings.storeGameConfigs(gameConfigs, gameId: game.id, defaultCore: defaultCore)
        } else {
            for game in games {
                var stored = NativeCoreSettings.gameConfigs(gameId: game.id, defaultCore: defaultCore)
                stored[key] = value
                NativeCoreSettings.storeGameConfigs(stored, gameId: game.id, defaultCore: defaultCore)
            }
        }
    }

    private func reloadList() {
        listView.updatePage(getListPage())
    }

    private func showMoreMenu() {
        ChevronSheetView.show(icon: gameType.coreConfigIcon,
                              title: gameType.coreConfigTitle,
                              cellOptions: [
                                .iconTitleChevronCell(icon: .symbolImage(R.image.controller_iconSymbols()),
                                                      title: R.string.localizable.moreGamesSetting()),
                                .iconTitleDetailCheckCell(icon: .symbolImage(R.image.category_iconSymbols()),
                                                          title: R.string.localizable.platformDefaultCoreSettings(gameType.localizedShortName),
                                                          isSelected: isGameTypeDefaultConfig()),
                                .iconTitleChevronCell(icon: .symbolImage(R.image.refresh_iconSymbols()),
                                                      title: R.string.localizable.resetGameCoreSettings()),
                                .iconTitleChevronCell(icon: .symbolImage(R.image.refresh_iconSymbols()),
                                                      title: R.string.localizable.resetGameTypeCoreSettings(gameType.localizedShortName))
                              ]) { [weak self] index in
            guard let self, let index else { return }
            if index == 0 {
                self.showMoreGamesSetting()
            } else if index == 1 {
                self.toggleGameTypeDefaultConfig()
            } else if index == 2 {
                self.resetCurrentGamesConfigs()
            } else if index == 3 {
                self.resetGameTypeConfigs()
            }
        }
    }

    private func showMoreGamesSetting() {
        let realm = Database.realm
        let games = realm.objects(Game.self).where({ $0.gameType == self.gameType }).filter {
            !$0.isExternalWiiU && !$0.isExternalPS2 && $0.activeCoreIndex == self.defaultCore
        }
        guard games.count > 0 else {
            UIView.makeToast(message: R.string.localizable.transferPakNoGames())
            return
        }
        let prefference = Prefference.defalut.getGamePrefference(kind: .coreOptions)
        let reference = referenceGameConfigs
        var cells = [[ASListPage.Cell]]()
        for game in games {
            var isSelected = false
            if let key = Prefference.StoreKey.coreOptionsKey(gameId: game.id, defaultCore: defaultCore).key {
                isSelected = NativeCoreSettings.decodeConfigs(prefference?[key]) == reference
            } else if reference.isEmpty {
                isSelected = true
            }
            cells.append([.iconTitleDetailRadioCell(icon: game.gameCoverIcon,
                                                    iconSize: R.Size.ButtonMedium,
                                                    title: game.displayName,
                                                    isSelected: isSelected)])
        }
        var sheetStyle: ASSheet.Style = .simpleList(icon: .symbolImage(R.image.controller_iconSymbols()),
                                                    title: R.string.localizable.moreGamesSetting(),
                                                    detail: .smallText(R.string.localizable.moreGamesSettingDesc(gameType.coreConfigTitle),
                                                                       numberOfLines: 0),
                                                    options: cells)
        ASSheetView.show(.init(style: sheetStyle), action: { [weak self] action, updation in
            guard let self else { return .dismiss() }
            if let normalItemValue = action.listPageValue?.normalItemValue {
                let index = normalItemValue.indexPath.section
                let game = games[index]
                let stored = NativeCoreSettings.gameConfigs(gameId: game.id, defaultCore: self.defaultCore)
                let reference = self.referenceGameConfigs
                let isSelected: Bool
                if stored == reference && !reference.isEmpty {
                    NativeCoreSettings.deleteGameConfigs(gameId: game.id, defaultCore: self.defaultCore)
                    isSelected = false
                } else {
                    NativeCoreSettings.storeGameConfigs(reference, gameId: game.id, defaultCore: self.defaultCore)
                    isSelected = true
                }
                if case let .simpleList(icon, title, detail, options, cancelEnable) = sheetStyle {
                    var cells = options
                    cells[index][0] = normalItemValue.cellData.updateNormalRadio(isSelected: isSelected)
                    sheetStyle = .simpleList(icon: icon, title: title, detail: detail, options: cells, cancelEnable: cancelEnable)
                    updation?(sheetStyle)
                }
                return .none
            }
            return .dismiss(completion: { [weak self] in
                guard let self else { return }
                if self.games.count == 1 {
                    self.loadStoreConfigs()
                }
                self.reloadList()
            })
        })
    }

    private func toggleGameTypeDefaultConfig() {
        if isGameTypeDefaultConfig() {
            NativeCoreSettings.deleteTypeConfigs(gameType: gameType, defaultCore: defaultCore)
            gameTypeConfigs = [:]
        } else {
            let merged = workingConfigs
            guard !merged.isEmpty else { return }
            NativeCoreSettings.storeTypeConfigs(merged, gameType: gameType, defaultCore: defaultCore)
            gameConfigs = [:]
            gameTypeConfigs = merged
        }
        publishCurrentValues()
        reloadList()
    }

    private func resetCurrentGamesConfigs() {
        games.forEach { NativeCoreSettings.deleteGameConfigs(gameId: $0.id, defaultCore: defaultCore) }
        gameConfigs = [:]
        changeConfigs.removeAll()
        publishCurrentValues()
        reloadList()
    }

    private func resetGameTypeConfigs() {
        NativeCoreSettings.deleteTypeConfigs(gameType: gameType, defaultCore: defaultCore)
        let realm = Database.realm
        let allGames = realm.objects(Game.self).where({ $0.gameType == gameType && $0.defaultCore == defaultCore })
        allGames.forEach { NativeCoreSettings.deleteGameConfigs(gameId: $0.id, defaultCore: defaultCore) }
        gameConfigs = [:]
        gameTypeConfigs = [:]
        changeConfigs.removeAll()
        publishCurrentValues()
        reloadList()
    }

    /// Writes the values currently shown, so a running game drops overrides that were just reset.
    private func publishCurrentValues() {
        guard gameType == .ps2 else { return }
        let configs = PS2CoreSettings.merged(armsx2: defaultCore == 1, gameConfigs: gameConfigs, typeConfigs: gameTypeConfigs)
        changeConfigs = configs
        PS2CoreSettings.apply(configs, armsx2: defaultCore == 1)
    }
}

extension NativeCoreConfigsView: ShowableView {
    static func show(game: Game) {
        show(games: [game])
    }

    static func show(games: [Game], hideCompletion: (([String: String]) -> Void)? = nil) {
        guard games.count > 0 else { return }
        Self.show(parameters: games)?.hideCompletion = hideCompletion
    }

    func didHide() {
        hideCompletion?(changeConfigs)
    }
}
