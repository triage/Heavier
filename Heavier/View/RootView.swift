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

// The app shell owns presentation state for several flows; keep this rule from
// turning the feature's build into a lint failure as those flows evolve.
// swiftlint:disable type_body_length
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
    /// The year a Year in Review is on offer for, if any: review season and
    /// enough training that year. Drives the toolbar's gift button.
    @State private var yearInReviewYear: Int?
    /// Non-nil while the Year in Review is presented.
    @State private var yearInReviewService: YearInReviewService?
    /// Whether the presented review skips its title card for the slides.
    @State private var yearInReviewOpensOnContent = false
    /// A review asked for while another sheet was up. Presented from that
    /// sheet's `onDismiss`, since SwiftUI can't stack a second modal on it.
    @State private var queuedYearInReview: YearInReviewRequest?
#endif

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

    private var yearInReviewEligibilityService: YearInReviewEligibilityService {
        YearInReviewEligibilityService(context: context)
    }

    /// Re-derives whether a Year in Review is on offer and, when
    /// `autoPresent`, opens it — once per year, the first launch or
    /// foreground after it becomes available.
    private func refreshYearInReview(autoPresent: Bool) {
#if DEBUG
        // `-mockYearInReview` presents it off canned data, whatever the date.
        if let mock = YearInReviewService.launchArgumentConfigured() {
            yearInReviewYear = mock.year
            if autoPresent, yearInReviewService == nil {
                yearInReviewService = mock
            }
            return
        }
#endif
        yearInReviewYear = yearInReviewEligibilityService.eligibleYear()
        // Never close a sheet the user opened just to auto-present: wait for
        // the next launch or foreground instead, uncounted.
        guard autoPresent,
              !isAnotherModalPresented,
              let year = yearInReviewYear,
              !YearInReviewService.hasBeenPresented(year: year) else {
            return
        }
        presentYearInReview(year: year)
    }

    /// The sheets `RootView` itself presents. While one is up, presenting the
    /// review from here would silently do nothing.
    private var isAnotherModalPresented: Bool {
        settingsVisible || showTrendsModal || showWorkoutSummary
    }

    /// Opens the review the user asked for (a push tap or the Analysis
    /// banner). An open sheet is closed first; the review follows from that
    /// sheet's `onDismiss`, once it is really gone.
    private func openYearInReview(_ request: YearInReviewRequest) {
        guard isAnotherModalPresented else {
            present(request)
            return
        }
        queuedYearInReview = request
        settingsVisible = false
        showTrendsModal = false
        showWorkoutSummary = false
    }

    /// Called from each sheet's `onDismiss`.
    private func presentQueuedYearInReview() {
        guard let request = queuedYearInReview, !isAnotherModalPresented else {
            return
        }
        queuedYearInReview = nil
        present(request)
    }

    private func present(_ request: YearInReviewRequest) {
        presentYearInReview(
            year: request.year,
            opensOnContent: request.opensOnContent,
            marksPresented: request.countsAsPresentation
        )
    }

    private func presentYearInReview(year: Int, opensOnContent: Bool = false, marksPresented: Bool = true) {
        if yearInReviewService != nil {
            if notificationCoordinator.isYearInReviewOnScreen {
                return
            }
            // Set but never shown: a presentation SwiftUI dropped (a sheet
            // from deeper in the app was up). Start over rather than leave
            // every way of opening it dead.
            yearInReviewService = nil
        }
        yearInReviewOpensOnContent = opensOnContent
#if DEBUG
        if let mock = YearInReviewService.launchArgumentConfigured() {
            yearInReviewService = mock
            return
        }
#endif
        guard let service = YearInReviewService.live(year: year, eligibility: yearInReviewEligibilityService) else {
            return
        }
        if marksPresented {
            YearInReviewService.markPresented(year: year)
        }
        yearInReviewService = service
    }

    private var isYearInReviewPresented: Binding<Bool> {
        Binding(
            get: { yearInReviewService != nil },
            set: { isPresented in
                if !isPresented {
                    yearInReviewService = nil
                }
            }
        )
    }
