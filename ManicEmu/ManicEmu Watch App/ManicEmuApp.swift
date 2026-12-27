//
//  ManicEmuApp.swift
//  ManicEmu Watch App
//
//  Created by Daiuno on 2026/11/24.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import SwiftUI
import WatchConnectivity

@main
struct ManicEmu_Watch_AppApp: App {
    init() {
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        ManicDebugBridge.shared.start()
#endif
        WatchSyncClient.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
        }
    }
}
