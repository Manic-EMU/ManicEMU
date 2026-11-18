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
    private let titleLabel: UILabel = {
        let view = UILabel()
        view.font = R.Font.LargeTitle(emphasis: true)
        view.textColor = R.Color.LabelPrimary
        view.text = R.string.localizable.appleTVHostTitle()
        return view
    }()
    
    private let detailLabel: UILabel = {
        let view = UILabel()
        view.font = R.Font.Body()
        view.textColor = R.Color.LabelSecondary
        view.numberOfLines = 0
        view.text = R.string.localizable.appleTVHostGuide()
        return view
    }()
    
    private let codeTitleLabel: UILabel = {
        let view = UILabel()
        view.font = R.Font.Footnote(emphasis: true)
        view.textColor = R.Color.LabelSecondary
        view.text = R.string.localizable.appleTVHostPairCode()
        view.textAlignment = .center
        return view
    }()
    
    private let codeLabel: UILabel = {
        let view = UILabel()
        view.font = UIFont.monospacedDigitSystemFont(ofSize: 48, weight: .bold)
        view.textColor = R.Color.Main
        view.textAlignment = .center
        return view
    }()
    
    private let statusLabel: UILabel = {
        let view = UILabel()
        view.font = R.Font.Footnote()
        view.textColor = R.Color.LabelSecondary
        view.numberOfLines = 0
        view.textAlignment = .center
        return view
    }()
    
    private let devicesStackView: UIStackView = {
        let view = UIStackView()
        view.axis = .vertical
        view.spacing = R.Size.ContentSpaceExtraSmall
        return view
    }()
    
    private lazy var newCodeButton: UIButton = makeButton(title: R.string.localizable.appleTVHostNewCode()) {
        TVHostServer.shared.regeneratePairCode()
    }
    
    private lazy var stopButton: UIButton = makeButton(title: R.string.localizable.appleTVHostStop()) { [weak self] in
        self?.hide()
    }
    
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [Any] = []
    
    required init?(parameters: Any...) {
        // Hosting while playing here would let both ends write the same saves.
        guard !PlayViewController.isGaming else { return nil }
        super.init(frame: .zero)
        backgroundColor = R.Color.BackgroundPrimary
        
        let scrollView = UIScrollView()
        let contentStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel, codeTitleLabel, codeLabel, statusLabel, devicesStackView, newCodeButton, stopButton])
        contentStack.axis = .vertical
        contentStack.spacing = R.Size.ContentSpaceMedium
        contentStack.setCustomSpacing(R.Size.ContentSpaceTiny, after: codeTitleLabel)
        addSubview(scrollView)
        scrollView.addSubview(contentStack)
        scrollView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        contentStack.snp.makeConstraints { make in
            make.edges.equalToSuperview().inset(R.Size.ContentSpaceHuge)
            make.width.equalToSuperview().offset(-R.Size.ContentSpaceHuge * 2)
        }
        
        TVHostServer.shared.onStateChange = { [weak self] in
            self?.reload()
        }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleDidEnterBackground()
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.startServer()
        })
        reload()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }
    
    private func makeButton(title: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = R.Font.Body(emphasis: true)
        button.backgroundColor = R.Color.BackgroundSecondary
        button.layerCornerRadius = R.Size.CornerRadiusSmall
        button.snp.makeConstraints { make in
            make.height.equalTo(R.Size.ButtonMedium)
        }
        button.isFocusable = true
        button.onTap {
            action()
        }
        return button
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
        codeLabel.text = server.isRunning ? server.pairCode : "------"
        var status = server.isRunning ? R.string.localizable.appleTVHostRunning() : R.string.localizable.appleTVHostStopped()
        if let activity = server.lastActivity {
            status += "\n" + activity
        }
        statusLabel.text = status
        
        devicesStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let devices = server.pairedDevices
        if !devices.isEmpty {
            let header = UILabel()
            header.font = R.Font.Footnote(emphasis: true)
            header.textColor = R.Color.LabelSecondary
            header.text = R.string.localizable.appleTVHostPairedDevices()
            devicesStackView.addArrangedSubview(header)
        }
        for device in devices {
            let row = makeButton(title: R.string.localizable.appleTVHostRevoke(device.deviceName)) {
                UIView.makeAlert(detail: R.string.localizable.appleTVHostRevokeConfirm(device.deviceName),
                                 confirmTitle: R.string.localizable.confirmTitle(),
                                 confirmAction: {
                    TVHostServer.shared.revoke(deviceId: device.deviceId)
                })
            }
            devicesStackView.addArrangedSubview(row)
        }
    }
}

extension TVHostView: ShowableView {
    func dataForShow(_ defaultData: ASSheet) -> ASSheet {
        var sheetData = defaultData
        // Leaving only through Stop makes sure the server is shut down.
        sheetData.enableGrabber = false
        sheetData.enableTapBackgroundDismiss = false
        sheetData.fullScreenForLandscape = true
        return sheetData
    }
    
    func didShowUp() {
        UIApplication.shared.isIdleTimerDisabled = true
        startServer()
    }
    
    func didHide() {
        UIApplication.shared.isIdleTimerDisabled = false
        TVHostServer.shared.stop()
        TVHostServer.shared.onStateChange = nil
    }
    
    func preferredFocusView() -> UIView? {
        stopButton
    }
}