#endif

    var trendsToolbarItem: AnyView? {
        switch trendsService.state {
        case .loading, .dismissed, .ready, .failed:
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
#if !APPCLIP
            if let year = yearInReviewYear {
                Button {
                    presentYearInReview(year: year)
                } label: {
                    Image(systemName: "gift.fill")
                }
                .accessibilityLabel(Text("Year in Review", comment: "Toolbar button that opens the Year in Review"))
            }
#endif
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
        .sheet(isPresented: $settingsVisible, onDismiss: {
#if !APPCLIP
            presentQueuedYearInReview()
#endif
        }, content: {
            SettingsView()
        })
        .onAppear {
            let _ = UserFeatureMessaging.shared
#if !APPCLIP
            refreshAnalysisEligibility()
            refreshYearInReview(autoPresent: true)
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
            // The season can open while the app sits in the background.
            refreshYearInReview(autoPresent: true)
#endif
            Task {
#if !APPCLIP
                await ExerciseLookupSiriTip.appForegrounded.donate()
#endif
                // A long-lived process only ran the pipeline once, at onAppear, so
                // trends went stale after a date rollover. `needsFetchForToday` keeps
                // this from refetching on every app switch.
                if trendsService.needsFetchForToday {
                    await loadTrendsIfNeeded()
                }
            }
        }
#if !APPCLIP
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)) { _ in
            // Catches a lifter crossing the eligibility threshold mid-session
            // (e.g. logging their 20th training day) without waiting for a
            // background/foreground cycle.
            refreshAnalysisEligibility()
            // Mid-session, only the toolbar button appears; the review never
            // interrupts someone who is logging a lift.
            refreshYearInReview(autoPresent: false)
        }
        .fullScreenCover(isPresented: isYearInReviewPresented, onDismiss: {
            presentTrendsIfNeeded(trendsService.trends)
        }) {
            if let yearInReviewService {
                YearInReviewView(service: yearInReviewService, opensOnContent: yearInReviewOpensOnContent)
            }
        }
#endif
        .onReceive(trendsService.$trends) { markdown in
            // `@Published` emits before the property changes, so pass the new
            // value along rather than reading `trendsService.trends`.
            presentTrendsIfNeeded(markdown)
        }
        .sheet(isPresented: $showTrendsModal, onDismiss: {
            // Clear the published trends so we don't automatically re-present
            trendsService.state = .dismissed
#if !APPCLIP
            presentQueuedYearInReview()
#endif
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
            } else if trendsService.state == .loading {
                // Show a loading view while trends are being fetched. Only while
                // they actually are: every other state without trends text resolves
                // to the message below, so the spinner can't outlive the request.
                VStack {
                    ProgressView()
                        .progressViewStyle(.circular)
                    Text("Loading trends...")
                        .padding(.top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if trendsService.state == .failed {
                TrendsUnavailableView(
                    title: "Couldn't load your trends",
                    message: trendsService.errorMessage
                ) {
                    Task {
                        await loadTrendsIfNeeded()
                    }
                }
            } else {
                // Not enough history for the analysis to be worth running.
                TrendsUnavailableView(
                    title: "No trends yet",
                    message: "Log a few more workouts and your trends will show up here."
                ) {
                    Task {
                        await loadTrendsIfNeeded()
                    }
                }
            }
        }
        .sheet(isPresented: $showWorkoutSummary, onDismiss: {
#if !APPCLIP
            presentQueuedYearInReview()
#endif
        }, content: {
            WorkoutSummaryView()
        })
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
        .onReceive(notificationCoordinator.$pendingYearInReview) { request in
            guard let request else {
                return
            }
            // Opens that year's review whether or not it was auto-presented
            // already. The service reattaches to the job it left running, so
            // the finished review is on screen as soon as the listener fires.
            openYearInReview(request)
            notificationCoordinator.pendingYearInReview = nil
        }
#endif
    }

    /// Presents the trends modal when the service has published trends, but
    /// only once per calendar date.
    private func presentTrendsIfNeeded(_ markdown: String?) {
        guard let md = markdown, !md.isEmpty else { return }
#if !APPCLIP
        // Two modals can't be up at once. Wait for the Year in Review to be
        // dismissed — its `onDismiss` calls back here — rather than spend
        // today's showing on a presentation that can't happen.
        guard yearInReviewService == nil else { return }
#endif

        let today = Self.ymdString(Date())
        let lastShown = UserDefaults.standard.string(forKey: Self.trendsLastShownKey)

        if lastShown != today {
            trendsModalDate = Date()
            showTrendsModal = true
            UserDefaults.standard.set(today, forKey: Self.trendsLastShownKey)
        }
    }

    private func loadTrendsIfNeeded() async {
        // Run the trends streaming and the recommendation→plan pipeline in parallel.
        // Both need the movement-type recommendation; the service coalesces them into
        // a single callable invocation, and the recommendation returns much faster than
        // the full trends stream, so the plan cache is ready before the user opens the
        // sheet. Errors are surfaced through `trendsService.state`, not thrown from here.
        async let trendsResult: Void = {
            do { try await trendsService.fetchTrends() } catch {}
        }()
        async let planResult: Void = loadPlanForRecommendation()
        _ = await (trendsResult, planResult)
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

// swiftlint:enable type_body_length

/// Shown in place of the trends sheet when the pipeline failed. Without it a
/// failed fetch left the sheet on an indefinite spinner with no way to retry.
private struct TrendsUnavailableView: View {
    let title: String
    let message: String?
    let retry: () -> Void

    private enum Constants {
        /// Spacing between the icon, copy and retry button
        static let stackSpacing: CGFloat = 16
        /// Inset keeping the message off the sheet's edges
        static let horizontalPadding: CGFloat = 32
        /// Point size of the warning glyph
        static let iconSize: CGFloat = 36
    }

    var body: some View {
        VStack(spacing: Constants.stackSpacing) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: Constants.iconSize))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, Constants.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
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
