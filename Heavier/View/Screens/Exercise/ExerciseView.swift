//
//  ExerciseView.swift
//  Overload
//
//  Created by Eric Schulte on 9/27/20.
//

import Foundation
import SwiftUI
import CoreData
import UIKit
import Combine
import AlertToast
import ConfettiSwiftUI
import FirebaseAnalytics

struct ExerciseView: View {

    /// The three ways of looking at one exercise's history. All show the same lifts;
    /// only the shape changes, which is why they sit behind a segmented control
    /// rather than becoming separate screens.
    /// Case order is the segmented control's order.
    enum Section: String, CaseIterable, Identifiable {
        case history
        case calendar
        case charts

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .history:
                return "clock"
            case .calendar:
                return "calendar"
            case .charts:
                return "chart.xyaxis.line"
            }
        }

        /// VoiceOver only - the control itself is icon-only.
        var label: String {
            switch self {
            case .calendar:
                return String(localized: "Calendar", comment: "Exercise section - calendar")
            case .charts:
                return String(localized: "Charts", comment: "Exercise section - charts")
            case .history:
                return String(localized: "History", comment: "Exercise section - history")
            }
        }
    }

    private enum Constants {
        /// Inset between the segmented control and the glass capsule behind it.
        static let pickerHorizontalPadding: CGFloat = 6.0
        static let pickerVerticalPadding: CGFloat = 6.0
        /// Clearance above the bottom edge. Without it the control lands on the
        /// home indicator, where the system's edge gesture swallows taps on it.
        static let pickerBottomClearance: CGFloat = 28.0
        /// Carries the reader's last section choice across every ExerciseView
        /// and across launches, so returning to any exercise resumes the view
        /// they were last reading in.
        static let sectionStorageKey = "exercise_section"
    }

    let exercise: Exercise
    let recommendedLift: RecommendedLiftResponse?

    @AppStorage(Constants.sectionStorageKey) private var section: Section = .history
    @State private var confettiCounter: Int = 10
    @State private var liftViewPresented = false
    /// Set by the calendar or the history list; drives the push to a single date.
    @State private var dateSelected: Date?
    /// Owned here so switching sections doesn't reset the reader's chart zoom.
    @State private var chartWindow: ChartTimeWindow?

    @State private var lifts: LiftsObservable
    @State var toastMessage: Lift.Toast?
    @State var showToast = false
    @State private var recommendedLiftService: RecommendedLiftService

    @Environment(\.managedObjectContext) var context
    @Environment(\.scenePhase) private var scenePhase

    init?(
        exercise: Exercise?,
        managedObjectContext: NSManagedObjectContext,
        recommendedLift: RecommendedLiftResponse? = nil
    ) {
        guard let exercise = exercise else {
            return nil
        }
        self.exercise = exercise
        self.recommendedLift = recommendedLift

        _lifts = .init(
            wrappedValue: LiftsObservable(
                exercise: exercise,
                context: managedObjectContext,
                ascending: false
            )
        )

        _recommendedLiftService = .init(
            wrappedValue: RecommendedLiftService(
                exercise: exercise,
                recommendedLift: recommendedLift
            )
        )
    }

    enum Confetti {
        static let radius = 400.0
        static let duration = 2.0
    }

    /// Opening this exercise right after Siri failed to understand it (fail, fail, then look it
    /// up by hand) teaches Siri the mishearing, unless a lift recorded here claims it first
    /// (`SiriExerciseCorrectionService.exerciseViewStarted`).
    private func siriCorrectionsViewStarted() {
#if !APPCLIP
        guard let exerciseName = exercise.name else { return }
        SiriExerciseCorrectionService(context: PersistenceController.shared.container.viewContext)
            .exerciseViewStarted(exerciseName: exerciseName)
#endif
    }

    /// Looking at an exercise usually comes just before recording it with Siri, so start the
    /// functions Siri waits on now (`SiriFunctionWarmer`).
    private func warmSiriFunctions() {
#if !APPCLIP
        Task { await SiriFunctionWarmer.shared.warmIfNeeded() }
#endif
    }

    private func siriCorrectionsViewEnded() {
#if !APPCLIP
        let corrections = SiriExerciseCorrectionService(context: PersistenceController.shared.container.viewContext)
        if corrections.exerciseViewEnded() != nil {
            Task { await corrections.sendPendingChecks() }
        }
#endif
    }

    func startConfetti() {
        confettiCounter = 300
        withAnimation(.easeOut(duration: Confetti.duration)) {
            confettiCounter = 0
        }
    }

    var recommendationToolbarItem: AnyView? {
        switch recommendedLiftService.state {
        case .loading:
            return AnyView(
                ProgressView()
                    .progressViewStyle(.circular)
            )
        default:
            return nil
        }
    }

    private var hasLifts: Bool {
        !lifts.lifts.isEmpty
    }

    // MARK: - Sections

    @ViewBuilder private var sectionContent: some View {
        switch section {
        case .calendar:
            EquatableView(
                content: ExerciseCalendar(
                    lifts: $lifts.lifts,
                    dateSelected: $dateSelected
                )
            )
        case .charts:
            ExerciseChartsView(lifts: lifts.lifts, window: $chartWindow)
        case .history:
            OlderLifts(exercise: exercise, dateSelected: $dateSelected)
        }
    }

    /// Floats above the scrolling content so the sections stay switchable from
    /// anywhere in a long history.
    private var sectionPicker: some View {
        Picker(String(localized: "Section", comment: "Exercise section picker"), selection: $section) {
            ForEach(Section.allCases) { section in
                Image(systemName: section.icon)
                    .accessibilityLabel(Text(section.label))
                    .tag(section)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, Constants.pickerHorizontalPadding)
        .padding(.vertical, Constants.pickerVerticalPadding)
        .modifier(FloatingControlBackground())
        .padding(.horizontal, Theme.Spacing.edgesDefault)
        .padding(.bottom, Constants.pickerBottomClearance)
    }

    private var noLifts: some View {
        Text("No lifts recorded yet")
            .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .frame(
                minWidth: 0,
                maxWidth: .infinity,
                minHeight: 0,
                maxHeight: .infinity,
                alignment: .topLeading
            )
            .padding(.horizontal, Theme.Spacing.edgesDefault)
            .padding(.top, Theme.Spacing.medium)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
                if hasLifts {
                    RecommendedLift(
                        exercise: exercise,
                        service: recommendedLiftService
                    )
                    sectionContent
                } else {
                    noLifts
                }
            }
        }
        .analyticsScreen(name: "Exercise")
        .onAppear(perform: siriCorrectionsViewStarted)
        .onAppear(perform: warmSiriFunctions)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { warmSiriFunctions() }
        }
        .onDisappear(perform: siriCorrectionsViewEnded)
        .navigationDestination(item: $dateSelected) { date in
            ExerciseOnDate(exercise: exercise, date: date, context: context)
        }
        .onReceive(lifts) { updateType in
            switch updateType {
            case .inserted(let lift, let didMeetGoal):
                toastMessage = lift.toast(reason: .inserted)
                if didMeetGoal {
                    startConfetti()
                }
            case .updated(let lift):
                toastMessage = lift.toast(reason: .updated)
                // An edit can change whether today's goal needs adjusting
                Task { await recommendedLiftService.refreshProgress() }
            }
        }
        // Re-judge today's goal as lifts are added or deleted, so the card adjusts it once
        // it's clear the lifter won't hit it (same rules as the Siri reply).
        .onChange(of: lifts.lifts) { _, _ in
            Task { await recommendedLiftService.refreshProgress() }
        }
        .onChange(of: toastMessage) { _, _ in
            showToast = toastMessage != nil
        }
        .confettiCannon(
            counter: $confettiCounter,
            num: 50,
            rainHeight: 600,
            openingAngle: .degrees(0),
            closingAngle: .degrees(180),
            radius: Confetti.radius
        )
        .toast(
            isPresenting: $showToast,
            duration: 4,
            tapToDismiss: true,
            alert: {
                AlertToast(
                    displayMode: .hud,
                    type: .regular,
                    title: toastMessage?.title ?? "",
                    subTitle: toastMessage?.subtitle ?? ""
                )
            },
            onTap: {},
            completion: { toastMessage = nil }
        )
        // Attached after the confetti and toast overlays so the control layers
        // above them rather than underneath.
        .safeAreaInset(edge: .bottom) {
            if hasLifts {
                sectionPicker
            }
        }
        .navigationTitle(exercise.name ?? "")
        // Owned here rather than at the call sites: ExerciseView is pushed from
        // the exercises list, from the calendar's day view, and from the trends
        // sheet, so hiding the bar once here covers every path.
        .toolbar(.hidden, for: .tabBar)
        .toolbar(
            content: {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if let recommendationItem = recommendationToolbarItem {
                        recommendationItem
                    }
                    Button(action: {
                        liftViewPresented = true
                    }, label: {
                        Image(systemName: "plus")
                            .font(.system(size: Theme.Font.Size.large))
                    })
                }
            }
        ).sheet(isPresented: $liftViewPresented) {
            LiftView(exercise: exercise, lift: lifts.lifts.first, presented: $liftViewPresented)
        }
    }
}

