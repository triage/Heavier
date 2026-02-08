//
//  OverloadApp.swift
//  Overload
//
//  Created by Eric Schulte on 9/22/20.
//

import SwiftUI
import Firebase
import FirebaseCore
import FirebaseFunctions
import TipKit

@main
struct HeavierApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    let persistenceController = PersistenceController.shared
    @Environment(\.scenePhase) var scenePhase

    static var functions: Functions?

    init() {
        // Runs when the process starts (foreground or background)
        FirebaseApp.configure()
        HeavierApp.functions = Functions.functions()
        do {
            try Tips.configure()
        } catch {}

        // Register background refresh task handler (BackgroundTasks framework)
        BackgroundFetchManager.shared.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
                .onChange(of: scenePhase) { oldPhase, newPhase in
                    switch newPhase {
                    case .background:
                        // Schedule background refresh when app moves to background
                        BackgroundFetchManager.shared.scheduleAppRefresh()
                    case .active:
                        // Schedule on first launch when app becomes active
                        if oldPhase == .inactive {
                            BackgroundFetchManager.shared.scheduleAppRefresh()
                        }
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }
}
