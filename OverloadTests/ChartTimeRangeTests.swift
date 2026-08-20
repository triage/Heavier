//
//  ChartTimeRangeTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-19.
//

import Testing
import Foundation
@testable import Heavier

struct ChartTimeRangeTests {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private let end = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01

    /// A history reaching `months` back from `end`.
    private func bounds(months: Int) -> ClosedRange<Date> {
        let start = calendar.date(byAdding: .month, value: -months, to: end)!
        return start...end
    }

    private func available(months: Int) -> [ChartTimeRange] {
        ChartTimeRange.available(for: bounds(months: months), calendar: calendar)
    }

    @Test func aFortnightOfHistoryOffersOnlyAll() {
        let bounds = calendar.date(byAdding: .day, value: -14, to: end)!...end
        #expect(ChartTimeRange.available(for: bounds, calendar: calendar) == [.all])
    }

    @Test func fiveMonthsOffersTheRangesItCoversPlusAll() {
        // Six months would reach past the oldest session, which is what All is for.
        #expect(available(months: 5) == [.oneMonth, .threeMonths, .all])
    }

    @Test func twoMonthsStopsAtOneMonth() {
        #expect(available(months: 2) == [.oneMonth, .all])
    }

    @Test func aYearAndAHalfOffersEveryRange() {
        #expect(available(months: 18) == [.oneMonth, .threeMonths, .sixMonths, .twelveMonths, .all])
    }

    @Test func historyExactlyMatchingARangeLeavesThatRangeToAll() {
        #expect(available(months: 3) == [.oneMonth, .all])
    }

    @Test func rangesNeverExceedTwelveMonthsEvenForYearsOfHistory() {
        #expect(available(months: 60) == [.oneMonth, .threeMonths, .sixMonths, .twelveMonths, .all])
    }

    @Test func allIsAlwaysOfferedAndAlwaysLast() {
        for months in [0, 1, 2, 5, 12, 18, 60] {
            #expect(available(months: months).last == .all)
        }
    }

    // MARK: - Duration

    @Test func durationUsesCalendarMonthsNotThirtyDayApproximations() {
        // Oct 1 -> Jan 1 is 31 + 30 + 31 = 92 days, not 90.
        let duration = ChartTimeRange.threeMonths.duration(in: bounds(months: 12), calendar: calendar)
        #expect(duration == 92 * 24 * 60 * 60)
    }

    @Test func allSpansTheWholeHistoryHoweverLongItIs() {
        let history = bounds(months: 18)
        let duration = ChartTimeRange.all.duration(in: history, calendar: calendar)
        #expect(duration == history.upperBound.timeIntervalSince(history.lowerBound))
    }

    @Test func allStartsAtTheOldestSession() {
        let history = bounds(months: 7)
        #expect(ChartTimeRange.all.startDate(in: history, calendar: calendar) == history.lowerBound)
    }

    // MARK: - Window

    @Test func selectingAllShowsEverything() {
        let history = bounds(months: 18)
        var window = ChartTimeWindow(bounds: history)
        window.showMostRecent(ChartTimeRange.threeMonths.duration(in: history, calendar: calendar), bounds: history)
        #expect(window.visibleDomain < history.upperBound.timeIntervalSince(history.lowerBound))

        window.showMostRecent(ChartTimeRange.all.duration(in: history, calendar: calendar), bounds: history)
        #expect(window.visibleDomain == history.upperBound.timeIntervalSince(history.lowerBound))
        #expect(window.scrollPosition == history.lowerBound)
    }

    @Test func aFreshWindowOpensOnTheWholeHistory() {
        let history = bounds(months: 18)
        let window = ChartTimeWindow(bounds: history)
        #expect(window.visibleDomain == ChartTimeRange.all.duration(in: history, calendar: calendar))
    }

    @Test func aShortHistoryStillHonoursTheClosestZoom() {
        let history = calendar.date(byAdding: .day, value: -3, to: end)!...end
        let window = ChartTimeWindow(bounds: history)
        #expect(window.visibleDomain == ChartTimeWindow.minimumDomain())
        // Matching a preset against its clamped width keeps All highlighted here.
        #expect(
            ChartTimeWindow.domain(for: ChartTimeRange.all.duration(in: history), bounds: history)
                == window.visibleDomain
        )
    }
}
