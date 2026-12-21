//
//  TVControllerViewController.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import AVFoundation
import Network

final class TVControllerViewController: BaseViewController {
    private var browser: NWBrowser?
    private var devices: [(name: String, endpoint: NWEndpoint)] = []
    private var link: TVControllerLink?
    private var connected = false
    private enum Handshake { case connecting, verifying, waitingForApproval }
    private var handshake = Handshake.connecting
    private var pairedEndpoint: NWEndpoint?
    private var previousIdleTimer: Bool?
    private var observers = [NSObjectProtocol]()
    private var controller: ControllerView?
    private var appliedTraits: ControllerSkin.Traits?
    private var screenCenter = CGPoint(x: 0.5, y: 0.5)
    private var buttonOffset = CGPoint.zero
    private var mapping = [String: Int]()
    private var pressed = [String: UInt8]()
    private var sent = TVControllerLink.neutral
    private let change = controlButton(icon: R.image.skin_iconSymbols(), title: R.string.localizable.tvControllerChangeSkin())
    private let close = controlButton(icon: R.image.close_iconSymbols(), title: R.string.localizable.tvControllerClose())
    private let buttons = UIStackView()
    private let list = ASListPageView(.init(navigation: .defaultNavigation(
        title: R.string.localizable.tvControllerTitle(), titleIcon: .symbolImage(R.image.controller_iconSymbols())),
        enableSafeAreaTopInsets: true, enableSafeAreaLeftInsets: true, enableSafeAreaRightInsets: true))

    private static func controlButton(icon: UIImage?, title: String) -> ASButtonView {
        let size = sizeScaled(CGSize(width: 96, height: 68))
        var button = ASButton.quickButton(icon: .symbolImage(icon, colors: [.white]), title: title,
                                          titleColor: .white, titleFont: R.Font.Footnote(emphasis: true),
                                          titleAlignment: .center, titlePosition: .down,
                                          background: R.Color.BackgroundSecondary.forceStyle(.dark),
                                          sizeStyle: .fixSize(size, insets: .init(top: 10, left: 4, bottom: 10, right: 4)))
        button.cornerStyle = .radius(R.Size.CornerRadiusMedium)
        let view = ASButtonView(button)
        view.snp.makeConstraints { make in make.size.equalTo(size) }
        view.accessibilityLabel = title
        return view
    }

    static func show(in scene: UIWindowScene?, pairedEndpoint: NWEndpoint? = nil) {
        guard let presenter = topViewController(in: scene), !(presenter is TVControllerViewController) else { return }
        let controller = TVControllerViewController(fullScreen: true)
        controller.pairedEndpoint = pairedEndpoint
        presenter.present(controller, animated: true)
    }

    override var prefersStatusBarHidden: Bool { connected }
    override var prefersHomeIndicatorAutoHidden: Bool { connected }

