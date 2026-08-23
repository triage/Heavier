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
                    Task { await service.generate() }
                }
            case .failed(let message):
                AnalysisEmptyView(stats: stats, errorMessage: message) {
                    Task { await service.retry() }
                }
            case .submitting:
                AnalysisProgressView(progress: [], isSubmitting: true)
            case .running(let progress):
                AnalysisProgressView(progress: progress, isSubmitting: false)
            case .complete(let report):
                AnalysisReportView(report: report) {
                    Task { await service.retry() }
                }
            }
        }
        .task {
            // Totals first: they are a local read and the empty state needs
            // them, while restoring a job may wait on the network.
            stats = statsService.stats()
            await service.restore()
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
