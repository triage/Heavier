//
//  AnalysisView.swift
//  Heavier
//
//  Created by Eric Schulte on 8/22/26.
//

import Foundation
import SwiftUI
import CoreData

/// The analysis tab. Routes between the three things there are to show: the
/// history you've built, the analysis running, and the report it produced.
struct AnalysisView: View {

    @Environment(\.managedObjectContext) private var context

    @State private var service = HistoryAnalysisService()
    @State private var stats: AnalysisStats = .empty

    private var statsService: AnalysisStatsService {
        AnalysisStatsService(context: context)
    }

    var body: some View {
        Group {
            switch service.state {
            case .idle:
                AnalysisEmptyView(stats: stats) {
                    beginGenerating()
                }
                .transition(.move(edge: .top))
            case .failed(let message):
                AnalysisEmptyView(stats: stats, errorMessage: message) {
                    Task { await service.retry() }
                }
                .transition(.move(edge: .top))
            case .submitting:
                AnalysisProgressView(progress: [], isSubmitting: true)
                    .transition(.move(edge: .bottom))
            case .running(let progress):
                AnalysisProgressView(progress: progress, isSubmitting: false)
                    .transition(.move(edge: .bottom))
            case .complete(let report):
                AnalysisReportView(
                    report: report,
                    canGenerateNewReport: service.canGenerateNewReport,
                    nextEligibleDate: service.nextEligibleDate
                ) {
                    beginGenerating()
                }
                .transition(.move(edge: .top))
            }
        }
        .task {
            // Totals first: they are a local read and the empty state needs
            // them, while restoring a job may wait on the network.
            stats = statsService.stats()
            await service.restore()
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

struct AnalysisView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            AnalysisView()
                .previewDisplayName("Light")
            AnalysisView()
                .colorScheme(.dark)
                .previewDisplayName("Dark")
        }
    }
}
