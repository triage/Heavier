//
//  YearInReviewView.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import SwiftUI

/// The pages of a Year in Review, top to bottom.
enum YearInReviewPage: Hashable, CaseIterable {
    /// Title card and consent. Moving past it starts the build.
    case titleCard
    /// Doubles as the "building…" / "failed" page until the review arrives, so
    /// the page the user is on doesn't vanish from under them when it does.
    case trainingDays
    case volume
    case exercises
    case favorites
    case muscleGroups
    case mostImproved
    case busiestMonth
    case streak
    case persona
    case finale

    enum Constants {
        /// A one-week "streak" is just a week with a workout; not worth a slide.
        static let minimumStreakWeeksToShow = 2
    }

    /// The pages to show. Before the review exists, only the title card and
    /// the building page; after, one page per fact the review actually has.
    static func pages(for report: YearInReviewReport?) -> [YearInReviewPage] {
        guard let report else {
            return [.titleCard, .trainingDays]
        }
        return allCases.filter { page in
            switch page {
            case .favorites:
                return !report.favoriteExercises.isEmpty
            case .muscleGroups:
                return !(report.muscleGroups ?? []).isEmpty
            case .mostImproved:
                return !report.mostImproved.isEmpty
            case .busiestMonth:
                return report.busiestMonth != nil
            case .streak:
                return report.longestWeekStreak >= Constants.minimumStreakWeeksToShow
            case .persona:
                return report.persona != nil
            case .titleCard, .trainingDays, .volume, .exercises, .finale:
                return true
            }
        }
    }
}

/// The Year in Review: a full-screen, vertically paged story, one fact per page.
struct YearInReviewView: View {

    @Environment(\.dismiss) private var dismiss

    @State private var service: YearInReviewService
    @State private var currentPage: YearInReviewPage? = .titleCard
    /// Whether the building page can promise a push when the review is ready.
    @ObservedObject private var notificationManager = NotificationManager.shared

    private let formatter = YearInReviewFormatter()

    private enum Constants {
        static let closeButtonSize: CGFloat = 16
        static let closeButtonPadding: CGFloat = 12
        static let dotSize: CGFloat = 6
        static let activeDotHeight: CGFloat = 18
        static let dotSpacing: CGFloat = 6
        static let inactiveDotOpacity: Double = 0.4
        static let pageChange: Animation = .snappy
    }

    /// Skip the title card for the slides. For a push tap: the user consented
    /// when they started the build, and has come back for the result.
    private let opensOnContent: Bool
    /// Flipped once when the title card is presented, for its haptic.
    @State private var hasPresentedTitleCard = false

    init(service: YearInReviewService, opensOnContent: Bool = false) {
        _service = State(initialValue: service)
        self.opensOnContent = opensOnContent
    }

