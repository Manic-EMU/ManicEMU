//
//  TVLaunchViewController.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

/// Logo screen shown while shared resources are prepared; then hands over to the mode picker.
final class TVLaunchViewController: UIViewController {
    private let iconImageView: UIImageView = {
        let view = UIImageView(image: R.image.icon_corner())
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.layerCornerRadius = 40
        return view
    }()
    
    private let titleImageView: UIImageView = {
        let view = UIImageView(image: R.image.app_title_light())
        view.contentMode = .scaleAspectFit
        return view
    }()
    
    private let indicator: UIActivityIndicatorView = {
        let view = UIActivityIndicatorView(style: .large)
        view.color = .white
        view.hidesWhenStopped = true
        return view
    }()
    
    private var didStartLoading = false
    
    override func viewDidLoad() {
        super.viewDidLoad()
        let backgroundImageView = UIImageView(image: R.image.tv_launch_bg_dark())
        backgroundImageView.contentMode = .scaleAspectFill
        backgroundImageView.clipsToBounds = true
        view.addSubviews([backgroundImageView, iconImageView, titleImageView, indicator])
        backgroundImageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        iconImageView.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.centerY.equalToSuperview().offset(-120)
            make.size.equalTo(160)
        }
        titleImageView.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.equalTo(iconImageView.snp.bottom).offset(R.Size.ContentSpaceHuge)
            // Storyboard title width is 138.5 × sizeScale. The launch screen does not run the asset scaler.
            make.width.equalTo(sizeScaled(138.5))
            make.height.equalTo(60)
        }
        indicator.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.equalTo(titleImageView.snp.bottom).offset(R.Size.ContentSpaceHuge)
        }
        indicator.startAnimating()
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStartLoading else { return }
        didStartLoading = true
        prepare()
    }
    
    /// Shared resources are prepared, then the mode picker appears.
    private func prepare() {
        let group = DispatchGroup()
        var resourcesReady = true
        
        group.enter()
        // The bundle check is synchronous; yield one turn so the spinner can paint first.
        DispatchQueue.main.async {
            ResourcesKit.loadResources { isSuccess in
                resourcesReady = isSuccess
                group.leave()
            }
        }
        
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.indicator.stopAnimating()
            TVSceneDelegate.setRoot(TVModeSelectViewController())
            TVTopShelfPublisher.shared.markLaunchFinished()
            TVTopShelfRouter.markLaunchFinished()
            TVTopShelfPublisher.shared.publish()
            if !resourcesReady {
                UIView.makeAlert(title: R.string.localizable.fatalErrorTitle(),
                                 detail: R.string.localizable.fatalErrorDesc(),
                                 cancelTitle: R.string.localizable.confirmTitle())
            }
        }
    }
}
