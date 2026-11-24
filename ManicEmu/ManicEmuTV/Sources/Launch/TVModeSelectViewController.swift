//
//  TVModeSelectViewController.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

/// Two entry cards: iPhone / iPad and Apple TV. The focused card scales from 480 to 520.
/// iCloud sync is a switch inside the Apple TV library, not a third library.
final class TVModeSelectViewController: UIViewController {
    private enum Entry: CaseIterable {
        case transfer, local
        
        /// Design symbol. `iphone.case` is newer than the deployment target, so each entry has a fallback.
        var symbolName: String {
            switch self {
            case .transfer: return "iphone.case"
            case .local: return "externaldrive.fill"
            }
        }
        
        var fallbackSymbol: SFSymbol {
            switch self {
            case .transfer: return .iphone
            case .local: return .externaldriveFill
            }
        }
        
        var accent: UIColor {
            switch self {
            case .transfer: return R.Color.Indigo.forceStyle(.light)
            case .local: return R.Color.Green.forceStyle(.light)
            }
        }
        
        var wellColor: UIColor {
            switch self {
            case .transfer: return R.Color.Indigo.forceStyle(.light).withAlphaComponent(0.1)
            case .local: return R.Color.Green.forceStyle(.light).withAlphaComponent(0.1)
            }
        }
        
        var title: String {
            switch self {
            case .transfer: return R.string.localizable.tvModeTransferTitle()
            case .local: return R.string.localizable.tvModeLocalTitle()
            }
        }
        
        var detail: String {
            switch self {
            case .transfer: return R.string.localizable.tvModeTransferDetail()
            case .local: return R.string.localizable.tvModeLocalDetail()
            }
        }
        
        func matches(_ mode: TVStorageMode?) -> Bool {
            switch (self, mode) {
            case (.transfer, .transfer?), (.local, .local?): return true
            default: return false
            }
        }
    }
    
