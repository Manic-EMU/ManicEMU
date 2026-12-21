//
//  TVControllerSkinPicker.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import RealmSwift

/// Value snapshots keep Realm objects out of collection view callbacks.
struct TVControllerSkin {
    let id: String
    let skin: ControllerSkin
    let traits: ControllerSkin.Traits
    let subtitle: String?

    static var platforms: [GameType] { System.allGameTypes.filter { !$0.externalType } }

    private static var preferences: [String: String] {
        Settings.defalut.getExtra(key: ExtraKey.tvControllerSkins.rawValue) as? [String: String] ?? [:]
    }

    static func platform(for traits: ControllerSkin.Traits) -> GameType {
        let values = preferences
        let saved = values[traits.orientation.rawValue] ?? values["platform"]
        let types = platforms
        return types.first { $0.rawValue == saved } ?? types.first ?? .gba
    }

    private static func key(_ platform: GameType, _ traits: ControllerSkin.Traits) -> String {
        platform.rawValue + "." + traits.orientation.rawValue
    }

    func select(for platform: GameType, traits: ControllerSkin.Traits) {
        var values = Self.preferences
        values[traits.orientation.rawValue] = platform.rawValue
        values[Self.key(platform, traits)] = id
        Settings.defalut.updateExtra(key: ExtraKey.tvControllerSkins.rawValue, value: values)
    }

    /// A missing download or a skin for another device must not overwrite the synced choice.
    static func choices(for platform: GameType, traits: ControllerSkin.Traits, selectedOnly: Bool) -> [TVControllerSkin] {
        let saved = preferences[key(platform, traits)] ?? "default"
        var choices = [TVControllerSkin]()
        if !selectedOnly || saved != "default" {
            let compatible = platform.reuseSkinGameType
            let records = Database.realm.objects(Skin.self).where { !$0.isDeleted }
            for record in records {
                guard record.skinType != .default, !record.isKeyboardSkin,
                      record.gameType == platform || (record.skinType == .import && compatible.contains(record.gameType)) else { continue }
                // Bundled file hashes change between releases. Imported files have stable synced IDs.
                let id = record.skinType == .import ? record.id : record.identifier
                guard (!selectedOnly || id == saved), record.isFileExtsts,
                      var skin = record.controllerSkin else { continue }
                skin.isPlayCase = record.skinType == .playcase
                guard let supported = skin.supportedTraits(for: traits),
                      !skin.isPlayCase || supported == traits else { continue }
                choices.append(.init(id: id, skin: skin, traits: supported,
                                     subtitle: record.gameType == platform ? nil : record.gameType.localizedShortName))
                if selectedOnly { return choices }
            }
        }
        if let skin = ControllerSkin.standardControllerSkin(for: platform),
           let supported = skin.supportedTraits(for: traits) {
            choices.insert(.init(id: "default", skin: skin, traits: supported, subtitle: nil), at: 0)
        }
        return choices
    }

    static func selectedID(for platform: GameType, traits: ControllerSkin.Traits) -> String {
        preferences[key(platform, traits)] ?? "default"
    }
}

