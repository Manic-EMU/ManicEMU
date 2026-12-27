//
//  AppDelegate.swift
//  ManicEmu
//
//  Created by Aoshuang Lee on 2024/12/25.
//  Copyright © 2024 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import UniformTypeIdentifiers
#if os(iOS)
import IQKeyboardManagerSwift
#endif
import IceCream
import CloudKit
#if DEBUG && os(iOS)
import FLEX
import ShowTouches
#endif

#if !os(tvOS)
extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake {
            NotificationCenter.default.post(name: R.NotificationName.MotionShake, object: nil)
#if DEBUG
            if FLEXManager.shared.isHidden {
                FLEXManager.shared.showExplorer()
            } else {
                FLEXManager.shared.hideExplorer()
            }
            UIWindow.configure(ShowTouchesConfig(touchColor: R.Color.Main))
            UIWindow.showTouches()
#endif
        }
    }
}
#endif

class AppDelegate: UIResponder, UIApplicationDelegate {
    // Allowed interface orientations. Rotation follows this mask, not overlay windows.
    static var orientation: UIInterfaceOrientationMask = R.Config.DefaultOrientation {
        didSet {
            #if !os(tvOS)
            // Assignment re-reads the lock. During Tabletop, do not also follow the device.
            let tabletop: Bool = {
                guard #available(iOS 27.1, tvOS 27.1, *) else { return false }
                return DuoTabletopKit.isTabletopActive
            }()
            if !tabletop, !OrientationLockPin.isPinned {
                UIViewController.attemptRotationToDeviceOrientation()
            }
            if #available(iOS 16.0, tvOS 16.0, *) {
                let roots: [UIViewController]
                if tabletop {
                    roots = (ApplicationSceneDelegate.applicationScene?.windows ?? []).compactMap(\.rootViewController)
                } else if let root = UIWindow.applicationWindow?.rootViewController {
                    roots = [root]
                } else {
                    roots = []
                }
                for root in roots {
                    var vc: UIViewController? = root
                    while let current = vc {
                        current.setNeedsUpdateOfSupportedInterfaceOrientations()
                        if #available(iOS 26.0, tvOS 26.0, *) {
                            current.setNeedsUpdateOfPrefersInterfaceOrientationLocked()
                        }
                        vc = current.presentedViewController
                    }
                }
            }
            #endif
        }
    }
    
    weak var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if os(tvOS)
        // Must run before anything resolves R.Path: sets up the runtime symlink and core path hooks.
        TVStorage.shared.prepareForLaunch()
        // Before the first catalog image: intrinsic point size follows sizeScale.
        TVAssetImageScaler.install()
        #endif
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        ManicDebugBridge.shared.start()
#endif
        // Rewrite Libretro cover hosts for every Kingfisher download, including saved URLs.
        OnlineCoverManager.installCoverProxy()
        // Logging
        LogSetup()
        
        // Disable the iOS 26 scroll edge effect
        UIScrollView.disableEdgeEffect()
        
        // Register emulator cores (tvOS only registers whitelisted systems)
        System.allCores.forEach { Delta.register($0) }
        
        // Start game controller monitoring
        ExternalGameControllerManager.shared.startMonitoring()
        
        #if os(tvOS)
        // UIKit focus stays out of the UI. The remote arrives as controller edges and FocusKit moves the highlight.
        FocusTVBridge.install()
        // While a text field is editing, Select and arrows must reach the system keyboard.
        TVTextEntry.install()
        #elseif os(iOS)
        // iPad UIKit focus walks the carousel on every arrow. FocusKit owns that navigation.
        FocusPadBridge.install()
        #endif
        // Start listening for game controller or keyboard clicks.
        FocusKeyObserver.shared.start()
        
        FocusSystem.shared.moveHintTitle = R.string.localizable.focusHintMove()
        FocusSystem.shared.confirmHintTitle = R.string.localizable.confirmTitle()
        FocusSystem.shared.cancelHintTitle = R.string.localizable.focusHintBack()
        
        // Launch cleanup: Wi-Fi upload, pasteboard and download caches
        CacheManager.clear()
        
        // In-app purchase setup
        PurchaseManager.setup()
#if os(iOS)
        VMUCards.observeLibrary()
#endif

#if os(iOS) && (SIDE_LOAD_WATCH || !SIDE_LOAD)
        WatchSyncService.shared.activate()
#endif
        
        // Membership changes
        NotificationCenter.default.addObserver(forName: R.NotificationName.MembershipChange, object: nil, queue: .main) { _ in
            // Non-members may only play as player one on external controllers
            ExternalGameControllerManager.shared.forceSetPlayerIndex = PurchaseManager.isMember ? nil : 0
        }
#if !SIDE_LOAD
        // Silent pushes drive CloudKit sync
        application.registerForRemoteNotifications()
#endif
        
        #if !os(tvOS)
        //Enable the imitation keyboard blocking issue
        IQKeyboardManager.shared.isEnabled = true
        OrientationLockPin.start()
        #endif
        #if os(tvOS)
        // A Top Shelf URL can arrive here on a cold start and never reach the scene.
        if let url = launchOptions?[.url] as? URL {
            TVTopShelfRouter.handle(url)
        }
        #endif
        return true
    }
    
    #if os(tvOS)
    /// tvOS delivers a Top Shelf URL here when the app is already in the background.
    /// The scene `openURLContexts` method is not always called in that case.
    func application(_ application: UIApplication,
                     open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        guard TopShelfLink(url: url) != nil else { return false }
        TVTopShelfRouter.handle(url)
        return true
    }
    #endif
    
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        #if os(tvOS)
        if let url = options.urlContexts.first(where: { TopShelfLink(url: $0.url) != nil })?.url {
            TVTopShelfRouter.handle(url)
        }
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        #else
        var isWindowExternal = false
        if #available(iOS 16.0, tvOS 16.0, *) {
            if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
                isWindowExternal = true
            }
        } else {
            if connectingSceneSession.role == .windowExternalDisplay {
                isWindowExternal = true
            }
        }
        if isWindowExternal {
            return UISceneConfiguration(name: "External Configuration", sessionRole: connectingSceneSession.role)
        } else {
            return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        }
        #endif
    }
    
    // Background downloads
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        let manager = DownloadManager.shared.sessionManager
        if manager.identifier == identifier {
            manager.completionHandler = completionHandler
        }
    }
    
    #if !os(tvOS)
    // Allowed orientations. Control Center portrait lock is pinned in OrientationLockPin.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return OrientationLockPin.resolvedMask(for: window)
    }
    #endif
    
    // APNs callback. Only silent pushes are enabled, for CloudKit sync.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable : Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
#if !SIDE_LOAD
        Log.debug("收到APNS通知:\(userInfo)")
        if let dict = userInfo as? [String: NSObject],
            let notification = CKNotification(fromRemoteNotificationDictionary: dict),
            let subscriptionID = notification.subscriptionID, IceCreamSubscription.allIDs.contains(subscriptionID) {
            NotificationCenter.default.post(name: Notifications.cloudKitDataDidChangeRemotely.name, object: nil, userInfo: userInfo)
            completionHandler(.newData)
        }
#else
        completionHandler(.noData)
#endif
    }
}
