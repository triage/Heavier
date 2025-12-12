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
    let persistenceController = PersistenceController.shared
    @Environment(\.scenePhase) var scenePhase

    static var functions: Functions?

    init() {
        // Runs when the process starts (foreground or background)
        FirebaseApp.configure()
        HeavierApp.functions = Functions.functions()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
        }
    }
}
