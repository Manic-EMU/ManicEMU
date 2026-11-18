//
//  TVTransferPairingView.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

/// Picks a host for Transfer mode: paired hosts connect directly, nearby ones pair with the six-digit code
/// shown in the iOS app (Settings › Apple TV).
final class TVTransferPairingView: BaseView {
    private let browser = TVTransferBrowser()
    private var discovered: [TVTransferClient.DiscoveredHost] = []
    private let completion: (String) -> Void
    fileprivate weak var hostController: UIViewController?
    
    private let titleLabel: UILabel = {
        let view = UILabel()
        view.font = UIFont.systemFont(ofSize: 48, weight: .bold)
        view.textColor = R.Color.LabelPrimary
        view.text = R.string.localizable.tvTransferPairTitle()
        return view
    }()
    
    private let guideLabel: UILabel = {
        let view = UILabel()
        view.font = UIFont.systemFont(ofSize: 29)
        view.textColor = R.Color.LabelSecondary
        view.numberOfLines = 0
        view.text = R.string.localizable.tvTransferPairGuide()
        return view
    }()
    
    private let listStackView: UIStackView = {
        let view = UIStackView()
        view.axis = .vertical
        view.spacing = 24
        view.alignment = .leading
        return view
    }()
    
    private init(completion: @escaping (String) -> Void) {
        self.completion = completion
        super.init(frame: .zero)
        backgroundColor = R.Color.BackgroundPrimary
        let scrollView = UIScrollView()
        let contentStack = UIStackView(arrangedSubviews: [titleLabel, guideLabel, listStackView])
        contentStack.axis = .vertical
        contentStack.spacing = 40
        addSubview(scrollView)
        scrollView.addSubview(contentStack)
        scrollView.snp.makeConstraints { make in
            make.edges.equalTo(safeAreaLayoutGuide)
        }
        contentStack.snp.makeConstraints { make in
            make.edges.equalToSuperview().inset(UIEdgeInsets(top: 60, left: 80, bottom: 60, right: 80))
            make.width.equalToSuperview().offset(-160)
        }
        browser.onUpdate = { [weak self] hosts in
            self?.discovered = hosts
            self?.reload()
        }
        reload()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    /// Present full screen. `completion` receives the host id once a host is paired or picked.
    static func show(completion: @escaping (String) -> Void) {
        let view = TVTransferPairingView(completion: completion)
        let controller = TVTransferPairingController(pairingView: view)
        view.hostController = controller
        controller.modalPresentationStyle = .fullScreen
        topApplicationViewController()?.present(controller, animated: true)
    }
    
    fileprivate func startBrowsing() {
        browser.start()
    }
    
    fileprivate func stopBrowsing() {
        browser.stop()
    }
    
    private func reload() {
        listStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let paired = TVTransferClient.shared.pairedHosts
        if !paired.isEmpty {
            listStackView.addArrangedSubview(makeHeader(R.string.localizable.tvTransferPairedHosts()))
            for host in paired {
                let row = UIStackView(arrangedSubviews: [
                    makeButton(title: host.hostName) { [weak self] in
                        self?.finish(hostId: host.hostId)
                    },
                    makeButton(title: R.string.localizable.tvTransferForgetHost()) { [weak self] in
                        self?.confirmForget(host)
                    }
                ])
                row.axis = .horizontal
                row.spacing = 24
                listStackView.addArrangedSubview(row)
            }
        }
        listStackView.addArrangedSubview(makeHeader(R.string.localizable.tvTransferNearbyHosts()))
        if discovered.isEmpty {
            let label = makeHeader(R.string.localizable.tvTransferSearching())
            label.textColor = R.Color.LabelTertiary
            listStackView.addArrangedSubview(label)
        }
        for host in discovered {
            listStackView.addArrangedSubview(makeButton(title: host.name) { [weak self] in
                self?.askCode(for: host)
            })
        }
    }
    
    private func makeHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.font = UIFont.systemFont(ofSize: 31, weight: .semibold)
        label.textColor = R.Color.LabelSecondary
        label.text = text
        return label
    }
    
    private func makeButton(title: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }
    
    private func askCode(for host: TVTransferClient.DiscoveredHost) {
        let alert = UIAlertController(title: host.name,
                                      message: R.string.localizable.tvTransferEnterCode(),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.placeholder = "000000"
        }
        alert.addAction(UIAlertAction(title: R.string.localizable.cancelTitle(), style: .cancel))
        alert.addAction(UIAlertAction(title: R.string.localizable.confirmTitle(), style: .default) { [weak self, weak alert] _ in
            let code = (alert?.textFields?.first?.text ?? "").filter(\.isNumber)
            self?.pair(host, code: code)
        })
        hostController?.present(alert, animated: true)
    }
    
    private func pair(_ host: TVTransferClient.DiscoveredHost, code: String) {
        guard code.count == ManicTransferProtocol.pairCodeLength else {
            UIView.makeToast(message: R.string.localizable.tvTransferErrorWrongCode())
            return
        }
        UIView.makeLoading()
        TVTransferClient.shared.pair(with: host, code: code) { [weak self] result in
            UIView.hideLoading()
            switch result {
            case .success(let record):
                self?.finish(hostId: record.hostId)
            case .failure(let error):
                UIView.makeToast(message: error.message)
            }
        }
    }
    
    private func confirmForget(_ host: TVTransferClient.HostRecord) {
        let alert = UIAlertController(title: host.hostName,
                                      message: R.string.localizable.tvTransferForgetConfirm(),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: R.string.localizable.cancelTitle(), style: .cancel))
        alert.addAction(UIAlertAction(title: R.string.localizable.tvTransferForgetHost(), style: .destructive) { [weak self] _ in
            TVTransferClient.shared.forget(hostId: host.hostId)
            self?.reload()
        })
        hostController?.present(alert, animated: true)
    }
    
    private func finish(hostId: String) {
        stopBrowsing()
        let completion = completion
        hostController?.dismiss(animated: true) {
            completion(hostId)
        }
    }
}

/// Full-screen host; Menu dismisses it as usual on Apple TV.
private final class TVTransferPairingController: UIViewController {
    private let pairingView: TVTransferPairingView
    
    init(pairingView: TVTransferPairingView) {
        self.pairingView = pairingView
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadView() {
        view = pairingView
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pairingView.startBrowsing()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pairingView.stopBrowsing()
    }
}
