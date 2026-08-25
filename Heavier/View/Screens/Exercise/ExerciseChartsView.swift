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
/// Which four depends on the history: exercises that carry external load are charted
/// by weight, and exercises that do not — pull-ups, push-ups, dips — are charted by
/// reps, where their progress actually shows up. Weight-based charts drawn for a
/// bodyweight exercise are flat lines at zero.
///
/// All four share one pan/zoom window: pinch any chart and the rest follow.
struct ExerciseChartsView: View {

    private enum Constants {
        /// Below two sessions there is no trend to draw.
        static let minimumSessionsForCharts = 2
        /// How close the window must be to a preset before that preset counts as
        /// selected. A day of slack absorbs month-length differences.
        static let rangeMatchTolerance: TimeInterval = 60.0 * 60.0 * 24.0
    }

    private let sessions: [ExerciseSession]
    private let style: ExerciseChartStyle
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
        self.style = service.style(for: lifts)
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

    /// Derived from the window rather than stored, so pinch-zooming to something
    /// that is not a preset clears the highlight instead of leaving it lying.
    private var rangeSelection: Binding<ChartTimeRange?> {
        Binding(
            get: {
                availableRanges.first { range in
                    let preset = range.duration(endingAt: bounds.upperBound)
                    return abs(preset - window.wrappedValue.visibleDomain) < Constants.rangeMatchTolerance
                }
            },
            set: { selected in
                guard let selected = selected else {
                    return
                }
                var updated = window.wrappedValue
                updated.showMostRecent(
                    selected.duration(endingAt: bounds.upperBound),
                    bounds: bounds
                )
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

    var body: some View {
        if sessions.count < Constants.minimumSessionsForCharts {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.mediumPlus) {
                // A lone option is not a choice worth showing.
                if availableRanges.count > 1 {
                    rangePicker
                }
                switch style {
                case .loaded:
                    LoadedExerciseCharts(sessions: sessions, bounds: bounds, window: window)
                case .bodyweight:
                    BodyweightExerciseCharts(sessions: sessions, bounds: bounds, window: window)
                }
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

    /// Unloaded work that progresses by adding reps, with the odd heavier-then-easier
    /// week so the rep-per-set and effort charts have something to show.
    static func bodyweightLifts(sessions: Int = 16) -> [AnyLift] {
        let secondsPerDay: TimeInterval = 60.0 * 60.0 * 24.0
        var lifts = [AnyLift]()

        for index in 0..<sessions {
            let daysAgo = Double(sessions - index) * 3.0
            let date = Date().addingTimeInterval(-daysAgo * secondsPerDay)
            let isBackOff = index % 5 == 4
            let topSet = Int16(8 + index / 2)
            let working = isBackOff ? Int16(Float(topSet) * 0.7) : topSet - 1

            lifts.append(PreviewLift(sets: 1, reps: topSet, weight: 0.0, timestamp: date))
            lifts.append(PreviewLift(sets: 3, reps: working, weight: 0.0, timestamp: date))
        }
        return lifts
    }

    /// Mostly unloaded, with a belt added only in the last few sessions — the case
    /// that must still chart by reps rather than by a run of zeroes and one spike.
    static var mostlyBodyweightLifts: [AnyLift] {
        let secondsPerDay: TimeInterval = 60.0 * 60.0 * 24.0
        var lifts = bodyweightLifts()

        for index in 0..<3 {
            let date = Date().addingTimeInterval(-Double(2 - index) * secondsPerDay)
            lifts.append(PreviewLift(sets: 3, reps: 6, weight: Float(5 + index * 2), timestamp: date))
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
    ChartsPreviewHost(lifts: ExerciseChartsPreviewData.bodyweightLifts())
}

#Preview("Bodyweight, recently weighted") {
    ChartsPreviewHost(lifts: ExerciseChartsPreviewData.mostlyBodyweightLifts)
}

#Preview("Not enough data") {
    ChartsPreviewHost(lifts: [
        PreviewLift(sets: 3, reps: 5, weight: 100.0, timestamp: Date())
    ])
}
