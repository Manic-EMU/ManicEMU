//
//  TVTopShelfRouter.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/24.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Network
import UIKit

/// Opens a library, and optionally a game, from a Top Shelf URL.
/// The link waits until launch has finished and the scene is active. A probe or sheet
/// started while tvOS is still in the background fails even when the iOS host is serving.
enum TVTopShelfRouter {
    private static var pendingURL: URL?
    private static var pendingAction: (() -> Void)?
    private static var inFlightURL: URL?
    private static var launchFinished = false
    private static var sceneActive = false
    private static var busy = false
    /// Pairing is presented only after the mode picker has appeared and can host the sheet.
    private static var wantsPairing = false
    /// Bumped when a newer link cancels a sheet that was already scheduled.
    private static var pairingGeneration = 0
    private static weak var appearedModeSelect: TVModeSelectViewController?

    static func handle(_ url: URL) {
        guard TopShelfLink(url: url) != nil else { return }
        let deliver = {
            if url == inFlightURL || url == pendingURL { return }
            pendingURL = url
            drain()
        }
        if Thread.isMainThread {
            deliver()
        } else {
            DispatchQueue.main.async(execute: deliver)
        }
    }

    static func markLaunchFinished() {
        launchFinished = true
        drain()
    }

    static func sceneDidBecomeActive() {
        sceneActive = true
        if let action = pendingAction {
            pendingAction = nil
            action()
            return
        }
        drain()
    }

    static func sceneWillResignActive() {
        sceneActive = false
    }

    /// The mode picker can present the pairing sheet once its view is in the window.
    static func modeSelectDidAppear(_ controller: TVModeSelectViewController) {
        appearedModeSelect = controller
        presentPairingIfPossible()
    }

    static func modeSelectWillDisappear(_ controller: TVModeSelectViewController) {
        guard appearedModeSelect === controller else { return }
        appearedModeSelect = nil
    }

    private static func drain() {
        guard launchFinished, sceneActive, !busy, let url = pendingURL else { return }
        pendingURL = nil
        busy = true
        inFlightURL = url
        perform(url)
    }

    /// Runs `action` on the active scene. A result that arrives in the background waits.
    private static func performWhenActive(_ action: @escaping () -> Void) {
        if sceneActive {
            action()
        } else {
            pendingAction = action
        }
    }

    private static func finish() {
        busy = false
        inFlightURL = nil
        drain()
    }

    private static func perform(_ url: URL) {
        cancelPendingPairing()
        guard let link = TopShelfLink(url: url) else {
            finish()
            return
        }
        guard !PlayViewController.isGaming else {
            UIView.makeToast(message: R.string.localizable.tvModeSwitchWhilePlaying())
            finish()
            return
        }
        switch link {
        case .play(let id, let library, let hostId):
            play(id: id, library: library, hostId: hostId)
        case .library(let name):
            openLibraryCard(name)
        }
    }

    private static func play(id: String, library: String, hostId: String?) {
        if library == TopShelfSnapshot.localLibrary {
            openLibrary(.local) { startGame(id) }
            finish()
            return
        }
        guard let hostId else {
            finish()
            return
        }
        // Same wait as the transfer library card: the probe runs before the game can open.
        let destination = TVStorageMode.transfer(hostId: hostId)
        UIView.makeLoading()
        probeWhenNetworkReady(hostId: hostId) { result in
            performWhenActive {
                defer { finish() }
                guard !PlayViewController.isGaming else {
                    UIView.hideLoading()
                    UIView.makeToast(message: R.string.localizable.tvModeSwitchWhilePlaying())
                    return
                }
                switch result {
                case .success:
                    cancelPendingPairing()
                    let begin = {
                        let wasAlreadyThere = TVStorage.shared.currentMode == destination
                        openLibrary(.transfer(hostId: hostId)) { startGame(id) }
                        // Already in this library, or the switch was blocked: nothing else dismisses the loader.
                        // Entering calls `start`, which keeps the loader until the library is ready.
                        if wasAlreadyThere || TVStorage.shared.currentMode != destination {
                            UIView.hideLoading()
                        }
                    }
                    if TVStorage.shared.currentMode == destination || isLeavingPendingTransfer {
                        UIView.hideLoading(completion: begin)
                    } else {
                        begin()
                    }
                case .failure(let error):
                    // A game card stays where it is. Only the library card opens pairing.
                    UIView.hideLoading {
                        UIView.makeToast(message: error.message)
                    }
                }
            }
        }
    }

