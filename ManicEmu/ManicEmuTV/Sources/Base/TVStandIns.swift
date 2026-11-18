//
//  TVStandIns.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import SnapKit
import CoreImage

/// tvOS has no UISwitch. Same-name stand-in so shared settings cells compile unchanged.
/// Select toggles the value and sends `.valueChanged`, like a tap on iOS.
class UISwitch: UIControl {
    var onTintColor: UIColor? {
        didSet { updateAppearance() }
    }

    var thumbTintColor: UIColor? {
        didSet { updateAppearance() }
    }

    var isOn: Bool = false {
        didSet { setNeedsLayout(); updateAppearance() }
    }

    private let trackView = UIView()
    private let thumbView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        trackView.isUserInteractionEnabled = false
        thumbView.isUserInteractionEnabled = false
        addSubview(trackView)
        addSubview(thumbView)
        // FocusKit's default primary action sends touchUpInside to controls.
        addTarget(self, action: #selector(toggleFromPrimaryAction), for: .touchUpInside)
        updateAppearance()
    }

    /// Matches the iOS switch size so shared Auto Layout constraints fit.
    override var intrinsicContentSize: CGSize { CGSize(width: 51, height: 31) }

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    func setOn(_ on: Bool, animated: Bool) {
        guard animated else {
            isOn = on
            return
        }
        UIView.animate(withDuration: 0.2) {
            self.isOn = on
            self.layoutIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        trackView.frame = bounds
        trackView.layer.cornerRadius = bounds.height / 2
        let inset: CGFloat = 2
        let side = max(0, bounds.height - inset * 2)
        let x = isOn ? bounds.width - inset - side : inset
        thumbView.frame = CGRect(x: x, y: inset, width: side, height: side)
        thumbView.layer.cornerRadius = side / 2
    }

    private func updateAppearance() {
        trackView.backgroundColor = isOn ? (onTintColor ?? R.Color.Main) : UIColor.gray.withAlphaComponent(0.4)
        thumbView.backgroundColor = thumbTintColor ?? .white
        alpha = isEnabled ? 1 : 0.5
    }

    @objc private func toggleFromPrimaryAction() {
        guard isEnabled else { return }
        setOn(!isOn, animated: true)
        sendActions(for: .valueChanged)
    }
}

/// tvOS has no UISlider. Same-name stand-in; values change through FocusKit left/right commands
/// (`enableFocusAdjustment`), which already send `.valueChanged` and `.touchUpInside`.
class UISlider: UIControl {
    var minimumValue: Float = 0 {
        didSet { setNeedsLayout() }
    }

    var maximumValue: Float = 1 {
        didSet { setNeedsLayout() }
    }

    var value: Float = 0 {
        didSet {
            let clamped = min(max(value, minimumValue), maximumValue)
            if clamped != value { value = clamped }
            setNeedsLayout()
        }
    }

    var isContinuous = true

    var minimumTrackTintColor: UIColor? {
        didSet { minimumTrackView.backgroundColor = minimumTrackTintColor ?? R.Color.Main }
    }

    var maximumTrackTintColor: UIColor? {
        didSet { maximumTrackView.backgroundColor = maximumTrackTintColor ?? UIColor.gray.withAlphaComponent(0.4) }
    }

    var thumbTintColor: UIColor? {
        didSet { thumbView.backgroundColor = thumbTintColor ?? .white }
    }

    private let maximumTrackView = UIView()
    private let minimumTrackView = UIView()
    private let thumbView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        for view in [maximumTrackView, minimumTrackView, thumbView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        maximumTrackView.backgroundColor = UIColor.gray.withAlphaComponent(0.4)
        minimumTrackView.backgroundColor = R.Color.Main
        thumbView.backgroundColor = .white
    }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 31) }

    func setValue(_ value: Float, animated: Bool) {
        guard animated else {
            self.value = value
            return
        }
        UIView.animate(withDuration: 0.2) {
            self.value = value
            self.layoutIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let trackHeight: CGFloat = 4
        let thumbSide = min(bounds.height, 24)
        let usable = max(0, bounds.width - thumbSide)
        let range = maximumValue - minimumValue
        let ratio = range > 0 ? CGFloat((value - minimumValue) / range) : 0
        let trackY = (bounds.height - trackHeight) / 2
        maximumTrackView.frame = CGRect(x: 0, y: trackY, width: bounds.width, height: trackHeight)
        maximumTrackView.layer.cornerRadius = trackHeight / 2
        let thumbX = usable * ratio
        minimumTrackView.frame = CGRect(x: 0, y: trackY, width: thumbX + thumbSide / 2, height: trackHeight)
        minimumTrackView.layer.cornerRadius = trackHeight / 2
        thumbView.frame = CGRect(x: thumbX, y: (bounds.height - thumbSide) / 2, width: thumbSide, height: thumbSide)
        thumbView.layer.cornerRadius = thumbSide / 2
    }
}

