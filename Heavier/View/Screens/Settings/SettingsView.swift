//
//  Settings.swift
//  Overload
//
//  Created by Eric Schulte on 12/1/20.
//

import Foundation
import SwiftUI
import FirebaseAnalytics
import AlertToast

struct SettingsView<Manager: NotificationManaging>: View {
    @Bindable private var settings = Settings.shared
    @FocusState private var isNotesFieldFocused: Bool

    @State private var showToast = false
    @State private var toastMessage: String?
#if !APPCLIP
    /// TestFlight and Xcode builds only: see `YearInReviewTesterOverride`.
    @State private var isYearInReviewTestingAvailable = false
#endif

    @ObservedObject private var notificationManager: Manager
    
    init(notificationManager: Manager) {
        self.notificationManager = notificationManager
    }
    
    init() where Manager == NotificationManager {
        self.notificationManager = NotificationManager.shared 
    }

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

    @ViewBuilder
    var notificationSettingsContent: some View {
        switch notificationManager.authorizationStatus {
        case .notDetermined:
            // Not yet requested - show Subscribe button
            VStack(alignment: .leading, spacing: 8) {
                Button(action: {
                    Task {
                        let _ = await notificationManager.requestPermission()
                        let generator = UINotificationFeedbackGenerator()
                        generator.notificationOccurred(.success)
                        toastMessage = String(localized: "Notifications enabled", comment: "Toast message when notifications are enabled")
                        showToast = true
                    }
                }) {
                    HStack {
                        Image(systemName: "bell")
                        Text("Subscribe")
                    }
                }

                Text("Get a daily summary from your AI coach after each workout.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .denied:
            // Blocked - show button to go to Settings
            VStack(alignment: .leading, spacing: 8) {
                Button(action: {
                    notificationManager.openAppSettings()
                }) {
                    HStack {
                        Image(systemName: "bell.slash")
                        Text("Notifications Blocked")
                    }
                    .foregroundColor(.secondary)
                }

                Text("Tap to open Settings and enable notifications.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .authorized, .provisional, .ephemeral:
            // Authorized - show subscribed/unsubscribed state
            if notificationManager.isOptedIn {
                // Subscribed
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: {
                        notificationManager.unsubscribe()
                        let generator = UINotificationFeedbackGenerator()
                        generator.notificationOccurred(.warning)
                        toastMessage = String(localized: "Notifications disabled", comment: "Toast message when notifications are disabled")
                        showToast = true
                    }) {
                        HStack {
                            Image(systemName: "bell")
                            Text("Subscribed")
                        }
                        .foregroundColor(Color(.accent))
                    }

                    Text("You'll receive a daily workout summary after logging lifts.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                // Unsubscribed (opted out)
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: {
                        Task {
                            await notificationManager.subscribe()
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.success)
                            toastMessage = String(localized: "Notifications enabled", comment: "Toast message when notifications are enabled")
                            showToast = true
                        }
                    }) {
                        HStack {
                            Image(systemName: "bell.slash")
                            Text("Unsubscribed")
                        }
                        .foregroundColor(.secondary)
                    }

                    Text("Tap to re-enable daily workout summaries.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

        @unknown default:
            EmptyView()
        }
    }

#if !APPCLIP
    /// The year the override opens: the one a review opened today would cover.
    private var yearInReviewTestingYear: Int {
        YearInReviewEligibilityService.reviewYear(at: Date())
    }

    /// Lets a tester open the Year in Review outside December and January, on
    /// their real lifts, and wipe what that left on the phone afterwards.
    private var yearInReviewTestingSection: some View {
        Section {
            Button {
                // `RootView` presents it once this sheet has closed.
                NotificationCoordinator.shared.requestYearInReviewForTesting(year: yearInReviewTestingYear)
            } label: {
                Label {
                    Text("Show Year in Review now", comment: "Settings - TestFlight only - opens the Year in Review out of season")
                } icon: {
                    Image(systemName: "gift")
                }
            }

            Button(role: .destructive) {
                YearInReviewService.resetSavedState(year: yearInReviewTestingYear)
                toastMessage = String(
                    localized: "Year in Review reset",
                    comment: "Settings - TestFlight only - toast after clearing the saved Year in Review"
                )
                showToast = true
            } label: {
                Label {
                    Text("Reset Year in Review", comment: "Settings - TestFlight only - clears the saved Year in Review")
                } icon: {
                    Image(systemName: "arrow.counterclockwise")
                }
            }
        } header: {
            // A product name: the same in every language.
            Text(verbatim: "TestFlight")
        } footer: {
            Text(
                // swiftlint:disable:next line_length
                "Only in test builds. Opens your Year in Review outside December and January, using your real lifts. Reset clears what it saved, so the real one appears in December.",
                comment: "Settings - TestFlight only - explains the Year in Review testing controls"
            )
        }
    }
#endif

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Goals", comment: "Settings - Goals Section")) {
                    Picker(selection: $settings.goal, label: Text("Weightlifting Goal", comment: "Weightlifting Goal")) {
                        ForEach(Settings.Goal.allCases, id: \.self) { goal in
                            Text(goal.description).tag(goal.rawValue)
                        }
                    }
                    .onChange(of: settings.goal) { oldValue, newValue in
                        let generator = UINotificationFeedbackGenerator()
                        generator.notificationOccurred(.success)
                        
                        let goalDescription = Settings.Goal(rawValue: newValue.rawValue)?.description ?? ""
                        toastMessage = String(localized: "Goal updated to \(goalDescription)", comment: "Toast message when goal is changed")
                        showToast = true
                    }

                    Text(goalExplanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("Analysis", comment: "Settings - Analysis Section")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Anything you want your coach to know?", comment: "User notes prompt")
                            .font(.subheadline)
                            .fontWeight(.medium)

                        TextField("e.g., nursing an injury, taking a deload week, limited mobility", text: $settings.userNotes, axis: .vertical)
                            .lineLimit(3...6)
                            .padding(12)
                            .background(Color(.systemGray6).opacity(0.3))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color(.systemGray4).opacity(0.5), lineWidth: 1)
                            )
                            .cornerRadius(8)
                            .focused($isNotesFieldFocused)
                            .submitLabel(.done)
                            .onSubmit {
                                isNotesFieldFocused = false
                            }
                            .onChange(of: settings.userNotes) { oldValue, newValue in
                                // Trim excess characters
                                if newValue.count > maxUserNotesCharacters {
                                    settings.userNotes = String(newValue.prefix(maxUserNotesCharacters))
                                }
                                
                                // Dismiss keyboard if user just added a newline
                                if newValue.last == "\n" {
                                    settings.userNotes = String(newValue.dropLast())
                                    isNotesFieldFocused = false
                                    
                                    let generator = UINotificationFeedbackGenerator()
                                    generator.notificationOccurred(.success)
                                    
                                    toastMessage = String(localized: "Notes saved", comment: "Toast message when user notes are saved")
                                    showToast = true
                                }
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

                Section(header: Text("Notifications", comment: "Settings - Notifications Section")) {
                    notificationSettingsContent
                }

                Section(
                    header: Text("Siri", comment: "Settings - Siri Section"),
                    footer: Text(
                        "Shares misheard exercise names, without your identity, so Siri understands them for everyone.",
                        comment: "Settings - Siri - Footer explaining what sharing does"
                    )
                ) {
                    Toggle(isOn: $settings.contributeSiriCorrections) {
                        Text("Help improve Siri recognition", comment: "Settings - Siri - Toggle to share misheard exercise names")
                    }
                }

                Section(header: Text("Units", comment: "Settings - Units Section")) {
                    Picker(selection: $settings.units, label: Text("Weight Units", comment: "Weight Units")) {
                        ForEach(Settings.Units.allCases, id: \.self) { unit in
                            Text(unit.description).tag(unit.rawValue)
                        }
                    }
                }
#if !APPCLIP
                if isYearInReviewTestingAvailable {
                    yearInReviewTestingSection
                }
#endif
            }
            .navigationTitle(String(localized: "Settings", comment: "Settings"))
#if !APPCLIP
            .task {
                isYearInReviewTestingAvailable = await YearInReviewTesterOverride.isAvailable()
            }
#endif
        }
        .toast(
            isPresenting: $showToast,
            duration: 2,
            tapToDismiss: true,
            offsetY: 40,
            alert: {
                AlertToast(
                    displayMode: .hud,
                    type: .regular,
                    title: toastMessage ?? ""
                )
            },
            onTap: {},
            completion: { toastMessage = nil }
        )
        .analyticsScreen(name: "Settings")
        .accentColor(Color(.accent))
        .onAppear {
            Task {
                await notificationManager.refreshAuthorizationStatus()
            }
        }
    }
}

struct SettingsView_Preview: PreviewProvider {
    static var previews: some View {
        Group {
            // State 1: Permission granted + opted-in (subscribed)
            SettingsView(
                notificationManager: MockNotificationManager(
                    authorizationStatus: .authorized,
                    isOptedIn: true
                )
            )
            .previewDisplayName("Subscribed")
            
            // State 2: Permission granted + opted-out (unsubscribed)
            SettingsView(
                notificationManager: MockNotificationManager(
                    authorizationStatus: .authorized,
                    isOptedIn: false
                )
            )
            .previewDisplayName("Unsubscribed")
            
            // State 3: Permission not requested
            SettingsView(
                notificationManager: MockNotificationManager(
                    authorizationStatus: .notDetermined,
                    isOptedIn: false
                )
            )
            .previewDisplayName("Not Requested")
            
            // State 4: Permission denied/blocked
            SettingsView(
                notificationManager: MockNotificationManager(
                    authorizationStatus: .denied,
                    isOptedIn: false
                )
            )
            .previewDisplayName("Blocked")
        }
    }
}