    private static func openLibraryCard(_ name: String) {
        if name == TopShelfSnapshot.localLibrary {
            openLibrary(.local, then: nil)
            finish()
            return
        }
        guard let hostId = rememberedTransferHostId() else {
            showTransferPairing(toast: nil)
            finish()
            return
        }
        // Leave the open library before probing. A failed probe used to return to the
        // local home, and a sheet presented on that home never appeared.
        let destination = TVStorageMode.transfer(hostId: hostId)
        let waitingOnModeSelect = TVStorage.shared.currentMode != destination && !isLeavingPendingTransfer
        if waitingOnModeSelect, TVStorage.shared.currentMode != nil {
            stopCurrentMode()
        }
        if waitingOnModeSelect {
            UIView.makeLoading()
        }
        probeWhenNetworkReady(hostId: hostId) { result in
            performWhenActive {
                defer { finish() }
                guard !PlayViewController.isGaming else {
                    if waitingOnModeSelect { UIView.hideLoading() }
                    UIView.makeToast(message: R.string.localizable.tvModeSwitchWhilePlaying())
                    return
                }
                switch result {
                case .success:
                    cancelPendingPairing()
                    openLibrary(.transfer(hostId: hostId), then: nil)
                    // `start` keeps this loader and hides it when the library is ready.
                    if waitingOnModeSelect, TVStorage.shared.currentMode != destination {
                        UIView.hideLoading()
                    }
                case .failure(let error):
                    let present = { showTransferPairing(toast: error.message) }
                    if waitingOnModeSelect {
                        UIView.hideLoading(completion: present)
                    } else {
                        present()
                    }
                }
            }
        }
    }

    /// A Top Shelf click resumes the app before Wi-Fi is up. Probing in that moment reports the host down.
    private static var pathWait: TopShelfPathWait?

    private static func probeWhenNetworkReady(hostId: String,
                                              completion: @escaping (Result<Void, TVTransferClient.TransferError>) -> Void) {
        pathWait?.cancel()
        let wait = TopShelfPathWait()
        pathWait = wait
        wait.start {
            pathWait = nil
            performWhenActive {
                TVTransferClient.shared.probe(hostId: hostId, completion: completion)
            }
        }
    }

    /// Transfer with unsent changes stays put until the existing confirm alert.
    private static var isLeavingPendingTransfer: Bool {
        if case .transfer = TVStorage.shared.currentMode {
            return TVTransferClient.shared.pendingWriteBackCount > 0
        }
        return false
    }

    /// Last connected host when it is still paired. A single saved host is used when none was remembered.
    private static func rememberedTransferHostId() -> String? {
        let hosts = TVTransferClient.shared.pairedHosts
        if let last = TVTransferClient.lastConnectedHostId,
           hosts.contains(where: { $0.hostId == last }) {
            return last
        }
        if hosts.count == 1 {
            return hosts[0].hostId
        }
        return nil
    }