    private var pages: [YearInReviewPage] {
        YearInReviewPage.pages(for: service.report)
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(pages, id: \.self) { page in
                    pageView(page)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentPage)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .topTrailing) { closeButton }
        .overlay(alignment: .trailing) { pageDots }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.selection, trigger: currentPage)
        // A tap of ceremony as the title card arrives.
        .sensoryFeedback(.success, trigger: hasPresentedTitleCard)
        .onAppear {
            NotificationCoordinator.shared.isYearInReviewOnScreen = true
            if !opensOnContent {
                hasPresentedTitleCard = true
            }
        }
        .onChange(of: currentPage) { _, page in
            // Leaving the title card is the consent.
            guard let page, page != .titleCard else {
                return
            }
            beginBuilding()
        }
        .task {
            await service.restore()
            skipTitleCardIfRequested()
        }
        .onDisappear {
            NotificationCoordinator.shared.isYearInReviewOnScreen = false
            service.stopObserving()
        }
    }

    // MARK: - Pages

    @ViewBuilder
    private func pageView(_ page: YearInReviewPage) -> some View {
        let isActive = currentPage == page
        if page == .titleCard {
            YearInReviewConsentView(year: service.year, isAlreadyBuilt: service.report != nil) {
                withAnimation(Constants.pageChange) {
                    currentPage = .trainingDays
                }
            }
        } else if let report = service.report {
            slide(page, report: report, isActive: isActive)
        } else {
            YearInReviewBuildingSlide(
                errorMessage: failureMessage,
                willNotify: notificationManager.authorizationStatus == .authorized
            ) {
                Task { await service.retry() }
            }
        }
    }

    /// Jumps past the title card when asked to — but only if there is a build
    /// under way or finished to show. With neither, the user hasn't consented
    /// to anything yet, so they stay on the title card.
    private func skipTitleCardIfRequested() {
        guard opensOnContent else {
            return
        }
        switch service.state {
        case .loading, .complete:
            currentPage = .trainingDays
        case .idle, .failed:
            break
        }
    }

    /// Starts the build and, alongside it, offers the notification prompt, as
    /// the analysis does. Neither waits on the other: a slow permission dialog
    /// must not delay the submit, nor a slow submit the dialog.
    private func beginBuilding() {
        switch service.state {
        case .loading, .complete:
            // Already under way, or already built: nothing to ask for.
            return
        case .idle, .failed:
            break
        }
        Task { await service.start() }
        Task {
            // `optIn: false`: permission for the one push this build sends,
            // not a subscription to workout summaries.
            await notificationManager.requestPermission(optIn: false)
            await notificationManager.refreshAuthorizationStatus()
            // The status rather than the call's result: a user who allowed
            // notifications earlier sees no dialog at all.
            guard notificationManager.authorizationStatus == .authorized else {
                return
            }
            await service.enablePushNotification()
        }
    }

    private var failureMessage: String? {
        guard case .failed(let message) = service.state else {
            return nil
        }
        return message
    }

    @ViewBuilder
    private func slide(_ page: YearInReviewPage, report: YearInReviewReport, isActive: Bool) -> some View {
        switch page {
        case .titleCard:
            EmptyView()

        case .trainingDays:
            YearInReviewStatSlide(
                gradient: YearInReviewPalette.ember,
                symbol: "calendar",
                isActive: isActive,
                eyebrow: Text("This year you showed up on", comment: "Year in Review - training days slide, above the number"),
                value: Double(report.trainingDays),
                format: formatter.integer,
                caption: Text("training days", comment: "Year in Review - training days slide, below the number"),
                detail: Text("That's about \(formatter.oneDecimal(report.averageDaysPerWeek)) workouts a week.",
                             comment: "Year in Review - average workouts per week; the argument is a decimal number")
            )

        case .volume:
            YearInReviewStatSlide(
                gradient: YearInReviewPalette.ocean,
                symbol: "scalemass.fill",
                isActive: isActive,
                eyebrow: Text("Altogether, you lifted", comment: "Year in Review - total volume slide, above the number"),
                value: formatter.convert(kilograms: report.totalVolume),
                format: formatter.integer,
                caption: Text(verbatim: formatter.unitName),
                detail: Text("Across \(formatter.integer(Double(report.totalSets))) sets and \(formatter.integer(Double(report.totalReps))) reps.",
                             comment: "Year in Review - total volume slide detail; arguments are formatted set and rep counts")
            )

        case .exercises:
            YearInReviewStatSlide(
                gradient: YearInReviewPalette.midnight,
                symbol: "list.bullet.rectangle.fill",
                isActive: isActive,
                eyebrow: Text("You put in work on", comment: "Year in Review - exercise count slide, above the number"),
                value: Double(report.exerciseCount),
                format: formatter.integer,
                caption: Text("different exercises", comment: "Year in Review - exercise count slide, below the number")
            )

        case .favorites:
            YearInReviewRankedSlide(
                gradient: YearInReviewPalette.lagoon,
                symbol: "heart.fill",
                isActive: isActive,
                title: Text("Your favorite exercises", comment: "Year in Review - favorites slide title"),
                rows: report.favoriteExercises,
                name: { $0.name }
            ) { favorite in
                Text("\(favorite.days) training days", comment: "Year in Review - how many days an exercise was trained")
            }

        case .muscleGroups:
            YearInReviewMuscleGroupSlide(shares: report.muscleGroups ?? [], isActive: isActive)

        case .mostImproved:
            YearInReviewRankedSlide(
                gradient: YearInReviewPalette.grape,
                symbol: "chart.line.uptrend.xyaxis",
                isActive: isActive,
                title: Text("Most improved", comment: "Year in Review - most improved slide title"),
                footnote: Text("Estimated one-rep max, your first sessions of the year against your last.",
                               comment: "Year in Review - explains how most improved is measured"),
                rows: report.mostImproved,
                name: { $0.name }
            ) { improved in
                HStack(spacing: YearInReviewLayout.blockSpacing / 2) {
                    Text(verbatim: formatter.signedPercent(improved.fractionGained))
                        .foregroundStyle(YearInReviewPalette.accent)
                        .fontWeight(.heavy)
                    // Numbers and a unit symbol only: nothing to translate.
                    Text(verbatim: "\(formatter.weight(kilograms: improved.startEstimatedOneRepMax)) → \(formatter.weight(kilograms: improved.endEstimatedOneRepMax)) \(formatter.unitLabel)")
                }
            }

        case .busiestMonth:
            if let busiest = report.busiestMonth {
                YearInReviewSlide(gradient: YearInReviewPalette.gold, symbol: "calendar.badge.checkmark", isActive: isActive) {
                    Text("Your busiest month was", comment: "Year in Review - busiest month slide, above the month name")
                        .yearInReviewEyebrow()
                    Text(verbatim: formatter.monthName(busiest.month))
                        .sfDisplay(.black, size: YearInReviewLayout.heroSize)
                        .lineLimit(1)
                        .minimumScaleFactor(YearInReviewLayout.heroMinimumScale)
                    Text("\(busiest.days) training days", comment: "Year in Review - how many days an exercise was trained")
                        .yearInReviewBody()
                }
            }

        case .streak:
            YearInReviewStatSlide(
                gradient: YearInReviewPalette.indigo,
                symbol: "flame.fill",
                isActive: isActive,
                eyebrow: Text("Your longest streak", comment: "Year in Review - streak slide, above the number"),
                value: Double(report.longestWeekStreak),
                format: formatter.integer,
                caption: Text("weeks in a row with a workout", comment: "Year in Review - streak slide, below the number")
            )

        case .persona:
            if let persona = report.persona {
                YearInReviewPersonaSlide(persona: persona, isActive: isActive)
            }

        case .finale:
            YearInReviewFinaleSlide(isActive: isActive) {
                dismiss()
            }
        }
    }

    // MARK: - Chrome

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: Constants.closeButtonSize, weight: .bold))
                .foregroundStyle(.white)
                .padding(Constants.closeButtonPadding)
                .background(.ultraThinMaterial, in: Circle())
        }
        .padding(.horizontal, YearInReviewLayout.horizontalInset / 2)
        .accessibilityLabel(Text("Close", comment: "Year in Review - close button"))
    }

    private var pageDots: some View {
        VStack(spacing: Constants.dotSpacing) {
            ForEach(pages, id: \.self) { page in
                Capsule()
                    .fill(.white.opacity(page == currentPage ? 1 : Constants.inactiveDotOpacity))
                    .frame(width: Constants.dotSize,
                           height: page == currentPage ? Constants.activeDotHeight : Constants.dotSize)
            }
        }
        .animation(Constants.pageChange, value: currentPage)
        .padding(.trailing, Constants.dotSpacing)
        .accessibilityHidden(true)
    }
}

// MARK: - Previews

#Preview("Builds then plays") {
    YearInReviewView(service: .mock())
}

#Preview("Already built") {
    YearInReviewView(service: .mock(saved: .sample))
}

#Preview("Opened from the push") {
    YearInReviewView(service: .mock(saved: .sample), opensOnContent: true)
}

#Preview("Without model slides") {
    YearInReviewView(service: .mock(saved: .sampleWithoutModel))
}

#Preview("Server failure") {
    YearInReviewView(service: .mock(.serverFailure()))
}

#Preview("Rejected") {
    YearInReviewView(service: .mock(.rejected()))
}

#Preview("Muscle groups slide") {
    YearInReviewMuscleGroupSlide(shares: YearInReviewReport.sample.muscleGroups ?? [], isActive: true)
}

#Preview("Persona slide") {
    if let persona = YearInReviewReport.sample.persona {
        YearInReviewPersonaSlide(persona: persona, isActive: true)
    }
}

#Preview("Finale") {
    YearInReviewFinaleSlide(isActive: true) {}
}
