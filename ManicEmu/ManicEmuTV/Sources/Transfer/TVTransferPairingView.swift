//
//  TVTransferPairingView.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import ProHUD

/// Transfer host picker, shown with the shared sheet list.
/// A saved host connects only when its service answers. Nearby devices pair with the six-digit code.
final class TVTransferPairingView {
    private enum Row {
        case connect(Int)
        case nearby(Int)
    }
    
    private static let sheetIdentifier = "TVTransferPairing"
    private static var active: TVTransferPairingView?
    
    private let browser = TVTransferBrowser()
    private let completion: (String) -> Void
    private var discovered: [TVTransferClient.DiscoveredHost] = []
    private var publishedPaired: [TVTransferClient.HostRecord] = []
    private var publishedDiscovered: [TVTransferClient.DiscoveredHost] = []
    /// Nearby rows actually shown. A host already in the paired list is left out.
    private var publishedNearby: [TVTransferClient.DiscoveredHost] = []
    private var isProbing = false
    /// Parallel to the visible sections. Indices point into the published host arrays.
    private var rows: [[Row]] = []
    private var sheetReady = false
    private var didDeliver = false
    private var selectedHostId: String?
    /// Nearby host chosen for the code page. The list closes before that page opens.
    private var codeHost: TVTransferClient.DiscoveredHost?
    private var openingCode = false
    private weak var codeController: TVTransferCodeViewController?
    /// ProHUD's default is dark until ThemeManager runs. Hold the previous value only for this picker.
    private var previousInterfaceStyle: UIUserInterfaceStyle?
    private var didRestoreInterfaceStyle = false
    
    /// Present the picker. `completion` receives the host id once a host is paired or picked.
    static func show(completion: @escaping (String) -> Void) {
        active?.abandon()
        let session = TVTransferPairingView(completion: completion)
        active = session
        session.begin()
    }
    
    private init(completion: @escaping (String) -> Void) {
        self.completion = completion
    }
    
    /// Drop a session that is being replaced. Its dismiss must not run `completion`.
    private func abandon() {
        didDeliver = true
        openingCode = false
        sheetReady = false
        browser.stop()
        restoreInterfaceStyle()
        codeController?.cancelCallbacks()
        codeController?.dismiss(animated: false)
        codeController = nil
        Sheet.find(identifier: Self.sheetIdentifier).forEach { $0.pop() }
    }
    
    private func begin() {
        useWindowInterfaceStyle()
        publishedPaired = TVTransferClient.shared.pairedHosts
        browser.onUpdate = { [weak self] hosts in
            self?.discovered = hosts
            self?.refreshList()
        }
        ASSheetView.show(.init(style: .listPage(makeListPage())),
                         identifier: Self.sheetIdentifier,
                         action: { [weak self] action, _ in
            if action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            return self?.handleList(action) ?? .none
        }, showSuccess: { [weak self] _ in
            guard let self else { return }
            self.sheetReady = true
            self.browser.start()
            self.refreshList()
        }, dismiss: { [weak self] in
            self?.handleDismiss()
        })
    }
    
    /// Bonjour can repeat the same names with a new endpoint. Reload only when the rows would change,
    /// but keep the latest endpoint so the next pairing attempt uses the current address.
    private func refreshList() {
        guard sheetReady else { return }
        let paired = TVTransferClient.shared.pairedHosts
        let discovered = self.discovered
        let changed = paired.map(\.hostId) != publishedPaired.map(\.hostId)
            || paired.map(\.hostName) != publishedPaired.map(\.hostName)
            || paired.map(\.deviceModel) != publishedPaired.map(\.deviceModel)
            || paired.map(\.appVersion) != publishedPaired.map(\.appVersion)
            || discovered.map(\.name) != publishedDiscovered.map(\.name)
            || discovered.map(\.deviceModel) != publishedDiscovered.map(\.deviceModel)
            || discovered.map(\.appVersion) != publishedDiscovered.map(\.appVersion)
            || discovered.map(\.hostId) != publishedDiscovered.map(\.hostId)
        publishedPaired = paired
        publishedDiscovered = discovered
        guard changed else { return }
        ASSheetView.updateListPage(makeListPage(), identifier: Self.sheetIdentifier)
    }
    
