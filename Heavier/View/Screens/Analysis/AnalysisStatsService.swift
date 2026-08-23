//
//  AnalysisStatsService.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import Foundation
import CoreData

/// Lifetime totals for the analysis screen's empty state.
///
/// `totalVolume` is in the app's stored (metric) units, like everything else
/// that comes out of Core Data. Localize with `Lift.localize(weight:)` at the
/// point of display.
public struct AnalysisStats: Equatable {
    /// Calendar days from the first lift through today, inclusive. A history
    /// that starts today is one day, not zero.
    public let daysSinceFirstLift: Int
    /// Distinct local-calendar days that have at least one lift.
    public let workoutDays: Int
    /// Exercises the user has actually lifted. The app seeds hundreds of
    /// exercises it has never touched; those are a catalogue, not history.
    public let uniqueExercises: Int
    /// `Lift` rows. One row is a set-group (`3 × 10 @ 135`), not a single set.
    public let liftCount: Int
    /// Tonnage: sets × reps × weight, summed over every lift.
    public let totalVolume: Float
    /// Calendar weeks spanned by the first and last training day. Mirrors the
    /// server's `_span_weeks`, which measures the ends and ignores the middle.
    public let spanWeeks: Float

    public static let empty = AnalysisStats(
        daysSinceFirstLift: 0,
        workoutDays: 0,
        uniqueExercises: 0,
        liftCount: 0,
        totalVolume: 0.0,
        spanWeeks: 0.0
    )

    /// Whether the server would accept a history this size, checked here so a
    /// new user gets "keep logging" instead of a round trip that can only fail.
    /// Kept in step with `check_history_is_analysable` in
    /// `API/functions/history_analysis_jobs.py`.
    public var isEligibleForAnalysis: Bool {
        workoutDays >= Constants.minimumTrainingDays && spanWeeks >= Constants.minimumSpanWeeks
    }

    /// Training days still to log before an analysis unlocks.
    public var trainingDaysRemaining: Int {
        max(0, Constants.minimumTrainingDays - workoutDays)
    }

    public enum Constants {
        /// Server's `MIN_SESSIONS`.
        public static let minimumTrainingDays = 20
        /// Server's `MIN_SPAN_WEEKS`.
        public static let minimumSpanWeeks: Float = 8.0
    }
}

/// Derives the lifetime totals shown on the analysis screen.
///
/// Reads every lift the user has, so it fetches dictionaries rather than
/// managed objects — a three-year history is thousands of rows, and faulting
/// each one to read four scalars is the difference between instant and visible.
public class AnalysisStatsService {

    private enum Constants {
        /// Days in a week, for the span calculation.
        static let daysPerWeek: Float = 7.0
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

    /// Lifetime totals across the whole store. Returns `.empty` when there are
    /// no lifts or the fetch fails — the screen has something to say either way.
    public func stats() -> AnalysisStats {
        guard let rows = fetchLiftRows(), !rows.isEmpty else {
            return .empty
        }

        var days = Set<Date>()
        var volume: Float = 0.0

        for row in rows {
            if let timestamp = row[#keyPath(Lift.timestamp)] as? Date {
                days.insert(calendar.startOfDay(for: timestamp))
            }
            let sets = row[#keyPath(Lift.sets)] as? Int16 ?? 0
            let reps = row[#keyPath(Lift.reps)] as? Int16 ?? 0
            let weight = row[#keyPath(Lift.weight)] as? Float ?? 0.0
            volume += Float(sets) * Float(reps) * weight
        }

        return AnalysisStats(
            daysSinceFirstLift: daysSinceFirstLift(trainingDays: days),
            workoutDays: days.count,
            uniqueExercises: countExercisesWithLifts(),
            liftCount: rows.count,
            totalVolume: volume,
            spanWeeks: spanWeeks(trainingDays: days)
        )
    }

    /// The four scalars the totals need, without materializing `Lift` objects.
    private func fetchLiftRows() -> [[String: Any]]? {
        let request = NSFetchRequest<NSDictionary>(entityName: Lift.entity().name ?? "Lift")
        request.resultType = .dictionaryResultType
        // A dictionary fetch reads the store, not the context's pending edits.
        // Saying so explicitly avoids relying on that being the default.
        request.includesPendingChanges = false
        request.propertiesToFetch = [
            #keyPath(Lift.timestamp),
            #keyPath(Lift.sets),
            #keyPath(Lift.reps),
            #keyPath(Lift.weight)
        ]
        return (try? context.fetch(request))?.compactMap { $0 as? [String: Any] }
    }

    /// Counts exercises with at least one lift. Expressed as a predicate so the
    /// store does the counting; the seeded catalogue never leaves SQLite.
    private func countExercisesWithLifts() -> Int {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: Exercise.entity().name ?? "Exercise")
        request.predicate = NSPredicate(format: "lifts.@count > 0")
        return (try? context.count(for: request)) ?? 0
    }

    private func daysSinceFirstLift(trainingDays: Set<Date>) -> Int {
        guard let first = trainingDays.min() else {
            return 0
        }
        let today = calendar.startOfDay(for: dateProvider())
        let elapsed = calendar.dateComponents([.day], from: first, to: today).day ?? 0
        return max(0, elapsed) + 1
    }

    private func spanWeeks(trainingDays: Set<Date>) -> Float {
        guard trainingDays.count > 1, let first = trainingDays.min(), let last = trainingDays.max() else {
            return 0.0
        }
        let elapsed = calendar.dateComponents([.day], from: first, to: last).day ?? 0
        return Float(elapsed) / Constants.daysPerWeek
    }
}
