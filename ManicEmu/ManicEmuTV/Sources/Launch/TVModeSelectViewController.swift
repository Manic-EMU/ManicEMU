//
//  TVModeSelectViewController.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import CloudKit

/// Three entry cards: iPhone / iPad, Apple TV, iCloud. The focused card scales from 480 to 520.
final class TVModeSelectViewController: UIViewController {
    private enum Entry: CaseIterable {
        case transfer, local, iCloud
        
        /// Design symbol. `iphone.case` is newer than the deployment target, so each entry has a fallback.
        var symbolName: String {
            switch self {
            case .transfer: return "iphone.case"
            case .local: return "externaldrive.fill"
            case .iCloud: return "icloud.fill"
            }
        }
        
        var fallbackSymbol: SFSymbol {
            switch self {
            case .transfer: return .iphone
            case .local: return .externaldriveFill
            case .iCloud: return .icloudFill
            }
        }
        
        /// Nil draws the brand gradient instead of a flat tint.
        var accent: UIColor? {
            switch self {
            case .transfer: return R.Color.Indigo.forceStyle(.light)
            case .local: return R.Color.Green.forceStyle(.light)
            case .iCloud: return nil
            }
        }
        
        var wellColor: UIColor {
            switch self {
            case .transfer: return R.Color.Indigo.forceStyle(.light).withAlphaComponent(0.1)
            case .local: return R.Color.Green.forceStyle(.light).withAlphaComponent(0.1)
            case .iCloud: return R.Color.BackgroundTertiary
            }
        }
        
        var title: String {
            switch self {
            case .transfer: return R.string.localizable.tvModeTransferTitle()
            case .local: return R.string.localizable.tvModeLocalTitle()
            case .iCloud: return R.string.localizable.tvModeICloudTitle()
            }
        }
        
        var detail: String {
            switch self {
            case .transfer: return R.string.localizable.tvModeTransferDetail()
            case .local: return R.string.localizable.tvModeLocalDetail()
            case .iCloud: return R.string.localizable.tvModeICloudDetail()
            }
        }
        
        func matches(_ mode: TVStorageMode?) -> Bool {
            switch (self, mode) {
            case (.transfer, .transfer?), (.local, .local?), (.iCloud, .iCloud?): return true
            default: return false
            }
        }
    }
    
    /// Result of the last CloudKit account check; nil until the first probe returns.
    private(set) static var iCloudAccountAvailable: Bool?
    