    override func viewDidLoad() {
        super.viewDidLoad()
        enableBackgroundMask = false
        view.backgroundColor = .black
        view.addSubview(list)
        list.snp.makeConstraints { make in make.edges.equalToSuperview() }
        list.didActionOccurred = { [weak self] action in
            guard let self else { return }
            if action.navigationValue?.isTapClose == true {
                self.dismiss(animated: true)
            } else if let row = action.normalItemValue?.indexPath.row, self.devices.indices.contains(row), self.link == nil {
                self.connect(self.devices[row].endpoint)
            }
        }

        buttons.spacing = R.Size.ContentSpaceMedium
        buttons.addArrangedSubview(change)
        buttons.addArrangedSubview(close)
        buttons.isHidden = true
        view.addSubview(buttons)
        buttons.snp.makeConstraints { make in make.center.equalToSuperview() }
        change.didTapButton = { [weak self] in self?.chooseSkin() }
        close.didTapButton = { [weak self] in self?.dismiss(animated: true) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        BackgroundMusicKit.shared.setTVController(self, visible: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            BackgroundMusicKit.shared.setTVController(self, visible: false)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if observers.isEmpty, let scene = view.window?.windowScene {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: UIScene.willDeactivateNotification, object: scene, queue: .main) { [weak self] _ in
                self?.removeSkin()
            })
            observers.append(center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: scene, queue: .main) { [weak self] _ in
                self?.stop()
            })
            observers.append(center.addObserver(forName: UIScene.didActivateNotification, object: scene, queue: .main) { [weak self] _ in
                self?.resume()
            })
        }
        resume()
    }

    private func resume() {
        if connected {
            view.setNeedsLayout()
        } else if browser == nil, link == nil {
            if let pairedEndpoint {
                connect(pairedEndpoint)
            } else {
                browse()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { stop() }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        browser?.cancel()
        if let previousIdleTimer { UIApplication.shared.isIdleTimerDisabled = previousIdleTimer }
    }

    private func stop() {
        browser?.cancel()
        browser = nil
        removeSkin()
        link?.disconnected = nil
        link?.close()
        link = nil
        setConnected(false)
    }

    //MARK: - Discovery and session

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: TVControllerLink.service, domain: nil), using: .tcp)
        self.browser = browser
        devices = []
        updateList()
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, self.browser === browser else { return }
            switch state {
            case .failed, .waiting:
                self.updateList(R.string.localizable.tvControllerNetwork())
            case .ready:
                self.updateList()
            default: break
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self, let browser, self.browser === browser else { return }
            self.devices = results.compactMap { result -> (String, NWEndpoint)? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return (name, result.endpoint)
            }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
            self.updateList()
        }
        browser.start(queue: .main)
    }

    private func updateList(_ message: String? = nil) {
        let detail = message ?? (devices.isEmpty ? R.string.localizable.tvControllerSearch() : R.string.localizable.tvControllerDetail())
        list.sections = [.init(cells: devices.map { .iconTitleChevronCell(icon: .symbol(.appletv), title: $0.name) },
                               header: .texts([.mediumText(detail, color: R.Color.LabelSecondary, numberOfLines: 0)], pin: false))]
    }

    private func connect(_ endpoint: NWEndpoint) {
        browser?.cancel()
        browser = nil
        updateList(R.string.localizable.tvTransferStatusConnecting())
        handshake = .connecting
        let link = TVControllerLink(NWConnection(to: endpoint, using: TVControllerLink.parameters))
        self.link = link
        link.disconnected = { [weak self] in
            guard let self else { return }
            let message: String
            if self.connected {
                message = R.string.localizable.tvControllerDisconnected()
            } else if self.handshake == .waitingForApproval {
                message = R.string.localizable.tvControllerNotApproved()
            } else {
                message = R.string.localizable.tvControllerFailed()
            }
            self.stop()
            if self.pairedEndpoint != nil {
                self.presentingViewController?.dismiss(animated: true) { UIView.makeToast(message: message) }
            } else {
                self.presentedViewController?.dismiss(animated: true)
                self.browse()
                UIView.makeToast(message: message)
            }
        }
        link.received = { [weak self, weak link] kind, payload in
            guard let self, let link else { return }
            guard !self.connected else { return link.close() }
            switch kind {
            case .challenge where self.handshake == .connecting:
                self.handshake = .verifying
                link.respond(to: payload, paired: self.pairedEndpoint != nil)
            case .waiting where self.handshake == .verifying:
                self.handshake = .waitingForApproval
                link.awaitApproval()
                self.updateList(R.string.localizable.tvControllerWaiting())
            case .accepted where self.handshake != .connecting:
                link.activate()
                self.setConnected(true)
            default: link.close()
            }
        }
        link.start()
    }

    private func setConnected(_ value: Bool) {
        connected = value
        list.isHidden = value
        buttons.isHidden = !value
        if value {
            previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        } else if let previousIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
            self.previousIdleTimer = nil
        }
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        view.setNeedsLayout()
    }

    //MARK: - Skin

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard connected, let window = view.window, window.windowScene?.activationState == .foregroundActive else { return }
        var traits = ControllerSkin.Traits.defaults(for: window)
        traits.orientation = view.bounds.width > view.bounds.height ? .landscape : .portrait
        if appliedTraits == traits {
            updateButtonPosition()
            return
        }
        removeSkin()
        appliedTraits = traits
        let platform = TVControllerSkin.platform(for: traits)
        guard let item = TVControllerSkin.choices(for: platform, traits: traits, selectedOnly: true).first,
              let aspect = item.skin.aspectRatio(for: item.traits), aspect.width > 0, aspect.height > 0,
              (aspect.width / aspect.height).isFinite else {
            UIView.makeToast(message: R.string.localizable.tvControllerNoSkin())
            return
        }
        let pad = ControllerView()
        pad.allowTouchScreen = false
        pad.overrideControllerSkinTraits = item.traits
        pad.controllerSkin = item.skin
        pad.addReceiver(self, inputMapping: nil)
        controller = pad
        mapping = Self.inputMapping(for: platform)
        view.insertSubview(pad, belowSubview: buttons)
        pad.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.lessThanOrEqualToSuperview()
            make.height.lessThanOrEqualToSuperview()
            make.width.equalTo(pad.snp.height).multipliedBy(aspect.width / aspect.height)
            make.width.equalToSuperview().priority(.high)
        }
        let screen = item.skin.screens(for: item.traits)?.first?.outputFrame
        screenCenter = CGPoint(x: screen?.midX ?? 0.5, y: screen?.midY ?? 0.5)
        buttons.snp.remakeConstraints { make in
            make.center.equalToSuperview().priority(.high)
            make.leading.top.greaterThanOrEqualTo(view.safeAreaLayoutGuide)
            make.trailing.bottom.lessThanOrEqualTo(view.safeAreaLayoutGuide)
        }
        updateButtonPosition()
    }

    private func updateButtonPosition() {
        guard let pad = controller, let skin = pad.controllerSkin, let traits = pad.controllerSkinTraits,
              let aspect = skin.aspectRatio(for: traits), !view.bounds.isEmpty else { return }
        let frame = AVMakeRect(aspectRatio: aspect, insideRect: view.bounds)
        let offset = CGPoint(x: frame.width * (screenCenter.x - 0.5), y: frame.height * (screenCenter.y - 0.5))
        guard offset.x.isFinite, offset.y.isFinite, offset != buttonOffset else { return }
        buttonOffset = offset
        buttons.snp.updateConstraints { make in
            make.centerX.equalToSuperview().offset(offset.x).priority(.high)
            make.centerY.equalToSuperview().offset(offset.y).priority(.high)
        }
    }

    private func chooseSkin() {
        guard let appliedTraits else { return }
        releaseInputs()
        let picker = TVControllerSkinPicker(traits: appliedTraits)
        picker.onSelection = { [weak self] in
            self?.removeSkin()
            self?.view.setNeedsLayout()
        }
        present(picker, animated: true)
    }

    private func removeSkin() {
        appliedTraits = nil
        guard let controller else { return }
        controller.removeReceiver(self)
        releaseInputs()
        buttons.snp.remakeConstraints { make in make.center.equalToSuperview() }
        buttonOffset = .zero
        controller.removeFromSuperview()
        self.controller = nil
    }
}

