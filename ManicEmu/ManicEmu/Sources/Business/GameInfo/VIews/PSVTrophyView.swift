//
//  PSVTrophyView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/12/3.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit

/// One Vita game's trophies: a summary of what is unlocked, then each trophy.
class PSVTrophyView: BaseView {
    private let game: Game
    private var hideCompletion: (() -> Void)?
    private var summary = PSVTrophyList.empty
    
    private lazy var listView: ASListPageView = {
        let view = ASListPageView(getListPage())
        view.didActionOccurred = { [weak self] action in
            if action.navigationValue?.isTapClose == true {
                self?.hide()
            }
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
        loadTrophies()
    }
    
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private var titleID: String { game.psvTitleID }
    
    private func loadTrophies() {
        let titleID = titleID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = PSVEmulatorBridge.trophies(for: titleID)
            DispatchQueue.main.async {
                guard let self else { return }
                self.summary = summary
                self.listView.updatePage(self.getListPage())
            }
        }
    }
    
    private func getListPage() -> ASListPage {
        var navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.psvTrophies(),
                                                                 titleIcon: .symbolImage(R.image.customTrophy()))
        navigation.enableClose = true
        var section = ASListPage.Section(cells: summary.trophies.map(trophyCell))
        section.itemLayout = .fixedHeight(R.Size.ItemHeightExtraLarge)
        return ASListPage(navigation: navigation,
                          top: (view: PSVTrophyHeaderView(summary: summary), layout: .fixedHeight(144), pin: true),
                          sections: [section],
                          backgroundColor: .clear,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
    }
    
    private func trophyCell(_ trophy: PSVTrophyList.Trophy) -> ASListPage.Cell {
        let locked = !trophy.unlocked
        let titleColor = locked ? R.Color.LabelTertiary : R.Color.LabelPrimary
        let detailColor = locked ? R.Color.LabelTertiary : R.Color.LabelSecondary
        let artwork = presented(trophy.icon ?? gradeImage(trophy.grade), locked: locked)
        let badge = presented(gradeImage(trophy.grade), locked: locked)
        var styles = [ASListPage.Cell.Style]()
        if let artwork {
            styles.append(.icon(.image(artwork, cornerStyle: .radius(R.Size.CornerRadiusMicro)),
                                iconSize: .fixSize(CGSize(R.Size.ButtonSmall))))
        }
        styles.append(.title(.largeText(trophy.name, color: titleColor)))
        if !trophy.detail.isEmpty {
            styles.append(.detail(.extraSmallText(trophy.detail, color: detailColor)))
        }
        if let badge {
            var button = ASButton.smallIconButton(icon: .image(badge), background: .clear)
            button.state = .disabled
            styles.append(.button(button))
        }
        return .normal(styles, enablePressEffect: false)
    }
    
    private func gradeImage(_ grade: Int) -> UIImage? {
        switch grade {
        case 1: return R.image.trophy_platinum()
        case 2: return R.image.trophy_gold()
        case 3: return R.image.trophy_silver()
        case 4: return R.image.trophy_bronze()
        default: return nil
        }
    }
    
    private func presented(_ image: UIImage?, locked: Bool) -> UIImage? {
        guard let image else { return nil }
        guard locked else { return image }
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size), blendMode: .normal, alpha: 0.35)
        }
    }
}

private final class PSVTrophyHeaderView: UIView {
    init(summary: PSVTrophyList) {
        super.init(frame: .zero)
        
        let containerView = UIView()
        addSubview(containerView)
        containerView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(R.Size.ContentSpaceMedium)
            make.top.bottom.equalToSuperview().inset(R.Size.ContentSpaceSmall)
        }
        containerView.layerCornerRadius = R.Size.CornerRadiusMedium
        
        let backgroundImageView = UIImageView(image: R.image.retro_unlock_bg())
        backgroundImageView.contentMode = .scaleToFill
        containerView.addSubview(backgroundImageView)
        backgroundImageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        
        
        let title = UILabel()
        title.font = R.Font.LargeTitle(emphasis: true)
        title.textColor = R.Color.Yellow
        title.text = R.string.localizable.psvTrophiesUnlocked(summary.unlocked, summary.total)
        
        let grades = UIStackView(arrangedSubviews: [
            gradeItem(image: R.image.trophy_platinum(), count: summary.platinum),
            gradeItem(image: R.image.trophy_gold(), count: summary.gold),
            gradeItem(image: R.image.trophy_silver(), count: summary.silver),
            gradeItem(image: R.image.trophy_bronze(), count: summary.bronze)
        ])
        grades.axis = .horizontal
        grades.alignment = .center
        grades.spacing = R.Size.ContentSpaceMedium
        
        let column = UIStackView(arrangedSubviews: [title, grades])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = R.Size.ContentSpaceSmall
        containerView.addSubview(column)
        column.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.equalToSuperview().inset(R.Size.ContentSpaceHuge)
            make.bottom.equalToSuperview().inset(R.Size.ContentSpaceMedium)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func gradeItem(image: UIImage?, count: Int) -> UIStackView {
        let icon = UIImageView(image: image)
        icon.contentMode = .scaleAspectFit
        icon.snp.makeConstraints { make in
            make.size.equalTo(R.Size.ButtonSizeAccessory)
        }
        let label = ASLabelView(text: .largeText("\(count)"))
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = R.Size.PaddingMedium
        return row
    }
}

extension PSVTrophyView: ShowableView {
    static func show(game: Game, hideCompletion: (() -> Void)? = nil) {
        Self.show(parameters: game)?.hideCompletion = hideCompletion
    }
    
    func didHide() {
        hideCompletion?()
    }
}
