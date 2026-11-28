//
//  DaySummarySection.swift
//  Heavier
//

import SwiftUI
import CoreData

/// The day summary cards for a day's lifts: totals, then muscles when any are known.
/// Shows nothing for a day without lifts.
struct DaySummarySection: View {
    let lifts: [Lift]
    let date: Date
    @Binding var showsMuscleDetails: Bool
    @Environment(\.managedObjectContext) private var context
    /// Bumped when the context changes: muscle tags arrive on exercises after the screen
    /// opens, which the day's lift fetch doesn't report
    @State private var contextRevision = 0

    var body: some View {
        // Read so that a bump recomputes the summary
        let _ = contextRevision
        if let summary = DaySummaryService(context: context).summary(for: lifts, on: date) {
            VStack(alignment: .leading, spacing: 0) {
                DaySummaryCard(summary: summary)
                if !summary.muscleSets.isEmpty {
                    DayMusclesCard(
                        muscleSets: summary.muscleSets,
                        missedMuscles: summary.missedMuscles,
                        showsDetails: $showsMuscleDetails
                    )
                }
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .NSManagedObjectContextObjectsDidChange,
                object: context
            )) { _ in
                contextRevision += 1
            }
        }
    }
}

/// `DaySummarySection` for a screen that doesn't already have the day's lifts
struct DaySummaryForDate: View {
    let date: Date
    @Binding var showsMuscleDetails: Bool
    @Environment(\.managedObjectContext) private var context
    @State private var lifts: LiftsObservable?

    var body: some View {
        VStack(spacing: 0) {
            if let lifts {
                DaySummarySection(lifts: lifts.lifts, date: date, showsMuscleDetails: $showsMuscleDetails)
            }
        }
        .onAppear {
            guard lifts == nil else {
                return
            }
            let calendar = Calendar.autoupdatingCurrent
            var day = calendar.dateComponents([.year, .month, .day], from: date)
            day.calendar = calendar
            lifts = LiftsObservable(dateComponents: day, context: context)
        }
    }
}
