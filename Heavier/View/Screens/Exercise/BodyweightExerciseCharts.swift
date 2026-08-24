//
//  BodyweightExerciseCharts.swift
//  Heavier
//
//  Created by Claude on 2026-08-24.
//

import SwiftUI
import Charts

/// The rep-based half of `ExerciseChartsView`, for exercises carried by reps rather
/// than by load — pull-ups, push-ups, dips.
///
/// Charting those by weight produces four flat lines at zero, because every term in
/// tonnage, Epley and top-set weight is multiplied by a load that was never recorded.
/// The same four questions — how much work, how strong, how heavy, how hard — are
/// answered here in reps instead.
struct BodyweightExerciseCharts: View {

    private enum Constants {
        /// Reference line on the effort chart, at the lifter's best set to date.
        static let benchmarkEffort: Float = 100.0
        /// Headroom left above and below a rep series, as a share of its spread, so
        /// the line sits inside the card instead of running along its edges.
        static let repAxisPadding: Float = 0.15
        /// Smallest spread a rep axis is drawn over. Without it, an exercise held at
        /// the same reps for weeks gets an axis a fraction of a rep tall, and normal
        /// session-to-session wobble reads as dramatic progress.
        static let minimumRepAxisSpread: Float = 2.0
    }

    let sessions: [ExerciseSession]
    let bounds: ClosedRange<Date>
    @Binding var window: ChartTimeWindow

    /// A y-range covering `values` with a little headroom, never narrower than
    /// `minimumRepAxisSpread`.
    ///
    /// Rep counts live in a narrow band well away from zero — a set of ten that
    /// becomes a set of fourteen is a season's work — so an axis anchored at zero
    /// would flatten it. `nil` when there is nothing to scale to.
    private func repDomain(for values: [Float]) -> ClosedRange<Double>? {
        guard let lowest = values.min(), let highest = values.max() else {
            return nil
        }
        let centre = (lowest + highest) / 2.0
        let spread = Swift.max(highest - lowest, Constants.minimumRepAxisSpread)
        let half = spread / 2.0 + spread * Constants.repAxisPadding
        return Double(Swift.max(0.0, centre - half))...Double(centre + half)
    }

    private var effortSessions: [ExerciseSession] {
        sessions.filter { $0.repIntensity != nil }
    }

    var body: some View {
        repVolumeChart
        bestSetChart
        repsPerSetChart
        relativeEffortChart
    }

    private var repVolumeChart: some View {
        ExerciseChartCard(
            title: "Rep volume",
            subtitle: "Total reps per session",
            bounds: bounds,
            window: $window
        ) {
            ForEach(sessions) { session in
                BarMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Reps", session.totalReps)
                )
                .foregroundStyle(Color(.calendarDayLifts))
            }
        }
    }

    private var bestSetChart: some View {
        ExerciseChartCard(
            title: "Best set",
            subtitle: "Most reps in a single set",
            bounds: bounds,
            window: $window,
            yDomain: repDomain(for: sessions.map { Float($0.bestSetReps) })
        ) {
            ForEach(sessions) { session in
                LineMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Reps", session.bestSetReps)
                )
                .foregroundStyle(Color(.highlight))
                .interpolationMethod(.monotone)

                PointMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Reps", session.bestSetReps)
                )
                .foregroundStyle(Color(.highlight))
            }
        }
    }

    private var repsPerSetChart: some View {
        ExerciseChartCard(
            title: "Reps per set",
            subtitle: "Session average — whether the sets themselves got harder",
            bounds: bounds,
            window: $window,
            yDomain: repDomain(for: sessions.map(\.averageRepsPerSet))
        ) {
            ForEach(sessions) { session in
                LineMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Reps", Double(session.averageRepsPerSet))
                )
                .foregroundStyle(Color(.accent))
                .interpolationMethod(.monotone)

                PointMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Reps", Double(session.averageRepsPerSet))
                )
                .foregroundStyle(Color(.accent))
            }
        }
    }

    private var relativeEffortChart: some View {
        ExerciseChartCard(
            title: "Relative effort",
            subtitle: "Best set as a share of your best set so far",
            bounds: bounds,
            window: $window
        ) {
            RuleMark(y: .value("Benchmark", Constants.benchmarkEffort))
                .foregroundStyle(Color(.faint))
                .lineStyle(StrokeStyle(lineWidth: 1.0, dash: [4.0, 4.0]))

            ForEach(effortSessions) { session in
                AreaMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Effort", session.repIntensity ?? 0.0)
                )
                .foregroundStyle(Color(.pull).opacity(0.25))
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Effort", session.repIntensity ?? 0.0)
                )
                .foregroundStyle(Color(.pull))
                .interpolationMethod(.monotone)
            }
        }
    }
}
