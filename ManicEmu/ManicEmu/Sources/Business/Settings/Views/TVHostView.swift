//
//  TVHostView.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

/// Host screen for Apple TV Transfer mode. The server runs only while this sheet is up,
/// which also keeps the user from playing here while the TV writes back.
class TVHostView: BaseView {
    private let codeCard = PairCodeCard()
    private let keepScreenRow = KeepScreenRow()
    private lazy var listPageView = ASListPageView(makeListPage())
    private lazy var newCodeButton = makeBottomButton(title: R.string.localizable.appleTVHostNewCode(),
                                                      titleColor: R.Color.LabelPrimary.forceStyle(.dark),
                                                      background: R.Color.Main) {
        TVHostServer.shared.regeneratePairCode()
    }
    private lazy var disconnectButton = makeBottomButton(title: R.string.localizable.appleTVHostDisconnect(),
                                                         titleColor: R.Color.Main,
                                                         background: R.Color.BackgroundSecondary) { [weak self] in
        self?.hide()
    }
    
    /// Screen stays awake while hosting unless the user turns the switch off.
    private var keepsScreenOn = true
    private var bottomLayoutKey = ""
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [Any] = []
    
    /// Distance from the screen bottom to the lower button. At least the design margin, and never under the home indicator.
    private var bottomMargin: CGFloat {
        max(safeAreaInsets.bottom, R.Size.ContentSpaceHuge)
    }
    
    /// Scroll inset so the last row stays above both buttons: bottom margin, the two buttons, the gap between them, and a gap above the upper button.
    private var bottomButtonsClearance: CGFloat {
        bottomMargin + R.Size.ButtonExtraLarge * 2 + R.Size.ContentSpaceMedium * 2
    }
    
