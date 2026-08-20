//
//  ExerciseChartCard.swift
//  Heavier
//
//  Created by Claude on 2026-08-19.
//

import SwiftUI
import Charts

/// The window of time every chart on the screen is showing.
///
/// Held once by `ExerciseChartsView` and shared with each chart, so pinching or
/// scrolling any one of them moves all four together — the comparison between
/// volume, intensity and load only holds if the axes stay aligned.
struct ChartTimeWindow: Equatable {

    private enum Constants {
        /// Closest zoom, in days. Below a fortnight the charts show one or two
        /// sessions and stop reading as trends.
        static let minimumVisibleDays: TimeInterval = 14.0
        static let secondsPerDay: TimeInterval = 60.0 * 60.0 * 24.0
    }

    /// Width of the visible window, in seconds.
    var visibleDomain: TimeInterval
    /// Leading edge of the visible window.
    var scrollPosition: Date

    static func minimumDomain() -> TimeInterval {
        Constants.minimumVisibleDays * Constants.secondsPerDay
    }

    /// The window width a request for `length` actually produces, once the closest
    /// zoom and the span of the history have had their say. Presets are matched
    /// against this rather than their nominal length, so the segmented control still
    /// highlights a preset that had to be clamped.
    static func domain(for length: TimeInterval, bounds: ClosedRange<Date>) -> TimeInterval {
        let span = bounds.upperBound.timeIntervalSince(bounds.lowerBound)
        let widest = Swift.max(span, minimumDomain())
        return Swift.min(Swift.max(length, minimumDomain()), widest)
    }

    /// Opens on the whole history, so the charts start by showing everything and
    /// the "All" preset reads as selected.
    init(bounds: ClosedRange<Date>) {
        visibleDomain = ChartTimeWindow.domain(
            for: ChartTimeRange.all.duration(in: bounds),
            bounds: bounds
        )
        scrollPosition = bounds.upperBound.addingTimeInterval(-visibleDomain)
    }

    /// Resizes the window about its own centre, so zooming holds the reader's place
    /// instead of snapping back to the start of the history.
    mutating func setVisibleDomain(_ length: TimeInterval, bounds: ClosedRange<Date>) {
        let centre = scrollPosition.addingTimeInterval(visibleDomain / 2.0)

        visibleDomain = ChartTimeWindow.domain(for: length, bounds: bounds)
        scrollPosition = clamp(centre.addingTimeInterval(-visibleDomain / 2.0), bounds: bounds)
    }

    mutating func reset(bounds: ClosedRange<Date>) {
        self = ChartTimeWindow(bounds: bounds)
    }

    /// Shows the most recent `length` seconds of history — what the range presets do.
    mutating func showMostRecent(_ length: TimeInterval, bounds: ClosedRange<Date>) {
        visibleDomain = ChartTimeWindow.domain(for: length, bounds: bounds)
        scrollPosition = clamp(bounds.upperBound.addingTimeInterval(-visibleDomain), bounds: bounds)
    }

    /// Keeps the window from scrolling off either end of the history.
    private func clamp(_ position: Date, bounds: ClosedRange<Date>) -> Date {
        let latestStart = bounds.upperBound.addingTimeInterval(-visibleDomain)
        guard latestStart > bounds.lowerBound else {
            return bounds.lowerBound
        }
        return Swift.min(Swift.max(position, bounds.lowerBound), latestStart)
    }
}

/// Constants for `ExerciseChartCard`. They live outside the type because Swift does
/// not allow static stored properties inside a generic one.
private enum ChartCardConstants {
    static let chartHeight: CGFloat = 180.0
    static let cornerRadius: CGFloat = 12.0
    static let backgroundOpacity: Double = 0.07
    /// One pinch step widens or narrows the window by this much under VoiceOver.
    static let accessibilityZoomFactor: TimeInterval = 1.5
}

/// Preset windows for the charts, offered only when the lifter has enough history
/// to make them meaningful.
///
/// The fixed ranges count back a number of months; `.all` has no length of its own
/// and stretches to whatever history there is. Declaration order is picker order,
/// so `.all` sits last, after the ranges it contains.
enum ChartTimeRange: Int, CaseIterable, Identifiable {
    case oneMonth = 1
    case threeMonths = 3
    case sixMonths = 6
    case twelveMonths = 12
    case all = 0

