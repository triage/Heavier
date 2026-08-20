//
//  ExerciseChartsView.swift
//  Heavier
//
//  Created by Claude on 2026-08-19.
//

import SwiftUI
import Charts

/// Four stacked charts describing how an exercise has progressed over time.
///
/// All four share one pan/zoom window: pinch any chart and the rest follow.
struct ExerciseChartsView: View {

    private enum Constants {
        /// Below two sessions there is no trend to draw.
        static let minimumSessionsForCharts = 2
        /// Reference line on the intensity chart, at the lifter's benchmark.
        static let benchmarkIntensity: Float = 100.0
        /// How close the window must be to a preset before that preset counts as
        /// selected. A day of slack absorbs month-length differences.
        static let rangeMatchTolerance: TimeInterval = 60.0 * 60.0 * 24.0
    }

    private let sessions: [ExerciseSession]
    private let bounds: ClosedRange<Date>

    /// Owned by the hosting screen so the reader's zoom survives leaving the charts
    /// and coming back. `nil` means "never zoomed", and falls back to the default window.
    @Binding private var storedWindow: ChartTimeWindow?

    init(
        lifts: [AnyLift],
        window: Binding<ChartTimeWindow?>,
        service: ExerciseChartsService = ExerciseChartsService()
    ) {
        let sessions = service.sessions(for: lifts)
        self.sessions = sessions
        _storedWindow = window

        // A single-session range would be empty, which Swift Charts cannot scroll.
        let first = sessions.first?.date ?? Date()
        let last = sessions.last?.date ?? Date()
        self.bounds = first < last ? first...last : first...first.addingTimeInterval(ChartTimeWindow.minimumDomain())
    }

    private var window: Binding<ChartTimeWindow> {
        Binding(
            get: { storedWindow ?? ChartTimeWindow(bounds: bounds) },
            set: { storedWindow = $0 }
        )
    }

    private var availableRanges: [ChartTimeRange] {
        ChartTimeRange.available(for: bounds)
    }

    private func matches(_ range: ChartTimeRange, _ domain: TimeInterval) -> Bool {
        let preset = ChartTimeWindow.domain(for: range.duration(in: bounds), bounds: bounds)
        return abs(preset - domain) < Constants.rangeMatchTolerance
    }

    /// Derived from the window rather than stored, so pinch-zooming to something
    /// that is not a preset clears the highlight instead of leaving it lying.
    ///
    /// `.all` is tested first: when the history is only a little longer than a fixed
    /// range, both are within tolerance of a full-width window, and "All" is the
    /// truthful label for a window showing everything.
    private var rangeSelection: Binding<ChartTimeRange?> {
        Binding(
            get: {
                let domain = window.wrappedValue.visibleDomain
                if matches(.all, domain) {
                    return .all
                }
                return availableRanges.first { matches($0, domain) }
            },
            set: { selected in
                guard let selected = selected else {
                    return
                }
                var updated = window.wrappedValue
                updated.showMostRecent(selected.duration(in: bounds), bounds: bounds)
                storedWindow = updated
            }
        )
    }

    private var rangePicker: some View {
        Picker(
            String(localized: "Time range", comment: "Chart time range picker"),
            selection: rangeSelection
        ) {
            ForEach(availableRanges) { range in
                Text(range.label).tag(ChartTimeRange?.some(range))
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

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
        if sessions.count < Constants.minimumSessionsForCharts {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.mediumPlus) {
                // A lone option is not a choice worth showing.
                if availableRanges.count > 1 {
                    rangePicker
                }
                volumeChart
                estimatedOneRepMaxChart
                topSetChart
                relativeIntensityChart
            }
            .padding(.horizontal, Theme.Spacing.medium)
        }
    }

    private var emptyState: some View {
        Text("Log a few more sessions to see your progress charts.")
            .foregroundStyle(Color(.faint))
            .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.medium)
    }

    private var volumeChart: some View {
        ExerciseChartCard(
            title: "Volume load",
            subtitle: "Total tonnage per session (\(units))",
            bounds: bounds,
            window: window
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
            window: window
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
            window: window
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
            window: window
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

// MARK: - Previews

/// Stand-in for `Lift` so previews don't need a managed object context.
private struct PreviewLift: AnyLift {
    var sets: Int16
    var reps: Int16
    var weight: Float
    var timestamp: Date?
}

private enum ExerciseChartsPreviewData {

    /// A linear-progression block: weight creeps up, reps drop, with a deload in the middle.
    static func progressingLifts(sessions: Int = 24) -> [AnyLift] {
        let secondsPerDay: TimeInterval = 60.0 * 60.0 * 24.0
        var lifts = [AnyLift]()

        for index in 0..<sessions {
            let date = Date().addingTimeInterval(-Double(sessions - index) * 3.0 * secondsPerDay)
            let isDeload = index % 8 == 7
            let base = Float(60.0 + Double(index) * 2.5)
            let weight = isDeload ? base * 0.8 : base

            lifts.append(PreviewLift(sets: 3, reps: 8, weight: weight * 0.85, timestamp: date))
            lifts.append(PreviewLift(sets: 1, reps: isDeload ? 8 : 3, weight: weight, timestamp: date))
        }
        return lifts
    }

    static var bodyweightLifts: [AnyLift] {
        let secondsPerDay: TimeInterval = 60.0 * 60.0 * 24.0
        let sessions = 12
        var lifts = [AnyLift]()

        for index in 0..<sessions {
            let daysAgo = Double(sessions - index) * 3.0
            let date = Date().addingTimeInterval(-daysAgo * secondsPerDay)
            let reps = Int16(8 + index / 3)
            lifts.append(PreviewLift(sets: 3, reps: reps, weight: 0.0, timestamp: date))
        }
        return lifts
    }
}

/// Holds the zoom window for previews, standing in for `ExerciseView`.
private struct ChartsPreviewHost: View {
    let lifts: [AnyLift]
    @State private var window: ChartTimeWindow?

    var body: some View {
        ScrollView {
            ExerciseChartsView(lifts: lifts, window: $window)
        }
    }
}

#Preview("Light") {
    ChartsPreviewHost(lifts: ExerciseChartsPreviewData.progressingLifts())
}

#Preview("Dark") {
    ChartsPreviewHost(lifts: ExerciseChartsPreviewData.progressingLifts())
        .preferredColorScheme(.dark)
}

#Preview("Long history") {
    ChartsPreviewHost(lifts: ExerciseChartsPreviewData.progressingLifts(sessions: 120))
}

#Preview("Bodyweight") {
    ChartsPreviewHost(lifts: ExerciseChartsPreviewData.bodyweightLifts)
}

#Preview("Not enough data") {
    ChartsPreviewHost(lifts: [
        PreviewLift(sets: 3, reps: 5, weight: 100.0, timestamp: Date())
    ])
}