    /// Ask CloudKit for the account state; `completion` runs on main.
    static func probeICloud(completion: (() -> Void)? = nil) {
        CKContainer.default().accountStatus { status, _ in
            DispatchQueue.main.async {
                iCloudAccountAvailable = status == .available
                completion?()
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
        // 480 cards, 60pt gaps. Centers sit 540pt apart, matching the design at 1920×1080.
        stackView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.equalTo(1560)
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
        case .iCloud:
            enterICloudIfAllowed()
        }
    }
    
    /// iCloud needs membership, a CloudKit account and iCloud Drive.
    private func enterICloudIfAllowed() {
        guard PurchaseManager.isMember else {
            present(PurchaseViewController(), animated: true)
            return
        }
        let check = {
            guard Self.iCloudAccountAvailable == true,
                  FileManager.default.ubiquityIdentityToken != nil else {
                UIView.makeAlert(title: R.string.localizable.tvModeICloudTitle(),
                                 detail: R.string.localizable.tvModeICloudUnavailable(),
                                 cancelTitle: R.string.localizable.confirmTitle())
                return
            }
            TVSceneDelegate.enter(mode: .iCloud)
        }
        if Self.iCloudAccountAvailable == true {
            check()
        } else {
            // The account may have been added since launch.
            UIView.makeLoading()
            Self.probeICloud {
                UIView.hideLoading()
                check()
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
    private let symbolView = UIImageView()
    private let gradientSymbol = GradientSymbolView()
    private let well = IconWellView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    
    init(symbolName: String,
         fallback: SFSymbol,
         accent: UIColor?,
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
        
        well.backgroundColor = wellColor
        addSubview(well)
        symbolView.contentMode = .center
        symbolView.tintColor = accent
        gradientSymbol.isHidden = accent != nil
        symbolView.isHidden = accent == nil
        if accent == nil {
            gradientSymbol.symbolName = symbolName
            gradientSymbol.fallback = fallback
        } else {
            symbolView.image = makeSymbolImage().withRenderingMode(.alwaysTemplate)
        }
        well.addSubviews([symbolView, gradientSymbol])
        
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
            make.size.equalTo(124)
        }
        symbolView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        gradientSymbol.snp.makeConstraints { make in
            make.edges.equalToSuperview()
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
    
    private func makeSymbolImage() -> UIImage {
        let config = UIImage.SymbolConfiguration(pointSize: 60, weight: .medium)
        if let image = UIImage(systemName: symbolName, withConfiguration: config) {
            return image
        }
        return UIImage(systemSymbol: fallback, withConfiguration: config)
    }
}

/// Icon tile: 124pt, 24pt corners, 4pt border drawn fully inside the bounds.
private final class IconWellView: UIView {
    private let borderLayer = CAShapeLayer()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 24
        clipsToBounds = true
        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 4
        borderLayer.zPosition = 1
        layer.addSublayer(borderLayer)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = borderLayer.lineWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: rect, cornerRadius: max(0, layer.cornerRadius - inset)).cgPath
        updateBorderColor()
    }
    
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        updateBorderColor()
    }
    
    private func updateBorderColor() {
        borderLayer.strokeColor = R.Color.Border.resolvedColor(with: traitCollection).cgColor
    }
}

/// `icloud.fill` masked by the design gradient (indigo → purple → red → orange, 85.35°).
private final class GradientSymbolView: UIView {
    var symbolName = "icloud.fill"
    var fallback: SFSymbol = .icloudFill
    
    private let gradientLayer = CAGradientLayer()
    private let maskLayer = CALayer()
    private var renderedSize: CGSize = .zero
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let colors = [R.Color.Indigo, R.Color.Purple, R.Color.Red, R.Color.Orange].map {
            $0.forceStyle(.light).cgColor
        }
        gradientLayer.colors = colors
        gradientLayer.locations = [0, 0.35127, 0.64889, 1]
        let points = Self.gradientPoints(angle: 85.35)
        gradientLayer.startPoint = points.0
        gradientLayer.endPoint = points.1
        layer.addSublayer(gradientLayer)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
        guard bounds.width > 1, bounds.size != renderedSize else { return }
        renderedSize = bounds.size
        let config = UIImage.SymbolConfiguration(pointSize: 60, weight: .medium)
        let image = UIImage(systemName: symbolName, withConfiguration: config)
            ?? UIImage(systemSymbol: fallback, withConfiguration: config)
        let symbol = image.withTintColor(.black, renderingMode: .alwaysOriginal)
        let renderer = UIGraphicsImageRenderer(size: bounds.size)
        let maskImage = renderer.image { _ in
            let origin = CGPoint(x: (bounds.width - symbol.size.width) / 2,
                                 y: (bounds.height - symbol.size.height) / 2)
            symbol.draw(at: origin)
        }
        maskLayer.frame = bounds
        maskLayer.contentsScale = maskImage.scale
        maskLayer.contents = maskImage.cgImage
        gradientLayer.mask = maskLayer
    }
    
    /// CSS `linear-gradient` angle: 0° points up and increases clockwise.
    private static func gradientPoints(angle: CGFloat) -> (CGPoint, CGPoint) {
        let radians = angle * .pi / 180
        let dx = sin(radians)
        let dy = -cos(radians)
        let tx = abs(dx) > 0.0001 ? 0.5 / abs(dx) : .greatestFiniteMagnitude
        let ty = abs(dy) > 0.0001 ? 0.5 / abs(dy) : .greatestFiniteMagnitude
        let reach = min(tx, ty)
        return (CGPoint(x: 0.5 - dx * reach, y: 0.5 - dy * reach),
                CGPoint(x: 0.5 + dx * reach, y: 0.5 + dy * reach))
    }
}
