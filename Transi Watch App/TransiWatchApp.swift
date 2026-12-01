//
//  TransiWatchApp.swift
//  Transi Watch App
//
//  Created by magic_sk on 22/03/2023.
//

import SwiftUI

@main
struct TransiWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        GlobalController.appLaunch()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .onChange(of: scenePhase) { _, phase in
            GlobalController.scenePhaseChange(phase)
        }
    }
}
