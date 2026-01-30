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

        // Register background refresh task handler (BackgroundTasks framework)
        BackgroundFetchManager.shared.register()
        // Schedule an initial refresh attempt (the system ultimately controls execution timing)
        BackgroundFetchManager.shared.scheduleAppRefresh()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
                .onChange(of: scenePhase) { newPhase, _ in
                    if newPhase == .background {
                        BackgroundFetchManager.shared.scheduleAppRefresh()
                    }
                }
        }
    }
}
