//
//  TVModeSelectViewController.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import CloudKit

/// Three entry cards: Transfer, Local, iCloud. Each card states where data lives and what it needs.
final class TVModeSelectViewController: UIViewController {
    private enum Entry: CaseIterable {
        case transfer, local, iCloud
        
        var icon: ASIcon {
            switch self {
            case .transfer: return .symbol(.iphone, colors: [R.Color.Main])
            case .local: return .symbol(.externaldrive, colors: [R.Color.Main])
            case .iCloud: return .symbol(.cloud, colors: [R.Color.Main])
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
    
    private let titleLabel: UILabel = {
        let view = UILabel()
        view.font = UIFont.systemFont(ofSize: 48, weight: .bold)
        view.textColor = R.Color.LabelPrimary
        view.textAlignment = .center
        view.text = R.string.localizable.tvModeSelectTitle()
        return view
    }()
    
    private let stackView: UIStackView = {
        let view = UIStackView()
        view.axis = .horizontal
        view.alignment = .fill
        view.distribution = .fillEqually
        view.spacing = 48
        return view
    }()
    
    private var cards: [Entry: ASCardView] = [:]
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = R.Color.BackgroundPrimary
        view.addSubviews([titleLabel, stackView])
        titleLabel.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(60)
            make.centerX.equalToSuperview()
        }
        stackView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide).inset(80)
            make.height.equalTo(420)
        }
        for entry in Entry.allCases {
            let card = ASCardView()
            card.setData(icon: entry.icon, title: entry.title, detail: entry.detail)
            card.isFocusable = true
            card.onFocusConfirm = { [weak self] in
                self?.select(entry)
                return true
            }
            cards[entry] = card
            stackView.addArrangedSubview(card)
        }
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        activateFocusRoot { [weak self] context in
            context.preferredFocusView = { self?.preferredCard }
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }
    
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let preferredCard { return [preferredCard] }
        return super.preferredFocusEnvironments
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