    private let backgroundImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        return view
    }()
    
    private let titleLabel: UILabel = {
        let view = UILabel()
        view.font = UIFont.systemFont(ofSize: 48, weight: .semibold)
        view.textColor = R.Color.LabelPrimary
        view.textAlignment = .center
        view.numberOfLines = 0
        view.text = [R.string.localizable.tvModeSelectWelcome(),
                     R.string.localizable.tvModeSelectTitle()].joined(separator: "\n")
        return view
    }()
    
    private let stackView: UIStackView = {
        let view = UIStackView()
        view.axis = .horizontal
        view.alignment = .fill
        view.distribution = .fillEqually
        view.spacing = 60
        view.clipsToBounds = false
        return view
    }()
    
    private let hintView: UIView = {
        let view = UIView()
        // Yellow copy sits on the dark chip in the design; keep that chip in both appearances.
        view.backgroundColor = R.Color.BackgroundSecondary
        view.clipsToBounds = true
        return view
    }()
    
    private var cards: [Entry: ModeCardView] = [:]
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = R.Color.BackgroundPrimary
        view.clipsToBounds = true
        updateLaunchBackground()
        
        let hintIcon = ASIconView(.symbolImage(R.image.infoFill_iconSymbols(),
                                               weight: .regular,
                                               colors: [R.Color.Yellow.forceStyle(.light)]))
        let hintLabel = UILabel()
        hintLabel.font = UIFont.systemFont(ofSize: 24, weight: .regular)
        hintLabel.textColor = R.Color.Yellow.forceStyle(.light)
        hintLabel.text = R.string.localizable.tvModeReselectHint()
        hintLabel.adjustsFontSizeToFitWidth = true
        hintLabel.minimumScaleFactor = 0.7
        let hintStack = UIStackView(arrangedSubviews: [hintIcon, hintLabel])
        hintStack.axis = .horizontal
        hintStack.alignment = .center
        hintStack.spacing = 8
        hintStack.isLayoutMarginsRelativeArrangement = true
        hintStack.layoutMargins = UIEdgeInsets(top: 16, left: 24, bottom: 16, right: 24)
        hintView.addSubview(hintStack)
        
        view.addSubviews([backgroundImageView, titleLabel, stackView, hintView])
        backgroundImageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        titleLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(94)
            make.centerX.equalToSuperview()
            make.width.lessThanOrEqualToSuperview().offset(-160)
        }
        // Two 480pt cards with a 60pt gap, centered.
        stackView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.equalTo(1020)
            make.height.equalTo(ModeCardView.side)
        }
        hintStack.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        hintIcon.snp.makeConstraints { make in
            make.size.equalTo(28)
        }
        hintView.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.bottom.equalToSuperview().offset(-147)
            make.leading.greaterThanOrEqualToSuperview().offset(80)
            make.trailing.lessThanOrEqualToSuperview().offset(-80)
        }
        
        for entry in Entry.allCases {
            let card = ModeCardView(symbolName: entry.symbolName,
                                    fallback: entry.fallbackSymbol,
                                    accent: entry.accent,
                                    wellColor: entry.wellColor,
                                    title: entry.title,
                                    detail: entry.detail)
            card.onFocusConfirm = { [weak self] in
                self?.select(entry)
                return true
            }
            cards[entry] = card
            stackView.addArrangedSubview(card)
        }
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        hintView.layer.cornerRadius = hintView.bounds.height / 2
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        activateFocusRoot { [weak self] context in
            context.preferredFocusView = { self?.preferredCard }
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        TVTopShelfRouter.modeSelectDidAppear(self)
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        TVTopShelfRouter.modeSelectWillDisappear(self)
    }
    
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        updateLaunchBackground()
    }
    
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let preferredCard { return [preferredCard] }
        return super.preferredFocusEnvironments
    }
    
    /// Dark wallpaper in dark mode, light wallpaper otherwise.
    private func updateLaunchBackground() {
        backgroundImageView.image = traitCollection.userInterfaceStyle == .dark
            ? R.image.tv_launch_bg_dark()
            : R.image.tv_launch_bg()
    }
    
    private var preferredCard: UIView? {
        let lastMode = TVStorage.shared.lastMode
        let entry = Entry.allCases.first { $0.matches(lastMode) } ?? .transfer
        return cards[entry]
    }
    
    private func select(_ entry: Entry) {
        switch entry {
        case .local:
            TVSceneDelegate.enter(mode: .local)
        case .transfer:
            TVTransferPairingView.show { hostId in
                TVSceneDelegate.enter(mode: .transfer(hostId: hostId))
            }
        }
    }
}

/// Resting size is 480. Focus scales uniformly to 520, which is the enlarged card in the design.
private final class ModeCardView: BaseView, Focusable {
    static let side: CGFloat = 480
    static let focusScale: CGFloat = 520 / 480
    
    private let symbolName: String
    private let fallback: SFSymbol
    private let well = IconWellView(side: IconWellView.designSide)
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    
    init(symbolName: String,
         fallback: SFSymbol,
         accent: UIColor,
         wellColor: UIColor,
         title: String,
         detail: String) {
        self.symbolName = symbolName
        self.fallback = fallback
        super.init(frame: .zero)
        isFocusable = true
        focusEffectStyle = .none
        backgroundColor = R.Color.BackgroundSecondary
        layer.cornerRadius = 24
        clipsToBounds = true
        
        addSubview(well)
        well.apply(symbolName: symbolName, fallback: fallback, accent: accent, wellColor: wellColor)
        
        titleLabel.font = UIFont.systemFont(ofSize: 30, weight: .medium)
        titleLabel.textColor = R.Color.LabelPrimary
        titleLabel.text = title
        detailLabel.font = UIFont.systemFont(ofSize: 22, weight: .regular)
        detailLabel.textColor = UIColor { trait in
            R.Color.LabelPrimary.resolvedColor(with: trait).withAlphaComponent(0.5)
        }
        detailLabel.numberOfLines = 0
        detailLabel.text = detail
        addSubviews([titleLabel, detailLabel])
        
        well.snp.makeConstraints { make in
            make.leading.top.equalToSuperview().offset(36)
            make.size.equalTo(IconWellView.designSide)
        }
        titleLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(184)
            make.leading.trailing.equalToSuperview().inset(36)
        }
        detailLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(228)
            make.leading.trailing.equalToSuperview().inset(36)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func didFocus() {
        setFocused(true)
    }
    
