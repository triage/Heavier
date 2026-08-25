//
//  RootView.swift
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

struct RootView: View {

    /// The three root destinations. Named `RootTab` rather than `Tab` so it does
    /// not shadow SwiftUI's `Tab`, which builds the tabs themselves below.
    enum RootTab: Hashable {
        case exercises
        case calendar
        case analysis

        var icon: Image {
            switch self {
            case .exercises:
                return Image(systemName: "list.dash")
            case .calendar:
                return Image(systemName: "calendar")
            case .analysis:
                return Image(systemName: "brain")
            }
        }

        /// VoiceOver only - the tabs themselves are deliberately icon-only.
        var accessibilityLabel: Text {
            switch self {
            case .exercises:
                return Text("Exercises")
            case .calendar:
                return Text("Calendar")
            case .analysis:
                return Text("Analysis")
            }
        }
    }

    @Environment(\.managedObjectContext) var context

    @State private var selectedTab: RootTab = .exercises
    @State var settingsVisible: Bool = false

    @StateObject private var trendsService = WorkoutTrendsService()
    @State private var planService = PlanService()
    @StateObject private var notificationCoordinator = NotificationCoordinator.shared
    @State private var showTrendsModal: Bool = false
    @State private var trendsModalDate: Date = Date()
    @State private var showNotificationPermissionPrompt: Bool = false
    @State private var showWorkoutSummary: Bool = false
    /// Whether the brain/analysis tab is shown at all. The tab submits a
    /// user's whole history to a paid agent run, so it stays hidden — not
    /// just disabled — until there's enough history for that to be worth it.
    @State private var isAnalysisEligible: Bool = false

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

#if !APPCLIP
    private var analysisStatsService: AnalysisStatsService {
        AnalysisStatsService(context: context)
    }

    /// Re-derives tab eligibility from the current history. Cheap (a
    /// dictionary fetch, no `Lift` faulting), so it's fine to call on every
    /// save rather than only once per launch.
    private func refreshAnalysisEligibility() {
#if DEBUG
        // `-mockAnalysis` runs the tab off canned data, so the store it would
        // normally be judged on is beside the point — show the tab regardless.
        if ProcessInfo.processInfo.arguments.contains("-mockAnalysis") {
            isAnalysisEligible = true
            // Nothing else in a mock run is interesting; open straight onto it.
            selectedTab = .analysis
            return
        }
#endif
        isAnalysisEligible = analysisStatsService.stats().isEligibleForAnalysis
        if !isAnalysisEligible, selectedTab == .analysis {
            selectedTab = .exercises
        }
    }
#endif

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
    
    /// Sparkles + gear, shared by every tab. Each tab owns its own
    /// `NavigationStack`, so this is applied three times rather than once.
    @ToolbarContentBuilder
    private var rootToolbar: some ToolbarContent {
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

    var body: some View {
        // Each tab holds its own NavigationStack. That is what lets a pushed
        // ExerciseView hide the tab bar via `.toolbar(.hidden, for: .tabBar)`;
        // a single stack wrapping the TabView could not.
        TabView(selection: $selectedTab) {
            Tab(value: RootTab.exercises) {
                NavigationStack {
                    ListView()
                        .toolbar { rootToolbar }
                }
            } label: {
                RootTab.exercises.icon
                    .accessibilityLabel(RootTab.exercises.accessibilityLabel)
            }

            Tab(value: RootTab.calendar) {
                NavigationStack {
                    RootCalendarView(context: context)
                        .toolbar { rootToolbar }
                }
            } label: {
                RootTab.calendar.icon
                    .accessibilityLabel(RootTab.calendar.accessibilityLabel)
            }

#if !APPCLIP
            // Full app only: the analysis submits the user's whole history and
            // watches a job in Firestore, neither of which belongs in a clip.
            // Hidden, not just disabled, until there's enough history for the
            // server to accept a job at all — see `isAnalysisEligible`.
            if isAnalysisEligible {
                Tab(value: RootTab.analysis) {
                    NavigationStack {
                        AnalysisView()
                            .toolbar { rootToolbar }
                    }
                } label: {
                    RootTab.analysis.icon
                        .accessibilityLabel(RootTab.analysis.accessibilityLabel)
                }
            }
#endif
        }
        .accentColor(Color(.accent))
        .sheet(isPresented: $settingsVisible, content: {
            SettingsView()
        })
        .onAppear {
            let _ = UserFeatureMessaging.shared
#if !APPCLIP
            refreshAnalysisEligibility()
#endif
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
#if !APPCLIP
            refreshAnalysisEligibility()
#endif
            Task {
#if !APPCLIP
                await ExerciseLookupSiriTip.appForegrounded.donate()
#endif
            }
        }
#if !APPCLIP
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)) { _ in
            // Catches a lifter crossing the eligibility threshold mid-session
            // (e.g. logging their 20th training day) without waiting for a
            // background/foreground cycle.
            refreshAnalysisEligibility()
        }
#endif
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
#if !APPCLIP
        .onReceive(notificationCoordinator.$pendingAnalysisJobId) { jobId in
            guard jobId != nil else {
                return
            }
            // The tab is only hidden below the eligibility threshold, and a
            // user who has a finished analysis is well past it — but the push
            // can arrive before this launch has computed that.
            refreshAnalysisEligibility()
            selectedTab = .analysis
            // `AnalysisView` reattaches to the in-flight job on appear, so the
            // report is on screen without the id having to be threaded through.
            notificationCoordinator.pendingAnalysisJobId = nil
        }
#endif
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
            RootView()
                .environment(\.colorScheme, ColorScheme.dark)
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