    var id: Int { rawValue }

    /// The fixed-length ranges, in ascending order — every case but `.all`.
    static var months: [ChartTimeRange] {
        allCases.filter { $0 != .all }
    }

    var label: String {
        switch self {
        case .all:
            return String(localized: "All", comment: "Chart time range covering the whole history")
        default:
            return String(
                format: String(localized: "%dM", comment: "Chart time range, e.g. 3M for three months"),
                rawValue
            )
        }
    }

    /// Where this range starts within `bounds`. `.all` has no fixed length, so it
    /// starts at the oldest session.
    func startDate(in bounds: ClosedRange<Date>, calendar: Calendar = .current) -> Date {
        switch self {
        case .all:
            return bounds.lowerBound
        default:
            return calendar.date(byAdding: .month, value: -rawValue, to: bounds.upperBound) ?? bounds.upperBound
        }
    }

    func duration(in bounds: ClosedRange<Date>, calendar: Calendar = .current) -> TimeInterval {
        bounds.upperBound.timeIntervalSince(startDate(in: bounds, calendar: calendar))
    }

    /// Ranges worth offering for a history spanning `bounds`: every fixed range
    /// shorter than the history, then `.all`. A fixed range that reaches past the
    /// oldest session would show the same data as `.all` with empty space in front
    /// of it, so it is left out.
    static func available(for bounds: ClosedRange<Date>, calendar: Calendar = .current) -> [ChartTimeRange] {
        let shorterThanHistory = months.filter { range in
            range.startDate(in: bounds, calendar: calendar) > bounds.lowerBound
        }
        return shorterThanHistory + [.all]
    }
}

/// One titled chart, carrying the shared pan/zoom behaviour so the four charts
/// on the screen behave identically.
struct ExerciseChartCard<Content: ChartContent>: View {

    let title: String
    let subtitle: String?
    let bounds: ClosedRange<Date>
    @Binding var window: ChartTimeWindow
    @ChartContentBuilder let content: () -> Content

    /// Window width when the current pinch began, so magnification is applied to a
    /// fixed base rather than compounding on every gesture update.
    @State private var domainAtGestureStart: TimeInterval?

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = domainAtGestureStart ?? window.visibleDomain
                if domainAtGestureStart == nil {
                    domainAtGestureStart = base
                }
                window.setVisibleDomain(base / TimeInterval(value.magnification), bounds: bounds)
            }
            .onEnded { _ in
                domainAtGestureStart = nil
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Text(title)
                .foregroundStyle(Color(.textNormal))
                .sfCompactDisplay(.bold, size: Theme.Font.Size.medium)

            if let subtitle = subtitle {
                Text(subtitle)
                    .foregroundStyle(Color(.faint))
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.small)
            }

            Chart {
                content()
            }
            .frame(height: ChartCardConstants.chartHeight)
            .chartScrollableAxes(.horizontal)
            .chartXVisibleDomain(length: window.visibleDomain)
            .chartScrollPosition(x: $window.scrollPosition)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .gesture(magnify)
            .onTapGesture(count: 2) {
                withAnimation {
                    window.reset(bounds: bounds)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
            .accessibilityHint("Double tap to show the full history. Swipe up or down to zoom.")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    window.setVisibleDomain(
                        window.visibleDomain / ChartCardConstants.accessibilityZoomFactor,
                        bounds: bounds
                    )
                case .decrement:
                    window.setVisibleDomain(
                        window.visibleDomain * ChartCardConstants.accessibilityZoomFactor,
                        bounds: bounds
                    )
                @unknown default:
                    break
                }
            }
        }
        .padding(Theme.Spacing.medium)
        .background(
            RoundedRectangle(cornerRadius: ChartCardConstants.cornerRadius)
                .fill(Color(.textInverseBackground).opacity(ChartCardConstants.backgroundOpacity))
        )
    }
}