// Closures' UISwitch / UISlider helpers are iOS-only; mirror them for the stand-ins.
extension UISwitch {
    @discardableResult
    func onChange(handler: @escaping (_ value: Bool) -> Void) -> Self {
        on(.valueChanged) { control, _ in
            guard let control = control as? UISwitch else { return }
            handler(control.isOn)
        }
        return self
    }
}

extension UISlider {
    @discardableResult
    func onChange(handler: @escaping (_ value: Float) -> Void) -> Self {
        on(.valueChanged) { control, _ in
            guard let control = control as? UISlider else { return }
            handler(control.value)
        }
        return self
    }
}

/// tvOS has no UIPickerView. Single-column stand-in that shows the rows around the selection;
/// FocusKit up/down commands move the selection through `selectRow(_:inComponent:animated:)`.
class UIPickerView: UIView {
    private var components: [[String]] = []
    private var selectedRows: [Int: Int] = [:]
    private var didSelect: ((_ element: String, _ component: Int, _ row: Int) -> Void)?
    private let stackView = UIStackView()
    private let visibleRowCount = 5

    override init(frame: CGRect) {
        super.init(frame: frame)
        stackView.axis = .vertical
        stackView.distribution = .fillEqually
        stackView.isUserInteractionEnabled = false
        addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @discardableResult
    func addComponents(_ strings: [[String]],
                       didSelect: @escaping (_ element: String, _ component: Int, _ row: Int) -> Void) -> Self {
        components = strings
        self.didSelect = didSelect
        reloadRows()
        return self
    }

    func selectedRow(inComponent component: Int) -> Int {
        selectedRows[component] ?? 0
    }

    func selectRow(_ row: Int, inComponent component: Int, animated: Bool) {
        guard components.indices.contains(component), components[component].indices.contains(row) else { return }
        selectedRows[component] = row
        if animated {
            UIView.transition(with: stackView, duration: 0.15, options: .transitionCrossDissolve) {
                self.reloadRows()
            }
        } else {
            reloadRows()
        }
    }

    private func reloadRows() {
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let rows = components.first else { return }
        let selected = selectedRow(inComponent: 0)
        let half = visibleRowCount / 2
        for offset in -half...half {
            let label = UILabel()
            label.textAlignment = .center
            let index = selected + offset
            if rows.indices.contains(index) {
                label.text = rows[index]
            }
            if offset == 0 {
                label.font = R.Font.Headline(emphasis: true)
                label.textColor = R.Color.LabelPrimary
            } else {
                label.font = R.Font.Body()
                label.textColor = R.Color.LabelSecondary.withAlphaComponent(abs(offset) == 1 ? 0.8 : 0.4)
            }
            stackView.addArrangedSubview(label)
        }
    }
}

extension UIScrollView {
    /// tvOS scroll views never page; lets shared code read and reset paging unchanged.
    var isPagingEnabled: Bool {
        get { false }
        set {}
    }
}

/// tvOS has no WebKit. Same-name stand-in for ASWebView: shows the page as a QR code so it opens on iPhone or iPad.
class ASWebView: BaseView {
    private var url: URL
    private let showClose: Bool
    private var hideCompletion: (() -> Void)? = nil

    private lazy var navigationView: ASNavigationView = {
        var navigation = ASListPage.Navigation.defaultNavigation(title: url.host)
        navigation.enableClose = showClose
        let view = ASNavigationView(navigation)
        view.didTapClose = { [weak self] in
            self?.hide()
        }
        return view
    }()

    private let qrImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.layer.magnificationFilter = .nearest
        view.backgroundColor = .white
        view.layer.cornerRadius = R.Size.CornerRadiusMedium
        view.clipsToBounds = true
        return view
    }()

    private let hintLabel: UILabel = {
        let label = UILabel()
        label.font = R.Font.Headline()
        label.textColor = R.Color.LabelPrimary
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = R.string.localizable.tvScanToOpen()
        return label
    }()

