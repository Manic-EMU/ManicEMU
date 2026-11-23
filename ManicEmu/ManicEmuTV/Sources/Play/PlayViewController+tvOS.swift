//
//  PlayViewController+tvOS.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import AVKit
import CoreMedia
import GameController

/// Apple TV has no AirPlay external scene. Same-name stand-in for the shared play code.
enum ExternalSceneDelegate {
    static let isAirPlaying = false
    static let externalWindow: UIWindow? = nil
}

extension Notification.Name {
    /// Posted after the running game flushed SRAM; `object` is the game id and `userInfo[tvGameDidExitKey]` is true
    /// when the player left the game. Transfer mode writes the save back to the host.
    static let tvGameSavesDidFlush = Notification.Name("TVGameSavesDidFlush")
}

/// `userInfo` key of `.tvGameSavesDidFlush`.
let tvGameDidExitKey = "didExit"

/// Full-screen, invisible child of the play screen. While it is first responder, controller input stays in the
/// GameController framework (DeltaCore reads it there) instead of moving focus or dismissing the game.
/// Menu/PlayPause never arrive here: `ManicApplication.sendEvent` owns those UIPresses.
private final class TVGameEventViewController: GCEventViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        controllerUserInteractionEnabled = false
        view.backgroundColor = .clear
    }
    
    override var canBecomeFirstResponder: Bool { true }
}

private weak var activeGameEventViewController: GCEventViewController?

extension PlayViewController {
    /// While false, controller edges stay in GameController and never become the UIPresses the system keyboard needs.
    static func setTVGameControllerUserInteractionForTextEntry(_ enabled: Bool) {
        guard let interceptor = activeGameEventViewController else { return }
        interceptor.controllerUserInteractionEnabled = enabled
        // Only take the responder back once a game is actually playing. A sheet still on screen keeps its own.
        if !enabled, ExternalInputDispatch.sink == .gameplay {
            interceptor.becomeFirstResponder()
        }
    }
}

extension PlayViewController {
    /// Called from `viewDidAppear` on Apple TV.
    func tvGameDidAppear(game: Game) {
        installGameEventInterceptor()
        applyDisplayCriteria()
    }
    
    /// Called from `viewDidDisappear` on Apple TV.
    func tvGameDidDisappear(game: Game) {
        flushGameSaves(game: game, didExit: true)
        if !game.isLibretroType {
            NotificationCenter.default.post(name: .tvGameSavesDidFlush, object: game.id, userInfo: [tvGameDidExitKey: true])
        }
        activeGameEventViewController?.willMove(toParent: nil)
        activeGameEventViewController?.view.removeFromSuperview()
        activeGameEventViewController?.removeFromParent()
        activeGameEventViewController = nil
        view.window?.avDisplayManager.preferredDisplayCriteria = nil
    }
    
    /// Called when the scene deactivates (Home button, screen saver, app switcher). Apple TV can purge or
    /// terminate the app without further notice, so SRAM is written out right away.
    func tvSceneWillDeactivate(game: Game) {
        flushGameSaves(game: game, didExit: false)
    }
    
    private func installGameEventInterceptor() {
        guard activeGameEventViewController == nil else {
            if !TVTextEntry.isActive {
                activeGameEventViewController?.becomeFirstResponder()
            }
            return
        }
        let interceptor = TVGameEventViewController()
        addChild(interceptor)
        view.addSubview(interceptor.view)
        interceptor.view.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        interceptor.didMove(toParent: self)
        if !TVTextEntry.isActive {
            interceptor.becomeFirstResponder()
        }
        activeGameEventViewController = interceptor
    }
    
    /// Ask the TV to switch to a 60 Hz mode when "Match Frame Rate" is on, so NES scrolling stays smooth.
    private func applyDisplayCriteria() {
        guard #available(tvOS 17.0, *), let displayManager = view.window?.avDisplayManager,
              displayManager.isDisplayCriteriaMatchingEnabled else { return }
        var formatDescription: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                    codecType: kCMVideoCodecType_H264,
                                                    width: 1920,
                                                    height: 1080,
                                                    extensions: nil,
                                                    formatDescriptionOut: &formatDescription)
        guard status == noErr, let formatDescription else { return }
        displayManager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: 60, formatDescription: formatDescription)
    }
    
    private func flushGameSaves(game: Game, didExit: Bool) {
        guard game.isLibretroType else { return }
        LibretroCore.sharedInstance().saveFiles()
        NotificationCenter.default.post(name: .tvGameSavesDidFlush, object: game.id, userInfo: [tvGameDidExitKey: didExit])
    }
}