    func didUnfocus() {
        setFocused(false)
    }
    
    private func setFocused(_ focused: Bool) {
        let scale = focused ? Self.focusScale : 1
        if focused {
            superview?.bringSubviewToFront(self)
        }
        UIView.animate(withDuration: 0.34,
                       delay: 0,
                       usingSpringWithDamping: 0.8,
                       initialSpringVelocity: 0.4,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        if focused {
            layerBorderColor = R.Color.FocusColor.forceStyle(UIDevice.isDarkMode ? .light : .dark)
            layerBorderWidth = sizeScaled(3)
        } else {
            layerBorderColor = .clear
            layerBorderWidth = 0
        }
    }
}

/// Icon tile from the mode card. Design size is 124; a smaller side scales the corner, border, and symbol.
final class IconWellView: UIView {
    static let designSide: CGFloat = 124
    private static let designCorner: CGFloat = 24
    private static let designBorder: CGFloat = 4
    private static let designSymbol: CGFloat = 60
    
    private let borderLayer = CAShapeLayer()
    private let symbolView = UIImageView()
    enum Outline {
        case roundedRect
        case circle
    }
    
    private var symbolName: String?
    private var fallback: SFSymbol?
    private var outline: Outline = .roundedRect
    private var laidOutSide: CGFloat = 0
    
    init(side: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        clipsToBounds = true
        isOpaque = false
        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.zPosition = 1
        layer.addSublayer(borderLayer)
        symbolView.contentMode = .center
        addSubview(symbolView)
        symbolView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func apply(symbolName: String, fallback: SFSymbol, accent: UIColor, wellColor: UIColor, outline: Outline = .roundedRect) {
        self.symbolName = symbolName
        self.fallback = fallback
        self.outline = outline
        backgroundColor = wellColor
        symbolView.tintColor = accent
        laidOutSide = 0
        setNeedsLayout()
    }
    
    /// Draws this well into the current Top Shelf card context. The card is baked in dark mode.
    func renderMark(in rect: CGRect) {
        bounds = CGRect(origin: .zero, size: rect.size)
        frame = bounds
        overrideUserInterfaceStyle = .dark
        layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        let scale = abs(UIGraphicsGetCurrentContext()?.ctm.a ?? traitCollection.displayScale)
        format.scale = scale > 0 ? scale : 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            layer.render(in: context.cgContext)
        }
        image.draw(in: rect)
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let scale = side / Self.designSide
        borderLayer.lineWidth = Self.designBorder * scale
        let inset = borderLayer.lineWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        borderLayer.frame = bounds
        switch outline {
        case .roundedRect:
            layer.cornerRadius = Self.designCorner * scale
            borderLayer.path = UIBezierPath(roundedRect: rect, cornerRadius: max(0, layer.cornerRadius - inset)).cgPath
        case .circle:
            layer.cornerRadius = side / 2
            borderLayer.path = UIBezierPath(ovalIn: rect).cgPath
        }
        updateBorderColor()
        guard side != laidOutSide else { return }
        laidOutSide = side
        updateSymbol(pointSize: Self.designSymbol * scale)
    }
    
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        updateBorderColor()
    }
    
    private func updateBorderColor() {
        borderLayer.strokeColor = R.Color.Border.resolvedColor(with: traitCollection).cgColor
    }
    
    private func updateSymbol(pointSize: CGFloat) {
        guard let symbolName, let fallback else { return }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        let image = UIImage(systemName: symbolName, withConfiguration: config)
            ?? UIImage(systemSymbol: fallback, withConfiguration: config)
        symbolView.image = image.withRenderingMode(.alwaysTemplate)
    }
}