    /// Same-library playback does not activate storage again. Leaving Transfer with pending data still asks first.
    private static func openLibrary(_ mode: TVStorageMode, then: (() -> Void)?) {
        if TVStorage.shared.currentMode == mode {
            then?()
            return
        }
        let proceed = {
            stopCurrentMode()
            TVSceneDelegate.enter(mode: mode, then: then)
        }
        if TVStorage.shared.currentMode == nil {
            TVSceneDelegate.enter(mode: mode, then: then)
            return
        }
        if case .transfer = TVStorage.shared.currentMode,
           TVTransferClient.shared.pendingWriteBackCount > 0 {
            let pending = TVTransferClient.shared.pendingWriteBackCount
            UIView.makeAlert(title: R.string.localizable.tvTransferPendingTitle(),
                             detail: R.string.localizable.tvTransferPendingDetail(pending),
                             cancelTitle: R.string.localizable.cancelTitle(),
                             confirmTitle: R.string.localizable.tvTransferDiscardAndSwitch(),
                             confirmAction: {
                TVTransferClient.shared.discardPendingWriteBacks()
                proceed()
            })
            return
        }
        proceed()
    }

    private static func stopCurrentMode() {
        UIView.hideAllAlert()
        switch TVStorage.shared.currentMode {
        case .local:
#if !SIDE_LOAD
            SyncManager.shared.stopSync()
#endif
        case .transfer:
            TVTransferClient.shared.stop()
        case nil:
            break
        }
        FocusSystem.shared.reset()
        TVSceneDelegate.hasSelectEnterMode = false
        autoreleasepool {
            TVSceneDelegate.setRoot(TVModeSelectViewController())
        }
        TVStorage.shared.deactivate()
    }

    private static func startGame(_ id: String) {
        guard let game = Database.realm.object(ofType: Game.self, forPrimaryKey: id), !game.isDeleted else { return }
        PlayViewController.startGame(game: game, in: TVSceneDelegate.applicationScene)
    }

    /// Leave the open library when one is open, then present pairing on the mode picker.
    /// No toast when there was no host to probe. Pending transfer writes still ask first.
    private static func showTransferPairing(toast: String?) {
        let present = {
            wantsPairing = true
            if TVStorage.shared.currentMode != nil {
                stopCurrentMode()
            }
            if let toast {
                UIView.makeToast(message: toast)
            }
            presentPairingIfPossible()
        }
        if case .transfer = TVStorage.shared.currentMode,
           TVTransferClient.shared.pendingWriteBackCount > 0 {
            let pending = TVTransferClient.shared.pendingWriteBackCount
            UIView.makeAlert(title: R.string.localizable.tvTransferPendingTitle(),
                             detail: R.string.localizable.tvTransferPendingDetail(pending),
                             cancelTitle: R.string.localizable.cancelTitle(),
                             confirmTitle: R.string.localizable.tvTransferDiscardAndSwitch(),
                             confirmAction: {
                TVTransferClient.shared.discardPendingWriteBacks()
                present()
            })
            return
        }
        present()
    }

    private static func cancelPendingPairing() {
        wantsPairing = false
        pairingGeneration += 1
    }

    private static func presentPairingIfPossible() {
        guard wantsPairing, sceneActive,
              let controller = appearedModeSelect,
              controller.view.window != nil else { return }
        wantsPairing = false
        let generation = pairingGeneration
        // One turn after appear, so the sheet is not attached during the root swap or focus reset.
        DispatchQueue.main.async {
            guard generation == pairingGeneration else { return }
            guard controller.view.window != nil else {
                wantsPairing = true
                return
            }
            TVTransferPairingView.show { hostId in
                TVSceneDelegate.enter(mode: .transfer(hostId: hostId))
            }
        }
    }
}

/// Waits until the Apple TV has a network path, or two seconds, before a Top Shelf probe.
private final class TopShelfPathWait {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "topshelf.transfer.path")
    private var started = false
    private var onReady: (() -> Void)?
    
    func start(_ onReady: @escaping () -> Void) {
        self.onReady = onReady
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            self?.fire()
        }
        monitor.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.fire()
        }
    }
    
    func cancel() {
        queue.async { [weak self] in
            guard let self else { return }
            self.started = true
            self.onReady = nil
            self.monitor.cancel()
        }
    }
    
    private func fire() {
        guard !started else { return }
        started = true
        monitor.cancel()
        let ready = onReady
        onReady = nil
        DispatchQueue.main.async {
            ready?()
        }
    }
}