    private func makeListPage() -> ASListPage {
        var sections: [ASListPage.Section] = []
        var rows: [[Row]] = []
        
        sections.append(ASListPage.Section(header: .texts([
            .mediumText(R.string.localizable.tvTransferPairGuide(),
                        color: R.Color.LabelSecondary,
                        numberOfLines: 0)
        ], pin: false),
                                           decoration: .init(enable: false)))
        rows.append([])
        
        if !publishedPaired.isEmpty {
            var cells: [ASListPage.Cell] = []
            var sectionRows: [Row] = []
            for index in publishedPaired.indices {
                let host = publishedPaired[index]
                let presentation = pairedPresentation(host)
                cells.append(pairedCell(title: presentation.title, detail: presentation.detail))
                sectionRows.append(.connect(index))
            }
            sections.append(ASListPage.Section(cells: cells,
                                               header: .defaultHeader(title: R.string.localizable.tvTransferPairedHosts())))
            rows.append(sectionRows)
        }
        
        let nearbyHosts = nearbyNotAlreadyPaired()
        publishedNearby = nearbyHosts
        // Every discovered host is already saved, so Nearby has nothing of its own to show.
        if nearbyHosts.isEmpty && !publishedDiscovered.isEmpty {
            self.rows = rows
            return ASListPage(navigation: .defaultNavigation(title: R.string.localizable.tvTransferPairTitle(),
                                                             titleIcon: .symbol(.iphone)),
                              sections: sections,
                              backgroundColor: .clear,
                              pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
        }
        var nearby = ASListPage.Section(cells: nearbyHosts.map { host in
            let presentation = hostPresentation(name: host.name, model: host.deviceModel, version: host.appVersion)
            return .iconTitleDetailChevronCell(icon: .symbol(.iphone),
                                               title: presentation.title,
                                               detail: presentation.detail)
        }, header: .defaultHeader(title: R.string.localizable.tvTransferNearbyHosts()))
        if nearbyHosts.isEmpty && publishedDiscovered.isEmpty {
            nearby.footer = .texts([
                .smallText(R.string.localizable.tvTransferSearching(),
                           color: R.Color.LabelTertiary,
                           numberOfLines: 0)
            ], pin: false)
            nearby.decoration.enable = false
        }
        sections.append(nearby)
        rows.append(nearbyHosts.indices.map { .nearby($0) })
        
        self.rows = rows
        return ASListPage(navigation: .defaultNavigation(title: R.string.localizable.tvTransferPairTitle(),
                                                         titleIcon: .symbol(.iphone)),
                          sections: sections,
                          backgroundColor: .clear,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
    }
    
    private func handleList(_ action: ASSheet.Action) -> ASSheetView.ActionResult {
        guard let item = action.listPageValue?.normalItemValue,
              rows.indices.contains(item.indexPath.section),
              rows[item.indexPath.section].indices.contains(item.indexPath.row) else {
            return .none
        }
        switch rows[item.indexPath.section][item.indexPath.row] {
        case .connect(let index):
            guard publishedPaired.indices.contains(index) else { return .none }
            let host = publishedPaired[index]
            // The trailing button forgets. Selecting the cell connects.
            if item.subActions?.itemStyle.buttonValue != nil {
                confirmForget(host)
                return .none
            }
            connectPaired(host)
        case .nearby(let index):
            guard publishedNearby.indices.contains(index) else { return .none }
            // Stop discovery now. The code page opens only after this sheet has finished closing.
            codeHost = publishedNearby[index]
            openingCode = true
            sheetReady = false
            browser.stop()
            return .dismiss()
        }
        return .none
    }
    
    /// One row: device info, a delete button, and a chevron. Selecting the row connects.
    private func pairedCell(title: String, detail: String?) -> ASListPage.Cell {
        var styles: [ASListPage.Cell.Style] = [
            .icon(.symbol(.iphone), iconSize: .fixSize(CGSize(R.Size.ButtonExtraExtraSmall))),
            .title(.largeText(title))
        ]
        if let detail {
            styles.append(.detail(.extraSmallText(detail, color: R.Color.LabelSecondary)))
        }
        styles.append(.button(.iconOnly(icon: .symbol(.trash, colors: [R.Color.Main]),
                                        iconSize: CGSize(R.Size.ButtonExtraExtraSmall))))
        styles.append(.chevron(.init()))
        return .normal(styles)
    }
    
    /// A saved host is not listed again under Nearby, even when Bonjour still sees it.
    private func nearbyNotAlreadyPaired() -> [TVTransferClient.DiscoveredHost] {
        let pairedIds = Set(publishedPaired.map(\.hostId))
        let pairedNames = Set(publishedPaired.map(\.hostName))
        return publishedDiscovered.filter { host in
            if !host.hostId.isEmpty {
                return !pairedIds.contains(host.hostId)
            }
            return !pairedNames.contains(host.name)
        }
    }
    
    /// Enter the library only when this saved host is actually serving.
    private func connectPaired(_ host: TVTransferClient.HostRecord) {
        guard !isProbing, !didDeliver else { return }
        isProbing = true
        UIView.makeLoading()
        TVTransferClient.shared.probe(hostId: host.hostId) { [weak self] result in
            UIView.hideLoading()
            guard let self else { return }
            self.isProbing = false
            guard self.sheetReady, !self.didDeliver else { return }
            switch result {
            case .success:
                self.finish(hostId: host.hostId)
            case .failure(let error):
                UIView.makeToast(message: error.message)
            }
        }
    }
    
    /// Title is the marketing name advertised by the host. Detail is `Manic EMU vX.X.X`.
    private func hostPresentation(name: String, model: String, version: String) -> (title: String, detail: String?) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = model.isEmpty ? name : model
        let detail = version.isEmpty ? nil : "\(R.Config.AppName) v\(version)"
        return (title, detail)
    }
    
    /// A host paired before this field existed still has a Bonjour name. Use the live TXT when it matches.
    private func pairedPresentation(_ host: TVTransferClient.HostRecord) -> (title: String, detail: String?) {
        var model = host.deviceModel
        var version = host.appVersion
        if model.isEmpty, let nearby = publishedDiscovered.first(where: { $0.name == host.hostName }) {
            model = nearby.deviceModel
            if version.isEmpty {
                version = nearby.appVersion
            }
        }
        return hostPresentation(name: host.hostName, model: model, version: version)
    }
    
    private func confirmForget(_ host: TVTransferClient.HostRecord) {
        UIView.makeAlert(title: pairedPresentation(host).title,
                         detail: R.string.localizable.tvTransferForgetConfirm(),
                         confirmTitle: R.string.localizable.tvTransferForgetHost(),
                         confirmAction: { [weak self] in
            TVTransferClient.shared.forget(hostId: host.hostId)
            self?.refreshList()
        })
    }
    
    /// The sheet's disappear callback runs after the close animation.
    private func presentCodePage(for host: TVTransferClient.DiscoveredHost) {
        releaseSheetAppearance()
        guard let presenter = topPresenter() else {
            returnToHostList()
            return
        }
        let page = TVTransferCodeViewController(host: host)
        codeController = page
        page.modalPresentationStyle = .fullScreen
        page.modalTransitionStyle = .crossDissolve
        page.onCancel = { [weak self] in
            guard let self else { return }
            self.codeController = nil
            self.returnToHostList()
        }
        page.onPaired = { [weak self] hostId in
            self?.codeController = nil
            self?.completeTransfer(hostId: hostId)
        }
        presenter.present(page, animated: true)
    }
    
    private func returnToHostList() {
        codeHost = nil
        openingCode = false
        begin()
    }
    
    private func completeTransfer(hostId: String) {
        guard !didDeliver else { return }
        didDeliver = true
        selectedHostId = hostId
        sheetReady = false
        browser.stop()
        restoreInterfaceStyle()
        if Self.active === self {
            Self.active = nil
        }
        completion(hostId)
    }
    
    private func topPresenter() -> UIViewController? {
        var controller = TVSceneDelegate.applicationWindow?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }
    
    private func finish(hostId: String) {
        guard !didDeliver else { return }
        selectedHostId = hostId
        sheetReady = false
        browser.stop()
        Sheet.find(identifier: Self.sheetIdentifier).forEach { $0.pop() }
    }
    
    /// Sheet windows copy `AppContext.overrideUserInterfaceStyle` when they are created.
    /// ThemeManager has not applied the saved appearance yet, so match the app window for this visit.
    private func useWindowInterfaceStyle() {
        guard case .none = previousInterfaceStyle else { return }
        previousInterfaceStyle = AppContext.overrideUserInterfaceStyle
        let style = TVSceneDelegate.applicationWindow?.overrideUserInterfaceStyle ?? .unspecified
        AppContext.overrideUserInterfaceStyle = style
    }
    
    private func restoreInterfaceStyle() {
        guard !didRestoreInterfaceStyle, let previousInterfaceStyle else { return }
        didRestoreInterfaceStyle = true
        AppContext.overrideUserInterfaceStyle = previousInterfaceStyle
    }
    
    /// The code page is not a sheet, so give the saved appearance back before it appears.
    private func releaseSheetAppearance() {
        restoreInterfaceStyle()
        previousInterfaceStyle = nil
        didRestoreInterfaceStyle = false
    }
    
    private func handleDismiss() {
        sheetReady = false
        browser.stop()
        if openingCode, let host = codeHost {
            openingCode = false
            presentCodePage(for: host)
            return
        }
        restoreInterfaceStyle()
        guard !didDeliver else {
            if Self.active === self {
                Self.active = nil
            }
            return
        }
        didDeliver = true
        if Self.active === self {
            Self.active = nil
        }
        if let selectedHostId {
            completion(selectedHostId)
        }
    }
}

/// Full-screen pairing code entry. Layout numbers are the 1920×1080 design.
final class TVTransferCodeViewController: UIViewController {
    var onCancel: (() -> Void)?
    var onPaired: ((String) -> Void)?
    
