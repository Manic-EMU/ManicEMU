//
//  TVSceneDelegate.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import ProHUD

/// Shared code refers to `ApplicationSceneDelegate`; on Apple TV that is this delegate.
typealias ApplicationSceneDelegate = TVSceneDelegate

/// Apple TV scene: launch → mode picker → shared `HomeViewController`.
final class TVSceneDelegate: UIResponder, UIWindowSceneDelegate {
    static weak var applicationScene: UIWindowScene?
    static weak var applicationWindow: UIWindow?
    static var launchGameID: String? = nil
    var window: UIWindow?
    static var hasSelectEnterMode: Bool = false
    
    /// Services that must start once per process, not once per mode.
    private static var didStartProcessServices = false
    
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        Self.applicationScene = windowScene
        let window = UIWindow(windowScene: windowScene)
        self.window = window
        Self.applicationWindow = window
        window.tintColor = R.Color.Main
        AppContext.menuPressHandler = {
            // ProHUD swallows Menu. Only the overlay context may close; the page underneath stays.
            guard let context = FocusSystem.shared.currentContext,
                  context.owner is SheetTarget || context.owner is AlertTarget else { return false }
            return FocusSystem.shared.handleCancelPress()
        }
        window.rootViewController = TVLaunchViewController()
        window.makeKeyAndVisible()
        if let url = connectionOptions.urlContexts.first(where: { TopShelfLink(url: $0.url) != nil })?.url {
            TVTopShelfRouter.handle(url)
        }
    }
    
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first(where: { TopShelfLink(url: $0.url) != nil })?.url {
            TVTopShelfRouter.handle(url)
        }
    }
    
    func sceneWillResignActive(_ scene: UIScene) {
        TVControllerServer.shared.stop()
        TVTopShelfRouter.sceneWillResignActive()
    }
    
    func sceneDidBecomeActive(_ scene: UIScene) {
        // Drain a Top Shelf link only after the scene can use the network and present UI.
        TVControllerServer.shared.start()
        TVTopShelfRouter.sceneDidBecomeActive()
#if !SIDE_LOAD
        if TVStorage.shared.currentMode == .local, Settings.iCloudSyncEnableValue {
            FilesSyncManager.shared.handleDidBecomeActive()
        }
#endif
        if TVStorage.shared.currentMode?.isTransfer == true {
            TVTransferClient.shared.resume()
        }
        TVTopShelfPublisher.shared.publish()
    }
    
    // MARK: Mode lifecycle
    
    /// Root controller swap used by launch, mode picker and mode switch.
    static func setRoot(_ viewController: UIViewController) {
        guard let window = applicationWindow else { return }
        window.rootViewController = viewController
        if !window.isKeyWindow {
            window.makeKeyAndVisible()
        }
#if DEBUG
        TVDocumentsManager.debug()
#endif
    }
    
    /// Activate `mode`, open its Realm and show the shared home screen.
    /// `then` runs after the home screen is up, so Top Shelf can start a game in the new library.
    static func enter(mode: TVStorageMode, then: (() -> Void)? = nil) {
#if !SIDE_LOAD
        if case .transfer = mode {
            // The host snapshot must not join CloudKit. Stop before Runtime is renamed.
            SyncManager.shared.stopSync()
        }
#endif
        let activation: TVStorage.Activation
        do {
            activation = try TVStorage.shared.activate(mode)
        } catch {
            Log.error("TV enter mode failed: \(error)")
            UIView.makeToast(message: R.string.localizable.tvModeEnterFailed())
            return
        }
        Database.setup {
            ThemeManager.shared.setup()
            switch mode {
            case .local:
                if activation.wasPurged { TVStorage.shared.restoreFolderServices() }
                TVStorage.shared.startTrackingLocalRecovery()
                
                // 3DS system files. Copy only when missing so an iCloud download is not replaced by the bundle.
                let seeddbURL = URL(fileURLWithPath: R.Path.ThreeDSSystemData.appendingPathComponent("seeddb.bin"))
                let fontURL = URL(fileURLWithPath: R.Path.ThreeDSSystemData.appendingPathComponent("shared_font.bin"))
                let fm = FileManager.default
                if !fm.fileExists(atPath: seeddbURL.path) {
                    let bundledSeeddbURL = URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("seeddb.bin"))
                    try? FileManager.safeCopyItem(at: bundledSeeddbURL, to: seeddbURL, shouldReplace: true)
                }
                if !fm.fileExists(atPath: fontURL.path) {
                    let bundledfontURL = URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("shared_font.bin"))
                    try? FileManager.safeCopyItem(at: bundledfontURL, to: fontURL, shouldReplace: true)
                }
                for fontName in ["shared_font_tw.bin", "shared_font_kr.bin"] {
                    let destination = URL(fileURLWithPath: R.Path.ThreeDSSystemData.appendingPathComponent(fontName))
                    if !fm.fileExists(atPath: destination.path) {
                        let bundled = URL(fileURLWithPath: R.Path.Resource.appendingPathComponent(fontName))
                        try? FileManager.safeCopyItem(at: bundled, to: destination, shouldReplace: true)
                    }
                }
#if !SIDE_LOAD
                if Settings.iCloudSyncEnableValue {
                    SyncManager.shared.startSync()
                }
#endif
                
            case .transfer(let hostId):
                TVTransferClient.rememberLastConnectedHost(hostId)
                TVTransferClient.shared.start(hostId: hostId)
            }
            setRoot(HomeViewController())
            startProcessServicesIfNeeded()
            if activation.wasPurged {
                handlePurge(mode: mode)
            }
            TVSceneDelegate.hasSelectEnterMode = true
            TVTopShelfPublisher.shared.publish()
            then?()
        }
    }
    
    /// Leave the current mode and return to the mode picker. Blocked while playing or while transfer writes are pending.
    static func requestModeSwitch() {
        if PlayViewController.isGaming {
            UIView.makeToast(message: R.string.localizable.tvModeSwitchWhilePlaying())
            return
        }
        let pending = TVTransferClient.shared.pendingWriteBackCount
        if TVStorage.shared.currentMode?.isTransfer == true, pending > 0 {
            UIView.makeAlert(title: R.string.localizable.tvTransferPendingTitle(),
                             detail: R.string.localizable.tvTransferPendingDetail(pending),
                             cancelTitle: R.string.localizable.cancelTitle(),
                             confirmTitle: R.string.localizable.tvTransferDiscardAndSwitch(),
                             confirmAction: {
                TVTransferClient.shared.discardPendingWriteBacks()
                performModeSwitch()
            })
            return
        }
        UIView.makeAlert(title: R.string.localizable.tvStorageModeTitle(),
                         detail: R.string.localizable.tvModeSwitchConfirm(),
                         cancelTitle: R.string.localizable.cancelTitle(),
                         confirmTitle: R.string.localizable.confirmTitle(),
                         confirmAction: {
            performModeSwitch()
        })
    }
    
    /// Leave Transfer after the offline alert. Unsent changes still ask before they are dropped.
    static func leaveTransferAfterOfflineChoice() {
        if PlayViewController.isGaming {
            UIView.makeToast(message: R.string.localizable.tvModeSwitchWhilePlaying())
            return
        }
        let pending = TVTransferClient.shared.pendingWriteBackCount
        if TVStorage.shared.currentMode?.isTransfer == true, pending > 0 {
            UIView.makeAlert(title: R.string.localizable.tvTransferPendingTitle(),
                             detail: R.string.localizable.tvTransferPendingDetail(pending),
                             cancelTitle: R.string.localizable.cancelTitle(),
                             confirmTitle: R.string.localizable.tvTransferDiscardAndSwitch(),
                             confirmAction: {
                TVTransferClient.shared.discardPendingWriteBacks()
                performModeSwitch()
            })
            return
        }
        performModeSwitch()
    }
    
    /// Stop sync / transfer first so nothing scans the old folder after the link moves.
    private static func performModeSwitch() {
        UIView.hideAllAlert()
        switch TVStorage.shared.currentMode {
        case .local:
            // Stop before Runtime moves so sync is not scanning a directory that is about to be renamed.
#if !SIDE_LOAD
            SyncManager.shared.stopSync()
#endif
        case .transfer:
            TVTransferClient.shared.stop()
        default:
            break
        }
        // Drop the UI holding Realm objects of the old mode before the link moves.
        FocusSystem.shared.reset()
        
        TVSceneDelegate.hasSelectEnterMode = false
        
        autoreleasepool {
            setRoot(TVModeSelectViewController())
        }
        TVStorage.shared.deactivate()
    }
    
    private static func startProcessServicesIfNeeded() {
        guard !didStartProcessServices else { return }
        didStartProcessServices = true
        BackgroundMusicKit.shared.startMonitoring()
        FocusSoundEffects.shared.startMonitoring()
        CheevosBridge.setup(with: R.Config.AppVersion, requireCredentials: {
            if let user = AchievementsUser.getUser() {
                let cheevosUser = CheevosUser()
                cheevosUser.userName = user.username
                cheevosUser.password = user.password
                cheevosUser.token = user.token
                return cheevosUser
            }
            return nil
        }, updateCredentials: { cheevosUser in
            if let u = cheevosUser?.userName,
               let p = cheevosUser?.password,
               let t = cheevosUser?.token {
                AchievementsUser.updateUser(username: u, password: p, token: t)
            }
        })
    }
    
    /// The system purged this mode's cache. A confirmed CloudKit account refills Local; otherwise offer a re-fetch from the import source.
    private static func handlePurge(mode: TVStorageMode) {
        switch mode {
        case .local:
            // The account status is still nil until the first callback. Treating that as signed-in
            // skipped source recovery and then never came back to it.
#if !SIDE_LOAD
            guard Settings.iCloudSyncEnableValue else {
                offerLocalRecovery()
                return
            }
            SyncManager.shared.accountIsAvailable { available in
                if available {
                    UIView.makeToast(message: R.string.localizable.tvCachePurgedRefetching())
                } else {
                    offerLocalRecovery()
                }
            }
#else
            offerLocalRecovery()
#endif
        case .transfer:
            UIView.makeToast(message: R.string.localizable.tvCachePurgedRefetching())
        }
    }

    /// Re-importing while CloudKit is about to restore the same games would create duplicates.
    /// This path runs only when sync is off or the account is known to be unavailable.
    private static func offerLocalRecovery() {
        let entries = TVStorage.shared.recoveryEntries
        if entries.contains(where: { $0.serviceId != nil && $0.sourcePath != nil }) {
            UIView.makeAlert(title: R.string.localizable.tvCachePurgedTitle(),
                             detail: R.string.localizable.tvCachePurgedLocalDetail(),
                             cancelTitle: R.string.localizable.cancelTitle(),
                             confirmTitle: R.string.localizable.tvRecoverFromSource(),
                             confirmAction: {
                TVLocalRecovery.start()
            })
        } else if entries.contains(where: { $0.folder != nil }) {
            TVLocalRecovery.start()
        } else {
            UIView.makeToast(message: R.string.localizable.tvCachePurgedTitle())
        }
    }
}
