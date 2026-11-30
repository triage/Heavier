//
//  AnalysisView.swift
//  Heavier
//
//  Created by Eric Schulte on 8/22/26.
//

import Foundation
import SwiftUI
import CoreData
import UIKit

/// The analysis tab. Routes between the three things there are to show: the
/// history you've built, the analysis running, and the report it produced.
struct AnalysisView: View {

    @Environment(\.managedObjectContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    @State private var service: HistoryAnalysisService
    @State private var stats: AnalysisStats = .empty
    /// The year a Year in Review is on offer for, if any. Drives the banner.
    @State private var yearInReviewYear: Int?

    /// Pass `.mock(...)` to drive the whole screen off canned data — no
    /// Firebase, no paid agent run. See `MockAnalysisBackend`.
    @MainActor
    init() {
#if DEBUG
        // `-mockAnalysis <scenario>` in the scheme runs the whole screen off
        // canned data. Absent, this is the real service.
        _service = State(initialValue: HistoryAnalysisService.launchArgumentConfigured() ?? HistoryAnalysisService())
#else
        _service = State(initialValue: HistoryAnalysisService())
#endif
    }

    @MainActor
    init(service: HistoryAnalysisService) {
        _service = State(initialValue: service)
    }

    private var statsService: AnalysisStatsService {
        AnalysisStatsService(context: context)
    }

    private var yearInReviewEligibilityService: YearInReviewEligibilityService {
        YearInReviewEligibilityService(context: context)
    }

    /// Re-reads whether a Year in Review is on offer — December and January,
    /// with enough training that year — so the banner comes and goes with
    /// the season even in a long-lived process.
    private func refreshYearInReviewBanner() {
#if DEBUG
        // `-mockYearInReview` shows the banner whatever the date or history.
        if ProcessInfo.processInfo.arguments.contains(YearInReviewService.launchArgumentFlag) {
            yearInReviewYear = YearInReviewReport.sample.year
            return
        }
#endif
        yearInReviewYear = yearInReviewEligibilityService.eligibleYear()
    }

    private enum Constants {
        /// Every phase change slides rather than cuts.
        static let slide: Animation = .easeInOut(duration: 0.25)
    }

    /// The three screens, stacked top to bottom in the order the flow visits
    /// them. Which one is showing is a matter of how far the strip has been
    /// scrolled, so moving between them is a change of offset — not a change
    /// of view.
    private enum Page: Int, Equatable {
        case empty
        case progress
        case report
    }

    private var page: Page {
        switch service.state {
        case .idle, .failed:
            return .empty
        case .submitting, .running:
            return .progress
        case .complete:
            return .report
        }
    }

    var body: some View {
        // A filmstrip, not a `switch` between transitions. All three screens
        // are always laid out, one per screen-height, and the strip slides to
        // put the current one in the window: the outgoing screen leaves the top
        // edge exactly as the incoming one arrives from the bottom, in one
        // movement. Transitions on `switch` branches can't promise that — the
        // old view is removed as the new one is inserted, and when SwiftUI
        // can't pair the two (previews are the usual place it can't) the change
        // renders as a cut.
        GeometryReader { proxy in
            VStack(spacing: 0) {
                AnalysisEmptyView(stats: stats, errorMessage: errorMessage) {
                    if case .failed = service.state {
                        Task { await service.retry() }
                    } else {
                        beginGenerating()
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)

                AnalysisProgressView(
                    progress: service.state.progress,
                    isSubmitting: service.state == .submitting
                )
                .frame(width: proxy.size.width, height: proxy.size.height)

                reportPage
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .offset(y: -CGFloat(page.rawValue) * proxy.size.height)
            // Belt and braces: the service already wraps its own phase changes
            // in the same animation, and this catches any that reach the view
            // by another route.
            .animation(Constants.slide, value: page)
        }
        .clipped()
        // An inset rather than an overlay: the filmstrip sizes its pages from
        // the space it's given, so they shrink below the banner rather than
        // sliding underneath it.
        .safeAreaInset(edge: .top) {
            if let yearInReviewYear {
                YearInReviewBanner(year: yearInReviewYear) {
                    // Presented by `RootView`, like every other way in.
                    NotificationCoordinator.shared.requestYearInReview(year: yearInReviewYear)
                }
                .padding(.horizontal, Theme.Spacing.edgesDefault)
                .padding(.bottom, Theme.Spacing.smallPlus)
            }
        }
        .onChange(of: page) { _, newPage in
            // Only the report is worth a tap: it's the end of a run the user
            // waited minutes for, and may well not be looking at the screen
            // for. `onChange` fires on change alone, so opening the tab onto a
            // report from a previous session stays silent.
            guard newPage == .report else {
                return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        .onChange(of: scenePhase) { _, phase in
            // The cooldown is measured against a date the service last took;
            // an app resumed after a fortnight in the background would
            // otherwise still be showing the footer it was suspended with.
            guard phase == .active else {
                return
            }
            service.refreshEligibility()
            refreshYearInReviewBanner()
        }
        .task {
            // Totals first: they are a local read and the empty state needs
            // them, while restoring a job may wait on the network.
            stats = statsService.stats()
            refreshYearInReviewBanner()
            service.refreshEligibility()
            await service.restore()
        }
    }

    /// The message the empty state shows after a failure, if there was one.
    private var errorMessage: String? {
        guard case .failed(let message) = service.state else {
            return nil
        }
        return message
    }

    /// Empty until there is a report: the strip's third slot has to exist for
    /// the geometry to line up, but there is nothing to render — or pay the
    /// markdown rendering for — until a report arrives.
    @ViewBuilder
    private var reportPage: some View {
        if let report = service.records.last?.report {
            AnalysisReportView(
                report: report,
                canGenerateNewReport: service.canGenerateNewReport,
                nextEligibleDate: service.nextEligibleDate
            ) {
                beginGenerating()
            }
        } else {
            Color(.systemBackground)
        }
    }

    /// Starts the analysis and, independently, offers the notification prompt.
    /// The two never block each other — a stalled permission dialog must not
    /// delay the submit, and a slow submit must not delay the prompt.
    private func beginGenerating() {
        Task { await service.generate() }
        Task {
            let manager = NotificationManager.shared
            // `optIn: false`: this asks for permission to deliver one push the
            // user just requested, not to subscribe them to workout summaries.
            await manager.requestPermission(optIn: false)
            await manager.refreshAuthorizationStatus()
            // The status rather than the call's result, because a user who
            // granted permission on an earlier run sees no dialog at all.
            guard manager.authorizationStatus == .authorized else {
                return
            }
            await service.enablePushNotification()
        }
    }
}

/// Hosts a preview of the screen with its mock service's store in the
/// environment. `AnalysisView` reads lifetime totals from
/// `\.managedObjectContext`, and a preview that leaves that unset gets
/// SwiftUI's placeholder context, whose fetches trap on a missing entity.
private struct AnalysisPreviewHost: View {

    private let service: HistoryAnalysisService

    init(_ service: HistoryAnalysisService) {
        self.service = service
    }

    var body: some View {
        AnalysisView(service: service)
            .environment(\.managedObjectContext, service.viewContext)
    }
}

struct AnalysisView_Previews: PreviewProvider {

    /// Older than the service's two-week regeneration cooldown, so a report
    /// dated this far back leaves the user eligible for a new one.
    private static let outOfCooldown = Date().addingTimeInterval(-30 * 24 * 60 * 60)

    static var previews: some View {
        Group {
            AnalysisPreviewHost(.mock(.success()))
                .previewDisplayName("Runs then completes")

            AnalysisPreviewHost(.mock(
                .success(),
                existingReports: [
                    .init(date: Date(), report: MockAnalysisBackend.sampleReport)
                ]
            ))
            .previewDisplayName("Existing report, in cooldown")

            AnalysisPreviewHost(.mock(
                .success(),
                existingReports: [
                    .init(date: outOfCooldown, report: MockAnalysisBackend.sampleReport)
                ]
            ))
            .previewDisplayName("Existing report, new one available")

            AnalysisPreviewHost(.mock(.serverFailure()))
                .previewDisplayName("Fails")

            AnalysisPreviewHost(.mock(.success(), seedHistory: false))
                .previewDisplayName("Not enough history yet")

            AnalysisPreviewHost(.mock(.success()))
                .colorScheme(.dark)
                .previewDisplayName("Dark")
        }
    }
}