    required init?(parameters: Any...) {
        // Hosting while playing here would let both ends write the same saves.
        guard !PlayViewController.isGaming else { return nil }
        super.init(frame: .zero)
        backgroundColor = R.Color.BackgroundPrimary
        
        keepScreenRow.onChange = { [weak self] isOn in
            self?.keepsScreenOn = isOn
            UIApplication.shared.isIdleTimerDisabled = isOn
        }
        
        addSubview(listPageView)
        addSubview(newCodeButton)
        addSubview(disconnectButton)
        listPageView.backgroundColor = .clear
        listPageView.didActionOccurred = { [weak self] action in
            guard let self, action.normalItemValue?.indexPath == IndexPath(row: 0, section: 2) else { return }
            guard let endpoint = TVHostServer.shared.pairedControllerEndpoint else {
                UIView.makeToast(message: R.string.localizable.tvControllerPairFirst())
                return
            }
            TVControllerViewController.show(in: self.hostingWindowScene, pairedEndpoint: endpoint)
        }
        listPageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        layoutBottomButtons()
        
        TVHostServer.shared.onStateChange = { [weak self] in
            self?.reload()
        }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleDidEnterBackground()
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.startServer()
            self?.applyKeepScreenOn()
        })
        reload()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }
    
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        layoutBottomButtons()
    }
    
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        layoutBottomButtons()
    }
    
    private func controllerCell() -> ASListPage.Cell {
        let size = CGSize(R.Size.ButtonExtraExtraSmall)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            R.Color.Main.setFill()
            let bounds = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: bounds, cornerRadius: R.Size.CornerRadiusMicro).fill()
            let icon = ASIcon.symbolImage(R.image.controller_iconSymbols(), weight: .medium, colors: [.white])
            let inset = (size.width - sizeScaled(12)) / 2
            icon.image(size: sizeScaled(12)).draw(in: bounds.insetBy(dx: inset, dy: inset))
        }
        return .normal([.icon(.image(image)),
                        .title(.largeText(R.string.localizable.tvControllerTitle())),
                        .detail(.extraSmallText(R.string.localizable.tvControllerDetail(),
                                                color: R.Color.LabelSecondary, numberOfLines: 0)),
                        .chevron(.init())], enablePressEffect: true)
    }

    private func makeListPage() -> ASListPage {
        var navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.appleTVHostTitle(),
                                                                 titleIcon: .symbolImage(R.image.tv_iconSymbols()))
        // Disconnect is the only way out, so the navigation has no close button.
        navigation.enableClose = false
        
        let guide = ASListPage.Section(cells: [.custom(codeCard)],
                                       header: .texts([
                                        .init(attributes: .init(text: R.string.localizable.appleTVHostGuide(),
                                                                color: R.Color.LabelSecondary,
                                                                font: R.Font.Subheadline(emphasis: true),
                                                                numberOfLines: 0))
                                       ], pin: false),
                                       decoration: .init(enable: false),
                                       itemLayout: .fixedHeight(PairCodeCard.height))
        let device = ASListPage.Section(cells: [.custom(keepScreenRow)],
                                        header: .defaultHeader(title: R.string.localizable.appleTVHostDevice()),
                                        decoration: .init(enable: false),
                                        itemLayout: .fixedHeight(R.Size.ItemHeightLarge))
        let controller = ASListPage.Section(cells: [controllerCell()],
                                        footer: .texts([
                                            .init(attributes: .init(text: R.string.localizable.appleTVHostKeepConnected(),
                                                                    color: R.Color.LabelTertiary,
                                                                    font: R.Font.Footnote(),
                                                                    numberOfLines: 0),
                                                  textIcons: [.init(icon: .symbolImage(R.image.infoFill_iconSymbols(),
                                                                                       colors: [R.Color.LabelTertiary]),
                                                                    iconSize: 14 / CGFloat(R.Size.LabelIconSizeToFontSizeRatio))])
                                        ], pin: false),
                                        itemLayout: .fixedHeight(R.Size.ItemHeightLarge))
        // Bottom safe area is included in bottomButtonsClearance, so the list must not add it again.
        return ASListPage(navigation: navigation,
                          sections: [guide, device, controller],
                          backgroundColor: .clear,
                          listInsets: .insets(bottom: bottomButtonsClearance),
                          enableSafeAreaBottomInsets: false)
    }
    
    private func makeBottomButton(title: String,
                                  titleColor: UIColor,
                                  background: UIColor,
                                  action: @escaping () -> Void) -> ASButtonView {
        let view = ASButtonView(.extraLarge(title: title,
                                            titleColor: titleColor,
                                            titleAlignment: .center,
                                            background: background))
        view.focusEffectStyle = .roundCorner
        view.didTapButton = action
        return view
    }
    
    private func layoutBottomButtons() {
        let limitedWidth = UIDevice.isPad || UIDevice.isTV || (UIDevice.isPhone && preferredLayoutStyle == .landscape)
        let margin = bottomMargin
        let key = "\(limitedWidth)-\(margin)"
        if key != bottomLayoutKey {
            bottomLayoutKey = key
            disconnectButton.snp.remakeConstraints { make in
                pinBottomButtonWidth(make, limitedWidth: limitedWidth)
                make.height.equalTo(R.Size.ButtonExtraLarge)
                make.bottom.equalToSuperview().inset(margin)
            }
            newCodeButton.snp.remakeConstraints { make in
                pinBottomButtonWidth(make, limitedWidth: limitedWidth)
                make.height.equalTo(R.Size.ButtonExtraLarge)
                make.bottom.equalTo(disconnectButton.snp.top).offset(-R.Size.ContentSpaceMedium)
            }
        }
        updateListBottomInset()
    }
    
    private func pinBottomButtonWidth(_ make: ConstraintMaker, limitedWidth: Bool) {
        if limitedWidth {
            make.width.equalTo(R.Size.ButtonMaxWidth)
            make.centerX.equalToSuperview()
        } else {
            make.leading.trailing.equalTo(safeAreaLayoutGuide).inset(R.Size.ContentSpaceHuge)
        }
    }
    
    private func updateListBottomInset() {
        let bottom = bottomButtonsClearance
        guard listPageView.listInsets.bottom != bottom else { return }
        var insets = listPageView.listInsets
        insets.bottom = bottom
        listPageView.listInsets = insets
    }
    
    private func applyKeepScreenOn() {
        UIApplication.shared.isIdleTimerDisabled = keepsScreenOn
    }
    
    private func startServer() {
        guard !TVHostServer.shared.isRunning else { return }
        do {
            try TVHostServer.shared.start()
        } catch {
            Log.error("TVHost start failed: \(error)")
            UIView.makeToast(message: R.string.localizable.appleTVHostStartFailed())
        }
        reload()
    }
    
    /// Give an in-flight upload time to finish, then stop serving.
    private func handleDidEnterBackground() {
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.finishBackgroundStop()
        }
        waitForWritesThenStop(attempt: 0)
    }
    
    private func waitForWritesThenStop(attempt: Int) {
        if TVHostServer.shared.hasInFlightWrites, attempt < 50 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.waitForWritesThenStop(attempt: attempt + 1)
            }
            return
        }
        finishBackgroundStop()
    }
    
    private func finishBackgroundStop() {
        TVHostServer.shared.stop()
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
    
    private func reload() {
        let server = TVHostServer.shared
        var status = server.isRunning ? R.string.localizable.appleTVHostRunning() : R.string.localizable.appleTVHostStopped()
        if let activity = server.lastActivity {
            status = activity
        }
        codeCard.update(code: displayCode(server.pairCode, running: server.isRunning), status: status)
    }
    
    /// The design shows one space between digits. A stopped host keeps the same six slots.
    private func displayCode(_ code: String, running: Bool) -> String {
        let raw = running && !code.isEmpty ? code : String(repeating: "-", count: ManicTransferProtocol.pairCodeLength)
        return raw.map { String($0) }.joined(separator: " ")
    }
}

