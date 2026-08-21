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

    @Test func aFortnightOfHistoryOffersOnlyTheShortestRange() {
        let bounds = calendar.date(byAdding: .day, value: -14, to: end)!...end
        #expect(ChartTimeRange.available(for: bounds, calendar: calendar) == [.oneMonth])
    }

    @Test func fiveMonthsOffersUpToTheRangeThatCoversItAll() {
        #expect(available(months: 5) == [.oneMonth, .threeMonths, .sixMonths])
    }

    @Test func twoMonthsStopsAtThreeMonths() {
        #expect(available(months: 2) == [.oneMonth, .threeMonths])
    }

    @Test func aYearAndAHalfOffersEveryRange() {
        #expect(available(months: 18) == [.oneMonth, .threeMonths, .sixMonths, .twelveMonths])
    }

    @Test func historyExactlyMatchingARangeStopsThere() {
        #expect(available(months: 3) == [.oneMonth, .threeMonths])
    }

    @Test func rangesNeverExceedTwelveMonthsEvenForYearsOfHistory() {
        #expect(available(months: 60) == [.oneMonth, .threeMonths, .sixMonths, .twelveMonths])
    }

    // MARK: - Duration

    @Test func durationUsesCalendarMonthsNotThirtyDayApproximations() {
        // Oct 1 -> Jan 1 is 31 + 30 + 31 = 92 days, not 90.
        let duration = ChartTimeRange.threeMonths.duration(endingAt: end, calendar: calendar)
        #expect(duration == 92 * 24 * 60 * 60)
    }
}
