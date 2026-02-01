//
//  ContentView.swift
//  Overload
//
//  Created by Eric Schulte on 9/22/20.
//

import SwiftUI
import CoreData
import Combine
import AppIntents
import StoreKit

struct ContentView: View {
    
    let viewType: RootView.ViewType

    private var searchHidden: Bool = true
    
    @Environment(\.managedObjectContext) var context
    
    @State var daySelected: DateComponents?
    
    init(viewType: RootView.ViewType) {
        self.viewType = viewType
        searchHidden = viewType == .calendar
    }
    
    var body: some View {
        VStack {
            if viewType == .calendar {
                RootCalendarView(context: context)
            } else {
                ListView()
                    .navigationTitle("Exercises")
            }
        }
    }
}

struct RootView: View {

    enum ViewType {
        case list
        case calendar

        var icon: Image {
            if self == .calendar {
                return Image(systemName: "calendar")
            } else {
                return Image(systemName: "list.dash")
            }
        }

        func toggled() -> ViewType {
            return self == .calendar ? .list : .calendar
        }

        mutating func toggle() {
            if self == .calendar {
                self = .list
            } else {
                self = .calendar
            }
        }
    }

    @Environment(\.managedObjectContext) var context

    @State var viewType: ViewType = .list
    @State var settingsVisible: Bool = false
    @State var announcementsToDisplay: [UserFeatureMessaging.Feature] = []

    @StateObject private var trendsService = WorkoutTrendsService()
    @StateObject private var notificationCoordinator = NotificationCoordinator.shared
    @State private var showTrendsModal: Bool = false
    @State private var trendsModalDate: Date = Date()
    @State private var showNotificationPermissionPrompt: Bool = false
    @State private var showWorkoutSummary: Bool = false

    private static let trendsLastShownKey = "workoutTrends:lastShownDate"

    private static func ymdString(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    /// Checks if the user has worked out today and their last lift was more than 1 hour ago.
    /// Returns true if both conditions are met, indicating we should show WorkoutSummaryView instead of WorkoutTrendsView.
    private func shouldShowWorkoutSummaryInsteadOfTrends() -> Bool {
        let dateComponents = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        guard let fetchRequest = Lift.CoreData.fetchRequest(day: dateComponents) else {
            return false
        }
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]

        guard let liftsToday = try? context.fetch(fetchRequest), !liftsToday.isEmpty else {
            return false
        }

        // Get the most recent lift (first in descending order)
        guard let mostRecentLift = liftsToday.first, let lastTimestamp = mostRecentLift.timestamp else {
            return false
        }

        // Check if more than 1 hour has passed since the last lift
        let oneHourAgo = Date().addingTimeInterval(-60 * 60)
        return lastTimestamp < oneHourAgo
    }

    func didAcknowledge(feature: UserFeatureMessaging.Feature) {
        announcementsToDisplay.removeAll { found in
            found == feature
        }
    }

    var trendsToolbarItem: AnyView? {
        switch trendsService.state {
        case .loading:
            return AnyView(
                ProgressView()
                    .progressViewStyle(.circular)
            )
        case .dismissed, .ready:
            return AnyView(
                Button(action: {
                    // tapped trends button
                    showTrendsModal = true
                }, label: {
                    Image(systemName: "sparkles")
                        .sfDisplay(.bold, size: Theme.Font.Size.large)
                        .foregroundStyle(Color(.liftDateForeground))
                })
            )
        default:
            return nil
        }
    }
    
    @Environment(\.requestReview) var requestReview
    
    var body: some View {
        NavigationStack {
            ContentView(viewType: viewType)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: {
                            viewType.toggle()
                        }) {
                            viewType.toggled().icon
                        }
                    }
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        if let trendsItem = trendsToolbarItem {
                            trendsItem
                        }
                        Button(action: {
                            settingsVisible.toggle()
                        }) {
                            Image(systemName: "gear")
                        }
                    }
                }
        }
        .accentColor(Color(.accent))
        .edgesIgnoringSafeArea([.top, .bottom])
        .sheet(isPresented: $settingsVisible, content: {
            SettingsView()
        })
        .if(announcementsToDisplay.contains(.siri)) { view in
            view.overlay {
                SiriGuideView(didAcknowledge: didAcknowledge)
            }
        }
        .onAppear {
            let _ = UserFeatureMessaging.shared
            Task {
                await loadTrendsIfNeeded()
            }
        }
        .onReceive(UserFeatureMessaging.shared) { feature in
            announcementsToDisplay.append(feature)
            if feature == .appReview {
                requestReview()
            }
        }
        .onReceive(trendsService.$trends) { markdown in
            // Present the trends modal when the service publishes a non-nil markdown string,
            // but only once per calendar date.
            guard let md = markdown, !md.isEmpty else { return }

            let today = Self.ymdString(Date())
            let lastShown = UserDefaults.standard.string(forKey: Self.trendsLastShownKey)

            if lastShown != today {
                trendsModalDate = Date()
                showTrendsModal = true
                UserDefaults.standard.set(today, forKey: Self.trendsLastShownKey)
            }
        }
        .sheet(isPresented: $showTrendsModal, onDismiss: {
            // Clear the published trends so we don't automatically re-present
            trendsService.state = .dismissed
        }) {
            if shouldShowWorkoutSummaryInsteadOfTrends() {
                WorkoutSummaryView()
            } else {
                WorkoutTrendsView(date: trendsModalDate, trendsText: trendsService.trends!)
                    .onAppear {
                        // Increment open count
                        UserDefaults.workoutTrendsViewOpenCount += 1

                        // Show notification permission prompt on 3rd open if not already shown
                        if UserDefaults.workoutTrendsViewOpenCount == 3 &&
                           !UserDefaults.notificationPermissionPromptShown {
                            // Delay slightly so the trends view appears first
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                showNotificationPermissionPrompt = true
                            }
                        }
                    }
                    .sheet(isPresented: $showNotificationPermissionPrompt) {
                        NotificationPermissionView {
                            showNotificationPermissionPrompt = false
                        }
                    }
            }
        }
        .sheet(isPresented: $showWorkoutSummary) {
            WorkoutSummaryView()
        }
        .onReceive(notificationCoordinator.$showWorkoutSummary) { shouldShow in
            if shouldShow {
                showWorkoutSummary = true
                // Reset the coordinator state
                notificationCoordinator.showWorkoutSummary = false
            }
        }
    }

    private func loadTrendsIfNeeded() async {
        Task {
            do {
                try await trendsService.fetchTrends()
            } catch {}
        }
    }
}

struct RootView_Previews: PreviewProvider {
    @State static var text = ""
    static var previews: some View {
        Group {
            RootView()
                .previewDisplayName("Light")
            RootView()
                .colorScheme(.dark)
                .previewDisplayName("Dark")
            RootView(viewType: .calendar)
            RootView(viewType: .calendar)
                .environment(\.colorScheme, ColorScheme.dark)
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
