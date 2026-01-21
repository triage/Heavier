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
    @FocusState private var isNotesFieldFocused: Bool

    private let maxUserNotesCharacters = 200
    private let warningThreshold = 180

    var goalExplanation: String {
        switch settings.goal {
        case .hypertrophy:
            return String(localized: "Focus on moderate weight with 8-12 reps to maximize muscle growth.", comment: "Hypertrophy goal explanation")
        case .strength:
            return String(localized: "Focus on heavy weight with 3-5 reps to maximize strength gains.", comment: "Strength goal explanation")
        case .endurance:
            return String(localized: "Focus on lighter weight with 12-15+ reps to build muscular endurance.", comment: "Endurance goal explanation")
        }
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Goals", comment: "Settings - Goals Section")) {
                    Picker(selection: $settings.goal, label: Text("Weightlifting Goal", comment: "Weightlifting Goal")) {
                        ForEach(Settings.Goal.allCases, id: \.self) { goal in
                            Text(goal.description).tag(goal.rawValue)
                        }
                    }

                    Text(goalExplanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("Analysis", comment: "Settings - Analysis Section")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Anything you want me to know?", comment: "User notes prompt")
                            .font(.subheadline)
                            .fontWeight(.medium)

                        TextEditor(text: $settings.userNotes)
                            .frame(minHeight: 72)
                            .padding(12)
                            .background(Color(.systemGray6).opacity(0.3))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color(.systemGray4).opacity(0.5), lineWidth: 1)
                            )
                            .cornerRadius(8)
                            .focused($isNotesFieldFocused)
                            .toolbar {
                                ToolbarItemGroup(placement: .keyboard) {
                                    Spacer()
                                    Button("Done") {
                                        isNotesFieldFocused = false
                                    }
                                }
                            }
                            .onChange(of: settings.userNotes) { oldValue, newValue in
                                if newValue.count > maxUserNotesCharacters {
                                    settings.userNotes = String(newValue.prefix(maxUserNotesCharacters))
                                }
                            }

                        if settings.userNotes.isEmpty {
                            Text("e.g., nursing an injury, taking a deload week, limited mobility")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .italic()
                        }

                        Text("Help me personalize your workout recommendations (\(maxUserNotesCharacters) characters max)")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text("\(settings.userNotes.count)/\(maxUserNotesCharacters)")
                            .font(.caption2)
                            .foregroundColor(settings.userNotes.count > warningThreshold ? .orange : .secondary)
                    }
                    .padding(.vertical, 8)
                }

                Section(header: Text("Units", comment: "Settings - Units Section")) {
                    Picker(selection: $settings.units, label: Text("Weight Units", comment: "Weight Units")) {
                        ForEach(Settings.Units.allCases, id: \.self) { unit in
                            Text(unit.description).tag(unit.rawValue)
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "Settings", comment: "Settings"))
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
