//
//  YearInReviewEligibilityService.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import Foundation
import CoreData

/// Decides whether there is a Year in Review to offer, and for which year.
///
/// Two questions, both answered here so no view has to touch Core Data:
///
/// 1. **Is it review season?** December reviews the year so far; January
///    still offers the year just ended, for anyone who missed it. The rest of
///    the year there is nothing to offer — a "year" in review in July is half
///    a year.
/// 2. **Did the user train enough that year?** At least
///    `Constants.minimumTrainingDays` distinct days, the server's
///    `MIN_TRAINING_DAYS`. Below that the submit is refused, so the entry
///    point stays hidden rather than leading to an error.
public final class YearInReviewEligibilityService {

    public enum Constants {
        /// Server's `MIN_TRAINING_DAYS` in `API/functions/year_review_jobs.py`.
        public static let minimumTrainingDays = 10
        /// The month the season opens, reviewing the current year.
        static let seasonOpeningMonth = 12
        /// The month the season stays open into, reviewing the previous year.
        static let seasonClosingMonth = 1
    }

    private let context: NSManagedObjectContext
    private let calendar: Calendar
    private let dateProvider: () -> Date

    public init(
        context: NSManagedObjectContext,
        calendar: Calendar = .current,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.context = context
        self.calendar = calendar
        self.dateProvider = dateProvider
    }

    /// The year on offer right now, or `nil` outside review season.
    public func seasonYear() -> Int? {
        let now = dateProvider()
        switch calendar.component(.month, from: now) {
        case Constants.seasonOpeningMonth, Constants.seasonClosingMonth:
            return Self.reviewYear(at: now, calendar: calendar)
        default:
            return nil
        }
    }

    /// The year a review opened at `date` would cover, season or not: the
    /// year just ended in January, otherwise the current one. The TestFlight
    /// override uses it to open a review outside the season.
    public static func reviewYear(at date: Date, calendar: Calendar = .current) -> Int {
        let year = calendar.component(.year, from: date)
        return calendar.component(.month, from: date) == Constants.seasonClosingMonth ? year - 1 : year
    }

    /// The year to review right now, if it's review season *and* the user
    /// trained enough that year. This is what decides whether to show it.
    public func eligibleYear() -> Int? {
        guard let year = seasonYear(), isEligible(year: year) else {
            return nil
        }
        return year
    }

    public func isEligible(year: Int) -> Bool {
        trainingDays(in: year) >= Constants.minimumTrainingDays
    }

    /// 1 January of `year` up to the earlier of now and the end of the year.
    /// The interval of lifts exported, and the source of `through`.
    public func interval(for year: Int) -> DateInterval? {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let nextYear = calendar.date(byAdding: .year, value: 1, to: start) else {
            return nil
        }
        let end = min(nextYear, max(dateProvider(), start))
        return DateInterval(start: start, end: end)
    }

    /// The last calendar day the review covers, as the `yyyy-MM-dd` the
    /// server expects. The interval's end is exclusive, so step back an instant.
    public func throughDay(for year: Int) -> String? {
        guard let interval = interval(for: year) else {
            return nil
        }
        let lastInstant = interval.end > interval.start ? interval.end.addingTimeInterval(-1) : interval.start
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: lastInstant)
    }

    /// Distinct local days in `year` with at least one lift.
    public func trainingDays(in year: Int) -> Int {
        guard let interval = interval(for: year) else {
            return 0
        }
        let request = NSFetchRequest<NSDictionary>(entityName: Lift.entity().name ?? "Lift")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = [#keyPath(Lift.timestamp)]
        request.predicate = NSPredicate(
            format: "%K >= %@ AND %K < %@",
            #keyPath(Lift.timestamp), interval.start as NSDate,
            #keyPath(Lift.timestamp), interval.end as NSDate
        )
        let rows = (try? context.fetch(request)) ?? []
        let days = Set(rows.compactMap { row -> Date? in
            guard let timestamp = row[#keyPath(Lift.timestamp)] as? Date else {
                return nil
            }
            return calendar.startOfDay(for: timestamp)
        })
        return days.count
    }
}
