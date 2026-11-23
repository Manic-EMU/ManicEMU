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
    }
    
    func sceneDidBecomeActive(_ scene: UIScene) {
        if TVStorage.shared.currentMode == .iCloud {
            FilesSyncManager.shared.handleDidBecomeActive()
        }
        if TVStorage.shared.currentMode?.isTransfer == true {
            TVTransferClient.shared.resume()
        }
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
    static func enter(mode: TVStorageMode) {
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
            case .iCloud:
                SyncManager.shared.startSync()
            case .local:
                TVStorage.shared.restoreImportServicesIfNeeded()
                TVStorage.shared.startMirroringImportServices()
                
                //3DS Resources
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
                
            case .transfer(let hostId):
                TVTransferClient.shared.start(hostId: hostId)
            }
            setRoot(HomeViewController())
            startProcessServicesIfNeeded()
            if activation.wasPurged {
                handlePurge(mode: mode)
            }
            TVSceneDelegate.hasSelectEnterMode = true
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
        case .iCloud:
            SyncManager.shared.stopSync()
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
    
    /// The system purged this mode's cache: iCloud and Transfer rebuild by themselves, Local offers re-fetch.
    private static func handlePurge(mode: TVStorageMode) {
        switch mode {
        case .local:
            if !TVStorage.shared.recoverableEntries.isEmpty {
                UIView.makeAlert(title: R.string.localizable.tvCachePurgedTitle(),
                                 detail: R.string.localizable.tvCachePurgedLocalDetail(),
                                 cancelTitle: R.string.localizable.cancelTitle(),
                                 confirmTitle: R.string.localizable.tvRecoverFromSource(),
                                 confirmAction: {
                    TVLocalRecovery.start()
                })
            } else {
                UIView.makeToast(message: R.string.localizable.tvCachePurgedTitle())
            }
        case .iCloud, .transfer:
            UIView.makeToast(message: R.string.localizable.tvCachePurgedRefetching())
        }
    }
}