//MARK: - Input

extension TVControllerViewController: GameControllerReceiver {
    /// Match standard names first, then reverse platform mappings such as N64 C buttons.
    private static func inputMapping(for platform: GameType) -> [String: Int] {
        var result = [String: Int]()
        let aliases: [MFiGameController.Input: String] = [
            .leftShoulder: "l1", .rightShoulder: "r1", .leftTrigger: "l2", .rightTrigger: "r2",
            .leftThumbstickButton: "l3", .rightThumbstickButton: "r3"
        ]
        for (index, input) in TVControllerLink.inputs.enumerated() {
            result[input.rawValue] = index
            if let alias = aliases[input] { result[alias] = index }
        }
        if let core = Delta.core(for: platform),
           let url = core.resourceBundle.url(forResource: core.name, withExtension: "keymapping"),
           let layout = try? GameControllerInputMapping(fileURL: url) {
            for (index, input) in TVControllerLink.inputs.enumerated() {
                let key = aliases[input] ?? input.rawValue
                if let name = layout.inputMappings[key]?.stringValue, result[name] == nil {
                    result[name] = index
                }
            }
        }
        result["l"] = result["l1"]
        result["r"] = result["r1"]
        for (offset, name) in TVControllerLink.extraKeys.enumerated() where result[name] == nil {
            result[name] = TVControllerLink.inputs.count + offset
        }
        return result
    }

    func gameController(_ gameController: GameController, didActivate input: Input, value: Double) {
        guard gameController === controller, value.isFinite, mapping[input.stringValue] != nil else { return }
        pressed[input.stringValue] = UInt8((min(1, max(0, value)) * 255).rounded())
        sendState()
    }

    func gameController(_ gameController: GameController, didDeactivate input: Input) {
        guard gameController === controller, pressed.removeValue(forKey: input.stringValue) != nil else { return }
        sendState()
    }

    private func releaseInputs() {
        pressed.removeAll()
        sendState()
    }

    private func sendState() {
        var state = TVControllerLink.neutral
        for (name, value) in pressed {
            if let index = mapping[name] { state[index] = max(state[index], value) }
        }
        guard sent != state else { return }
        sent = state
        link?.send(.state, state)
    }
}