/// Liquid Glass behind the floating control on iOS 26, and a material with a soft
/// shadow below it, so the control reads as separate from the content either way.
private struct FloatingControlBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // Glass goes behind the control rather than wrapping it, so the
            // segmented control keeps its own hit testing.
            content.background(Capsule().glassEffect(.regular, in: Capsule()))
        } else {
            content
                .background(
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .shadow(
                            color: .black.opacity(FloatingControlConstants.shadowOpacity),
                            radius: FloatingControlConstants.shadowRadius
                        )
                )
        }
    }
}

/// Belongs to `FloatingControlBackground`, which cannot reach `ExerciseView.Constants`.
private enum FloatingControlConstants {
    /// Below iOS 26 there is no glass to separate the control from the content
    /// scrolling underneath, so a soft shadow does that job instead.
    static let shadowRadius: CGFloat = 8.0
    static let shadowOpacity: Double = 0.15
}

struct ExerciseView_Previews: PreviewProvider {

    static var previews: some View {
        Settings.shared.units = .metric

        let exercise = Exercise(context: PersistenceController.preview.container.viewContext)
        exercise.name = "Romanian Deadlift"
        exercise.id = UUID()
        var lifts = [Lift]()
        for index in 0...60 {
            let lift = Lift(context: PersistenceController.preview.container.viewContext)
            lift.reps = 10
            lift.sets = 3
            lift.notes = "Light weight, baby!"
            lift.weight = Float(60 + index)
            lift.id = UUID()
            lift.timestamp = Date().addingTimeInterval(TimeInterval(-60 * 60 * 24 * 3 * index))
            lifts.append(lift)
        }
        exercise.lifts = NSOrderedSet(array: lifts)

        let exerciseNoLifts = Exercise(context: PersistenceController.preview.container.viewContext)
        exerciseNoLifts.name = "Front Squat"
        exerciseNoLifts.id = UUID()

        return Group {
            NavigationStack {
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: PersistenceController.preview.container.viewContext,
                    recommendedLift: RecommendedLiftResponse(
                        weight: 135,
                        reps: 10,
                        sets: 3,
                        change: "foobar",
                        reason: "Failed attempt at 3 sets of 10 -> Repeat"
                    )
                )
            }
            .previewDisplayName("Recommendation")

            NavigationStack {
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
            .previewDisplayName("Light")

            NavigationStack {
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
            .colorScheme(.dark)
            .previewDisplayName("Dark")

            NavigationStack {
                ExerciseView(
                    exercise: exerciseNoLifts,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
            .previewDisplayName("No Lifts")
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