    private let submitPair: (String, @escaping (Result<TVTransferClient.HostRecord, TVTransferClient.TransferError>) -> Void) -> Void
    private var code = ""
    private var isPairing = false
    private var didEnd = false
    private var digitLabels: [UILabel] = []
    private var keys: [CodeKeyView] = []
    
    private static let guideColor = UIColor(red: 143 / 255, green: 143 / 255, blue: 146 / 255, alpha: 1)
    private static let boxColor = UIColor(red: 238 / 255, green: 238 / 255, blue: 238 / 255, alpha: 1)
    fileprivate static let keyColor = UIColor(red: 199 / 255, green: 198 / 255, blue: 204 / 255, alpha: 1)
    private static let digitColor = UIColor(red: 18 / 255, green: 18 / 255, blue: 18 / 255, alpha: 1)
    
    init(host: TVTransferClient.DiscoveredHost) {
        submitPair = { code, completion in
            TVTransferClient.shared.pair(with: host, code: code, completion: completion)
        }
        super.init(nibName: nil, bundle: nil)
    }
    
    /// Re-enter the code for the host this Apple TV is already using.
    init(repairingCurrentHost: Void) {
        submitPair = { code, completion in
            TVTransferClient.shared.repair(code: code, completion: completion)
        }
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    /// Called when this page is removed without the user backing out.
    func cancelCallbacks() {
        didEnd = true
        onCancel = nil
        onPaired = nil
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        
        let background = UIImageView(image: R.image.tv_launch_bg_dark())
        background.contentMode = .scaleAspectFill
        background.clipsToBounds = true
        
        let titleLabel = UILabel()
        titleLabel.font = UIFont.systemFont(ofSize: 48, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.text = R.string.localizable.tvTransferPairTitle()
        
        let steps = UIStackView(arrangedSubviews: [
            stepRow(symbol: "1.circle.fill", text: R.string.localizable.tvTransferCodeStepOpen()),
            stepRow(symbol: "2.circle.fill", text: R.string.localizable.tvTransferCodeStepSettings()),
            stepRow(symbol: "3.circle.fill", text: R.string.localizable.tvTransferCodeStepEnter())
        ])
        steps.axis = .vertical
        steps.alignment = .leading
        steps.spacing = 0
        
        let boxes = digitBoxes()
        let keypad = makeKeypad()
        
        view.addSubviews([background, titleLabel, steps, boxes, keypad])
        background.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        titleLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(129)
            make.centerX.equalToSuperview()
        }
        steps.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(210)
            make.leading.equalTo(view.snp.centerX).offset(-273)
        }
        boxes.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(450)
            make.centerX.equalToSuperview()
            make.height.equalTo(180)
        }
        keypad.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(750)
            make.leading.equalTo(view.snp.centerX).offset(-323)
        }
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pushFocusContext { [weak self] context in
            context.autoFocusOnActivate = true
            context.preferredFocusView = { self?.keys.first }
        }
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        popFocusContext()
    }
    
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !didEnd else { return }
        didEnd = true
        onCancel?()
    }
    
    private func stepRow(symbol: String, text: String) -> UIView {
        let font = UIFont.systemFont(ofSize: 30, weight: .regular)
        let icon = UIImageView(image: UIImage(systemName: symbol,
                                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .regular)))
        icon.tintColor = Self.guideColor
        icon.contentMode = .scaleAspectFit
        let label = UILabel()
        label.font = font
        label.textColor = Self.guideColor
        label.text = text
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = (" " as NSString).size(withAttributes: [.font: font]).width
        icon.snp.makeConstraints { make in
            make.size.equalTo(30)
        }
        row.snp.makeConstraints { make in
            make.height.equalTo(40)
        }
        return row
    }
    
    private func digitBoxes() -> UIView {
        func group(range: Range<Int>) -> UIStackView {
            let stack = UIStackView()
            stack.axis = .horizontal
            stack.spacing = 24
            stack.alignment = .fill
            for _ in range {
                let box = UIView()
                box.backgroundColor = Self.boxColor
                box.layer.cornerRadius = 12
                box.clipsToBounds = true
                let label = UILabel()
                label.font = UIFont.systemFont(ofSize: 72, weight: .medium)
                label.textColor = Self.digitColor
                label.textAlignment = .center
                box.addSubview(label)
                label.snp.makeConstraints { make in
                    make.edges.equalToSuperview()
                }
                box.snp.makeConstraints { make in
                    make.width.equalTo(100)
                    make.height.equalTo(180)
                }
                digitLabels.append(label)
                stack.addArrangedSubview(box)
            }
            return stack
        }
        let row = UIStackView(arrangedSubviews: [group(range: 0..<3), group(range: 3..<6)])
        row.axis = .horizontal
        row.alignment = .fill
        row.spacing = 60
        return row
    }
    
    private func makeKeypad() -> UIStackView {
        let font = UIFont.systemFont(ofSize: 48, weight: .medium)
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = (String(repeating: " ", count: 3) as NSString).size(withAttributes: [.font: font]).width
        let digits = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        for digit in digits {
            let key = CodeKeyView(kind: .digit(digit))
            key.onPress = { [weak self] in self?.insert(digit) }
            keys.append(key)
            row.addArrangedSubview(key)
        }
        let delete = CodeKeyView(kind: .delete)
        delete.onPress = { [weak self] in self?.deleteLast() }
        keys.append(delete)
        row.addArrangedSubview(delete)
        let fourSpaces = (String(repeating: " ", count: 4) as NSString).size(withAttributes: [.font: font]).width
        if let zero = keys.dropLast().last {
            row.setCustomSpacing(fourSpaces, after: zero)
        }
        return row
    }
    
    private func insert(_ digit: String) {
        guard !isPairing, code.count < ManicTransferProtocol.pairCodeLength else { return }
        code.append(digit)
        renderDigits()
        if code.count == ManicTransferProtocol.pairCodeLength {
            submit()
        }
    }
    
    private func deleteLast() {
        guard !isPairing, !code.isEmpty else { return }
        code.removeLast()
        renderDigits()
    }
    
    private func renderDigits() {
        for (index, label) in digitLabels.enumerated() {
            guard index < code.count else {
                label.text = nil
                continue
            }
            let character = code[code.index(code.startIndex, offsetBy: index)]
            label.text = String(character)
        }
    }
    
    private func submit() {
        guard !isPairing else { return }
        isPairing = true
        UIView.makeLoading()
        submitPair(code) { [weak self] result in
            UIView.hideLoading()
            guard let self, !self.didEnd else { return }
            self.isPairing = false
            switch result {
            case .success(let record):
                self.didEnd = true
                self.dismiss(animated: true) {
                    self.onPaired?(record.hostId)
                }
            case .failure(let error):
                self.code = ""
                self.renderDigits()
                UIView.makeToast(message: error.message)
            }
        }
    }
}