    private let urlLabel: UILabel = {
        let label = UILabel()
        label.font = R.Font.Footnote()
        label.textColor = R.Color.LabelSecondary
        label.textAlignment = .center
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }()

    required init?(parameters: Any...) {
        var searchGame: Game? = nil
        if let url = parameters.compactMap({ $0 as? URL }).first {
            self.url = url
        } else if let game = parameters.compactMap({ $0 as? Game }).first {
            self.url = R.URLs.MobyGames
            searchGame = game
        } else {
            return nil
        }
        self.showClose = parameters.compactMap({ $0 as? Bool }).first ?? true
        super.init(frame: .zero)

        addSubview(navigationView)
        navigationView.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(R.Size.ContentSpaceLarge)
            make.leading.trailing.equalTo(safeAreaLayoutGuide)
            make.height.equalTo(R.Size.NavigationHeight)
        }

        let stackView = UIStackView(arrangedSubviews: [qrImageView, hintLabel, urlLabel])
        stackView.axis = .vertical
        stackView.alignment = .center
        stackView.spacing = R.Size.ContentSpaceLarge
        addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.leading.greaterThanOrEqualToSuperview().offset(R.Size.ContentSpaceHuge)
            make.trailing.lessThanOrEqualToSuperview().offset(-R.Size.ContentSpaceHuge)
        }
        qrImageView.snp.makeConstraints { make in
            make.size.equalTo(320)
        }

        if let searchGame {
            UIView.makeLoading()
            MobyGamesKit.getGameInfoUrl(game: searchGame) { [weak self] url in
                UIView.hideLoading()
                self?.load(url)
            }
        } else {
            load(url)
        }
    }

    convenience init(url: URL = R.URLs.ManicHome, showClose: Bool = true) {
        self.init(parameters: url, showClose)!
    }

    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func load(_ url: URL) {
        self.url = url
        urlLabel.text = url.absoluteString
        qrImageView.image = Self.qrImage(for: url)
    }

    private static func qrImage(for url: URL) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(url.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

extension ASWebView: ShowableView {
    static func show(url: URL, showClose: Bool = true, hideCompletion: (() -> Void)? = nil) {
        Self.show(parameters: url, showClose)?.hideCompletion = hideCompletion
    }

    static func show(searchGame: Game) {
        Self.show(parameters: searchGame)
    }

    func dataForShow(_ defaultData: ASSheet) -> ASSheet {
        var sheetData = defaultData
        sheetData.fullScreenForLandscape = true
        return sheetData
    }

    func didHide() {
        hideCompletion?()
    }
}

/// tvOS has no WebKit, so the WebView cores (jGenesis, J2ME, Ruffle) never run there.
/// One inert stand-in keeps the shared PlayViewController and core bridges compiling unchanged.
class TVWebCoreStandIn: UIView {
    var didFinishedInit: (() -> Void)? = nil
    var onExit: (() -> Void)? = nil
    var isPaused: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
    }

    init(coreType: J2MECoreType) {
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func openFile(filePath: String) {}
    func openFile(filePath: String, savePath: String?) {}
    func openSegaCdFile(filePath: String, americasBiosPath: String?, japanBiosPath: String?, europeBiosPath: String?) {}
    func openJar(filePath: String, savePath: String?, screenSize: J2MESize, rotation: Bool, completion: ((Bool) -> Void)? = nil) {
        completion?(false)
    }
    func reset() {}
    func reset(screenSize: J2MESize, rotation: Bool, completion: ((Bool) -> Void)? = nil) {
        completion?(false)
    }
    func save(to path: String, completion: ((_ isSuccess: Bool) -> Void)? = nil) {
        completion?(false)
    }
    func saveState(completion: ((_ data: Data?) -> Void)? = nil) {
        completion?(nil)
    }
    func loadSaveState(path: String, completion: ((_ isSuccess: Bool) -> Void)? = nil) {
        completion?(false)
    }
    func pressButton(_ button: JGenesisButton, pressed: Bool, player: Int = 1) {}
    func pressButton(_ button: J2MEButton, pressed: Bool) {}
    func pressButton(_ key: FLASHKey, pressed: Bool) {}
    func setMute(_ mute: Bool) {}
    func snapShot() -> UIImage? { nil }
    func fastForward(speed: Float) {}
    func pause() {}
    func resume() {}
    func setScaleMode(_ scale: GameOption.ScreenScaling) {}
}

typealias JGenesisView = TVWebCoreStandIn
typealias J2MEView = TVWebCoreStandIn
typealias RuffleView = TVWebCoreStandIn
