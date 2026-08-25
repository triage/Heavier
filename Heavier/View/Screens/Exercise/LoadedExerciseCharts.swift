//
//  LoadedExerciseCharts.swift
//  Heavier
//
//  Created by Claude on 2026-08-24.
//

import SwiftUI
import Charts

/// The weight-based half of `ExerciseChartsView`, for exercises whose history
/// records external load.
struct LoadedExerciseCharts: View {

    private enum Constants {
        /// Reference line on the intensity chart, at the lifter's benchmark.
        static let benchmarkIntensity: Float = 100.0
    }

    let sessions: [ExerciseSession]
    let bounds: ClosedRange<Date>
    @Binding var window: ChartTimeWindow

    private var units: String {
        Settings.shared.units.label
    }

    /// Volume is a weight total, so it needs the same metric-to-local conversion as a lift.
    private func localized(_ weight: Float) -> Double {
        Double(Lift.localize(weight: weight))
    }

    private var intensitySessions: [ExerciseSession] {
        sessions.filter { $0.relativeIntensity != nil }
    }

    var body: some View {
        volumeChart
        estimatedOneRepMaxChart
        topSetChart
        relativeIntensityChart
    }

    private var volumeChart: some View {
        ExerciseChartCard(
            title: "Volume load",
            subtitle: "Total tonnage per session (\(units))",
            bounds: bounds,
            window: $window
        ) {
            ForEach(sessions) { session in
                BarMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Volume", localized(session.volume))
                )
                .foregroundStyle(Color(.calendarDayLifts))
            }
        }
    }

    private var estimatedOneRepMaxChart: some View {
        ExerciseChartCard(
            title: "Estimated 1RM",
            subtitle: "Best set of each session, Epley estimate (\(units))",
            bounds: bounds,
            window: $window
        ) {
            ForEach(sessions) { session in
                LineMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Estimated 1RM", localized(session.estimatedOneRepMax))
                )
                .foregroundStyle(Color(.accent))
                .interpolationMethod(.monotone)

                PointMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Estimated 1RM", localized(session.estimatedOneRepMax))
                )
                .foregroundStyle(Color(.accent))
            }
        }
    }

    private var topSetChart: some View {
        ExerciseChartCard(
            title: "Top set",
            subtitle: "Heaviest working weight per session (\(units))",
            bounds: bounds,
            window: $window
        ) {
            ForEach(sessions) { session in
                LineMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Top set", localized(session.topSetWeight))
                )
                .foregroundStyle(Color(.highlight))
                .interpolationMethod(.stepEnd)

                PointMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Top set", localized(session.topSetWeight))
                )
                .foregroundStyle(Color(.highlight))
            }
        }
    }

    private var relativeIntensityChart: some View {
        ExerciseChartCard(
            title: "Relative intensity",
            subtitle: "Top set as a share of your best estimated 1RM",
            bounds: bounds,
            window: $window
        ) {
            RuleMark(y: .value("Benchmark", Constants.benchmarkIntensity))
                .foregroundStyle(Color(.faint))
                .lineStyle(StrokeStyle(lineWidth: 1.0, dash: [4.0, 4.0]))

            ForEach(intensitySessions) { session in
                AreaMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Intensity", session.relativeIntensity ?? 0.0)
                )
                .foregroundStyle(Color(.pull).opacity(0.25))
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("Date", session.date, unit: .day),
                    y: .value("Intensity", session.relativeIntensity ?? 0.0)
                )
                .foregroundStyle(Color(.pull))
                .interpolationMethod(.monotone)
            }
        }
    }
}
