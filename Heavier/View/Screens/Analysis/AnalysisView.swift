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

    private enum Constants {
        /// How long the empty↔progress slide takes. Matches the duration used
        /// elsewhere for sheet-adjacent transitions in this app.
        static let transitionDuration: TimeInterval = 0.25
    }

    /// Case-only mirror of `HistoryAnalysisService.State`, so the transition
    /// animation below has something `Equatable` to key off without the
    /// service's associated values (a progress array, a report string) forcing
    /// an animated re-render on every content change within one phase.
    private enum Phase: Equatable {
        case idle, submitting, running, complete, failed
    }

    @Environment(\.managedObjectContext) private var context

    @State private var service = HistoryAnalysisService()
    @State private var stats: AnalysisStats = .empty

    private var statsService: AnalysisStatsService {
        AnalysisStatsService(context: context)
    }

    private var phase: Phase {
        switch service.state {
        case .idle: return .idle
        case .submitting: return .submitting
        case .running: return .running
        case .complete: return .complete
        case .failed: return .failed
        }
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
        .animation(.easeInOut(duration: Constants.transitionDuration), value: phase)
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
        Task { await NotificationManager.shared.requestPermission() }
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
