//
//  ControllerMappingViewController.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/4/24.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit


class ControllerMappingViewController: BaseViewController {
    /// On screen, including while the user is only browsing the page.
    private static weak var showingInstance: ControllerMappingViewController?
    /// Waiting for the next controller or keyboard input. FocusKit stays on until this is set.
    private static weak var capturingInstance: ControllerMappingViewController?
    static var isShowing: Bool { showingInstance != nil }
    static var isCapturingInput: Bool { capturingInstance != nil }
    
    private var controllerMappingView: ControllerMappingView
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init() is unavailable")
    }
    
    init(gameType: GameType, controller: GameController) {
        self.controllerMappingView = ControllerMappingView(gameType: gameType, controller: controller)
        super.init(fullScreen: UIDevice.isTV ? false : true)
#if os(tvOS)
        enableBackgroundDecoration = true
#endif
        bindMappingCallbacks()
    }
    
    init(games: [Game], controller: GameController) {
        self.controllerMappingView = ControllerMappingView(games: games, controller: controller)
        super.init(fullScreen: UIDevice.isTV ? false : true)
#if os(tvOS)
        enableBackgroundDecoration = true
#endif
        bindMappingCallbacks()
    }
    
    private func bindMappingCallbacks() {
        controllerMappingView.didTapClose = { [weak self] in
            self?.dismiss(animated: true)
        }
        controllerMappingView.didChangeCapturing = { [weak self] capturing in
            guard let self else { return }
            if capturing {
                Self.capturingInstance = self
            } else if Self.capturingInstance === self {
                Self.capturingInstance = nil
            }
            PlayViewController.refreshExternalInputSink()
        }
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(controllerMappingView)
        controllerMappingView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
    
    /// Modal editor: keep a focus context even if a game is still running underneath.
    /// FocusKit is suspended only for the capture itself, via `isCapturingInput`.
    override var shouldManageFocusContext: Bool {
        presentingViewController != nil
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Self.showingInstance = self
        // B uses the same path as the close button, so pending mappings are saved.
        focusContext.cancelHandler = { [weak self] in
            self?.controllerMappingView.closePage()
            return true
        }
        PlayViewController.refreshExternalInputSink()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        switch UIDevice.currentOrientation {
        case .portrait:
            AppDelegate.orientation = .portrait
        case .portraitUpsideDown:
            AppDelegate.orientation = .portraitUpsideDown
        case .landscapeLeft:
            AppDelegate.orientation = .landscapeLeft
        case .landscapeRight:
            AppDelegate.orientation = .landscapeRight
        default: break
        }
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if Self.showingInstance === self {
            Self.showingInstance = nil
        }
        if Self.capturingInstance === self {
            Self.capturingInstance = nil
        }
        PlayViewController.refreshExternalInputSink()
        AppDelegate.orientation = R.Config.DefaultOrientation
    }
    
    #if !os(tvOS)
    override var prefersStatusBarHidden: Bool {
        if UIDevice.isPhoneDuo {
             return true
        }
        return super.prefersStatusBarHidden
    }
    #endif
}
