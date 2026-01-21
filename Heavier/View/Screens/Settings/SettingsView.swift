//
//  Settings.swift
//  Overload
//
//  Created by Eric Schulte on 12/1/20.
//

import Foundation
import SwiftUI
import FirebaseAnalytics

struct SettingsView: View {
    @Bindable var settings = Settings.shared
    
    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Goals", comment: "Settings - Goals Section")) {
                    Picker(selection: $settings.goal, label: Text("Weightlifting Goal", comment: "Weightlifting Goal")) {
                        ForEach(Settings.Goal.allCases, id: \.self) { goal in
                            Text(goal.description).tag(goal.rawValue)
                        }
                    }
                }

                Section(header: Text("Units", comment: "Settings - Units Section")) {
                    Picker(selection: $settings.units, label: Text("Weight Units", comment: "Weight Units")) {
                        ForEach(Settings.Units.allCases, id: \.self) { unit in
                            Text(unit.description).tag(unit.rawValue)
                        }
                    }
                }
            }.navigationTitle(String(localized: "Settings", comment: "Settings"))
        }
        .analyticsScreen(name: "Settings")
        .accentColor(Color(.accent))
    }
}

struct SettingsView_Preview: PreviewProvider {
    static var previews: some View {
        Group {
            SettingsView()
        }
    }
}
