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
import TipKit

struct ContentView: View {

    let viewType: RootView.ViewType

    private var searchHidden: Bool = true

    @Environment(\.managedObjectContext) var context

    @State var daySelected: DateComponents?
    @State private var safeAreaInsets: EdgeInsets = .init()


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
        .readSafeAreaInsets(into: $safeAreaInsets)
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

    @StateObject private var trendsService = WorkoutTrendsService()
    @State private var planService = PlanService()
    @StateObject private var notificationCoordinator = NotificationCoordinator.shared
    @State private var showTrendsModal: Bool = false
    @State private var trendsModalDate: Date = Date()
    @State private var showNotificationPermissionPrompt: Bool = false
    @State private var showWorkoutSummary: Bool = false
    
#if !APPCLIP
    private let exerciseLookupSiriTip = ExerciseLookupSiriTip()
    private let recordLiftSiriTip = RecordLiftSiriTip()
#endif

    private static let trendsLastShownKey = "workoutTrends:lastShownDate"

    private enum Constants {
        /// Number of times user must open trends view before showing notification permission prompt
        static let notificationPromptOpenCountThreshold = 3
        /// Delay before showing notification permission prompt (allows trends view to render first)
        static let notificationPromptDelaySeconds: TimeInterval = 0.5
    }

    private static func ymdString(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    private var todayWorkoutStatusService: TodayWorkoutStatusService {
        TodayWorkoutStatusService(context: context)
    }

    var trendsToolbarItem: AnyView? {
        switch trendsService.state {
        case .loading, .dismissed, .ready:
            return AnyView(
                Button(action: {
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
        .onAppear {
            let _ = UserFeatureMessaging.shared
            Task {
#if !APPCLIP
                await ExerciseLookupSiriTip.appForegrounded.donate()
#endif
                await loadTrendsIfNeeded()
            }
        }
        .onReceive(UserFeatureMessaging.shared) { feature in
            if feature == .appReview {
                requestReview()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task {
#if !APPCLIP
                await ExerciseLookupSiriTip.appForegrounded.donate()
#endif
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
            if todayWorkoutStatusService.hasCompletedWorkoutWithElapsedTime() {
                WorkoutSummaryView()
            } else if let trendsText = trendsService.trends {
                TodayView(
                    date: trendsModalDate,
                    trendsText: trendsText,
                    plan: Binding(
                        get: { planService.plan },
                        set: { planService.plan = $0 }
                    ),
                    movementTypes: (trendsService.movementTypeRecommendation ?? [])
                        .compactMap { MovementType(rawValue: $0) },
                    onSettingsChanged: {
                        // Clear cache and refetch trends + plan via the parallel pipeline.
                        trendsService.clearCache()
                        Task {
                            await loadTrendsIfNeeded()
                        }
                    })
                    .onAppear {
                        // Increment open count
                        UserDefaults.workoutTrendsViewOpenCount += 1

                        // Show notification permission prompt after threshold opens if not already shown
                        if UserDefaults.workoutTrendsViewOpenCount == Constants.notificationPromptOpenCountThreshold &&
                           !UserDefaults.notificationPermissionPromptShown {
                            // Delay slightly so the trends view appears first
                            DispatchQueue.main.asyncAfter(deadline: .now() + Constants.notificationPromptDelaySeconds) {
                                showNotificationPermissionPrompt = true
                            }
                        }
                    }
                    .sheet(isPresented: $showNotificationPermissionPrompt) {
                        NotificationPermissionView {
                            showNotificationPermissionPrompt = false
                        }
                    }
            } else {
                // Show a loading view while trends are being refetched
                VStack {
                    ProgressView()
                        .progressViewStyle(.circular)
                    Text("Loading trends...")
                        .padding(.top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            // Run the trends streaming and the recommendation→plan pipeline in parallel.
            // fetchTrends internally re-fetches the movement-type recommendation, but the
            // dedicated fetchMovementTypeRecommendation call returns much faster than the
            // full trends stream, so the plan cache is ready well before the user opens
            // the sheet.
            async let trendsResult: Void = {
                do { try await trendsService.fetchTrends() } catch {}
            }()
            async let planResult: Void = loadPlanForRecommendation()
            _ = await (trendsResult, planResult)
        }
    }

    private func loadPlanForRecommendation() async {
        do {
            let recommendation = try await trendsService.fetchMovementTypeRecommendation()
            let movementTypes = recommendation.compactMap { MovementType(rawValue: $0) }
            guard !movementTypes.isEmpty else { return }
            _ = await planService.fetchPlan(for: movementTypes)
        } catch {}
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