extension TVHostView: ShowableView {
    func dataForShow(_ defaultData: ASSheet) -> ASSheet {
        var sheetData = defaultData
        // Leaving only through Disconnect makes sure the server is shut down.
        sheetData.enableGrabber = false
        sheetData.enableTapBackgroundDismiss = false
        sheetData.fullScreenForLandscape = true
        return sheetData
    }
    
    func didShowUp() {
        applyKeepScreenOn()
        startServer()
    }
    
    func didHide() {
        UIApplication.shared.isIdleTimerDisabled = false
        TVHostServer.shared.stop()
        TVHostServer.shared.onStateChange = nil
    }
    
    func preferredFocusView() -> UIView? {
        disconnectButton
    }
}

extension TVHostView: ViewTransition {
    func viewAlongsideTransition() {
        layoutBottomButtons()
    }
}

extension TVHostView {
    /// Pairing code block. Background is drawn here because the section decoration is off.
    private final class PairCodeCard: BaseView {
        static let height = sizeScaled(182)
        
        private let titleLabel = ASLabelView(text: .init(attributes: .init(text: R.string.localizable.appleTVHostPairCode(),
                                                                           color: R.Color.LabelSecondary,
                                                                           font: R.Font.Body(emphasis: true),
                                                                           alignment: .center)))
        private let codeLabel = ASLabelView(text: .init(attributes: .init(text: "",
                                                                          color: R.Color.LabelPrimary,
                                                                          font: UIFont.monospacedDigitSystemFont(ofSize: sizeScaled(48), weight: .semibold),
                                                                          alignment: .center)))
        private let separator = UIView()
        private let statusLabel = ASLabelView(text: .init(attributes: .init(text: "",
                                                                            color: R.Color.LabelTertiary,
                                                                            font: R.Font.Footnote(),
                                                                            alignment: .center,
                                                                            numberOfLines: 2)))
        
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = R.Color.BackgroundSecondary
            layerCornerRadius = R.Size.CornerRadiusLarge
            isUserInteractionEnabled = false
            separator.backgroundColor = R.Color.Border
            
            statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            
            addSubview(titleLabel)
            addSubview(codeLabel)
            addSubview(separator)
            addSubview(statusLabel)
            
            titleLabel.snp.makeConstraints { make in
                make.top.equalToSuperview().offset(sizeScaled(29))
                make.centerX.equalToSuperview()
                make.leading.greaterThanOrEqualToSuperview().inset(R.Size.ContentSpaceMedium)
                make.trailing.lessThanOrEqualToSuperview().inset(R.Size.ContentSpaceMedium)
            }
            codeLabel.snp.makeConstraints { make in
                make.centerX.equalToSuperview()
                make.centerY.equalTo(snp.top).offset(sizeScaled(87.5))
                make.leading.greaterThanOrEqualToSuperview().inset(R.Size.ContentSpaceMedium)
                make.trailing.lessThanOrEqualToSuperview().inset(R.Size.ContentSpaceMedium)
            }
            separator.snp.makeConstraints { make in
                make.leading.trailing.equalToSuperview().inset(R.Size.ContentSpaceSmall)
                make.bottom.equalToSuperview().inset(sizeScaled(49.5))
                make.height.equalTo(sizeScaled(0.5))
            }
            statusLabel.snp.makeConstraints { make in
                make.top.equalToSuperview().offset(sizeScaled(150))
                make.leading.trailing.equalToSuperview().inset(R.Size.ContentSpaceMedium)
            }
        }
        
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        
        func update(code: String, status: String) {
            codeLabel.title = code
            statusLabel.title = status
        }
    }
    
    /// "Keep the screen on" row. The red tile is not a standard list icon, so the row is custom.
    private final class KeepScreenRow: BaseView {
        var onChange: ((Bool) -> Void)?
        
        private let switchView = ASSwitchView(.init(state: .on))
        
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = R.Color.BackgroundSecondary
            layerCornerRadius = R.Size.CornerRadiusLarge
            
            let tile = UIView()
            tile.backgroundColor = R.Color.Main
            tile.layerCornerRadius = R.Size.CornerRadiusMicro
            tile.isUserInteractionEnabled = false
            
            let icon = ASIconView(.symbol(.sunMaxFill,
                                          weight: .medium,
                                          colors: [R.Color.LabelPrimary.forceStyle(.dark)]))
            icon.sizeStyle = .fixSize(CGSize(sizeScaled(12)))
            icon.isUserInteractionEnabled = false
            
            let title = ASLabelView(text: .largeText(R.string.localizable.appleTVHostKeepScreenOn()))
            title.setContentHuggingPriority(.defaultLow, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            
            addSubview(tile)
            tile.addSubview(icon)
            addSubview(title)
            addSubview(switchView)
            
            tile.snp.makeConstraints { make in
                make.leading.equalToSuperview().inset(R.Size.ContentSpaceSmall)
                make.centerY.equalToSuperview()
                make.size.equalTo(R.Size.ButtonExtraExtraSmall)
            }
            icon.snp.makeConstraints { make in
                make.center.equalToSuperview()
                make.size.equalTo(sizeScaled(12))
            }
            switchView.snp.makeConstraints { make in
                make.trailing.equalToSuperview().inset(R.Size.ContentSpaceSmall)
                make.centerY.equalToSuperview()
            }
            title.snp.makeConstraints { make in
                make.leading.equalTo(tile.snp.trailing).offset(R.Size.ContentSpaceExtraSmall)
                make.trailing.equalTo(switchView.snp.leading).offset(-R.Size.ContentSpaceSmall)
                make.centerY.equalToSuperview()
            }
            
            switchView.didValueChange = { [weak self] isOn in
                self?.onChange?(isOn)
            }
        }
        
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }
}
