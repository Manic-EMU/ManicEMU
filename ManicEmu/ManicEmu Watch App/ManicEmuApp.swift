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
        WatchSyncClient.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
        }
    }
}