final class TVControllerSkinPicker: BaseViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private var platform: GameType
    private var traits: ControllerSkin.Traits
    private var skins = [TVControllerSkin]()
    private var selectedID = ""
    private let navigation = ASNavigationView(.init())
    private let segment = ASSegmentView(.textSegment(titles: [
        R.string.localizable.skinSegmentPortraitTitle(),
        R.string.localizable.skinSegmentLandscapeTitle()
    ]))
    private let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private let empty = ASLabelView(text: .mediumText(R.string.localizable.tvControllerNoSkin(),
                                                     color: R.Color.LabelSecondary, numberOfLines: 0))
    var onSelection: (() -> Void)?

    init(traits: ControllerSkin.Traits) {
        self.traits = traits
        platform = TVControllerSkin.platform(for: traits)
        super.init(fullScreen: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(navigation)
        view.addSubview(segment)
        view.addSubview(grid)
        view.addSubview(empty)
        navigation.snp.makeConstraints { make in
            make.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
            make.height.equalTo(R.Size.NavigationHeight)
        }
        segment.snp.makeConstraints { make in
            make.top.equalTo(navigation.snp.bottom).offset(R.Size.ContentSpaceSmall)
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide).inset(R.Size.ContentSpaceMedium)
            make.height.equalTo(R.Size.ItemHeightExtraSmall)
        }
        grid.snp.makeConstraints { make in
            make.top.equalTo(segment.snp.bottom).offset(R.Size.ContentSpaceMedium)
            make.leading.trailing.bottom.equalTo(view.safeAreaLayoutGuide).inset(R.Size.ContentSpaceMedium)
        }
        empty.snp.makeConstraints { make in
            make.center.equalTo(grid)
            make.width.lessThanOrEqualTo(grid)
        }
        navigation.didTapClose = { [weak self] in self?.dismiss(animated: true) }
        navigation.didTapTitle = { [weak self] in self?.choosePlatform() }
        segment.index = traits.orientation == .portrait ? 0 : 1
        segment.didSelectIndex = { [weak self] index in
            guard let self else { return }
            self.traits.orientation = index == 0 ? .portrait : .landscape
            self.platform = TVControllerSkin.platform(for: self.traits)
            self.reload()
        }
        grid.backgroundColor = .clear
        grid.register(cellWithClass: SkinCollectionViewCell.self)
        grid.dataSource = self
        grid.delegate = self
        reload()
    }

    private func choosePlatform() {
        let types = TVControllerSkin.platforms
        let cells = types.map { $0.listCell(appending: .radio(.init(isSelected: $0 == platform))) }
        OptionsSheetView.show(icon: .symbolImage(R.image.controller_iconSymbols()),
                              title: R.string.localizable.changeGameType(),
                              cellOptions: cells, groupTogether: true) { [weak self] index in
            guard let self, let index, types.indices.contains(index) else { return }
            self.platform = types[index]
            self.reload()
        }
    }

    private func reload() {
        let title = platform.localizedShortName
        let icon = ASText.Icon(icon: .symbolImage(R.image.chevronUpdown_iconSymbols()), position: UInt(title.count))
        navigation.navigation = .init(title: .init(attributes: .init(text: title, font: R.Font.Headline(emphasis: true)),
                                                   textIcons: [icon]),
                                      detail: .extraSmallText(R.string.localizable.tvControllerChangeSkin()))
        skins = TVControllerSkin.choices(for: platform, traits: traits, selectedOnly: false)
        selectedID = TVControllerSkin.selectedID(for: platform, traits: traits)
        if !skins.contains(where: { $0.id == selectedID }) { selectedID = "default" }
        empty.isHidden = !skins.isEmpty
        grid.collectionViewLayout.invalidateLayout()
        grid.reloadData()
        grid.setContentOffset(.zero, animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        skins.count
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let portrait = traits.orientation == .portrait
        let width = max(1, grid.bounds.width)
        let columns = max(1, floor(width / (portrait ? 150 : 300)))
        let gap = (collectionViewLayout as? UICollectionViewFlowLayout)?.minimumInteritemSpacing ?? 0
        let itemWidth = floor((width - gap * (columns - 1)) / columns)
        let screen = view.window?.screen.bounds.size ?? R.Size.ApplicationWindowSize
        let ratio = screen.maxDimension / max(1, screen.minDimension)
        return CGSize(width: itemWidth, height: portrait ? itemWidth * ratio : itemWidth / ratio)
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withClass: SkinCollectionViewCell.self, for: indexPath)
        let item = skins[indexPath.item]
        cell.setData(controllerSkin: item.skin, traits: item.traits, subscriptTitle: item.subtitle,
                     isEditMode: false, isUsing: item.id == selectedID, isEditable: false, selectionOnly: true)
        cell.accessibilityLabel = item.skin.name
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard skins.indices.contains(indexPath.item) else { return }
        skins[indexPath.item].select(for: platform, traits: traits)
        dismiss(animated: true, completion: onSelection)
    }
}