/// One key on the code page. Idle color matches the design; focus only lightens it.
private final class CodeKeyView: UIView, Focusable {
    enum Kind {
        case digit(String)
        case delete
    }
    
    var onPress: (() -> Void)?
    
    private let label = UILabel()
    private let iconView = UIImageView()
    private static let idle = TVTransferCodeViewController.keyColor
    
    init(kind: Kind) {
        super.init(frame: .zero)
        isFocusable = true
        focusEffectStyle = .none
        switch kind {
        case .digit(let value):
            label.font = UIFont.systemFont(ofSize: 48, weight: .medium)
            label.textColor = Self.idle
            label.text = value
            label.textAlignment = .center
            addSubview(label)
            label.snp.makeConstraints { make in
                make.edges.equalToSuperview()
            }
        case .delete:
            let config = UIImage.SymbolConfiguration(pointSize: 48, weight: .medium)
            iconView.image = UIImage(systemName: "delete.left.fill", withConfiguration: config)
            iconView.tintColor = Self.idle
            iconView.contentMode = .scaleAspectFit
            addSubview(iconView)
            iconView.snp.makeConstraints { make in
                make.edges.equalToSuperview()
                make.size.equalTo(48)
            }
        }
        onFocusConfirm = { [weak self] in
            self?.onPress?()
            return true
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override var intrinsicContentSize: CGSize {
        if iconView.image != nil {
            return CGSize(width: 48, height: 48)
        }
        return label.intrinsicContentSize
    }
    
    func didFocus() {
        setFocused(true)
    }
    
    func didUnfocus() {
        setFocused(false)
    }
    
    private func setFocused(_ focused: Bool) {
        let color: UIColor = focused ? .white : Self.idle
        label.textColor = color
        iconView.tintColor = color
        let scale: CGFloat = focused ? 1.12 : 1
        UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }
}
