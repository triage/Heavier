//
//  TodayWorkoutStatusService.swift
//  Heavier
//
//  Created by Claude on 2026-02-01.
//

import Foundation
import CoreData

/// Service that checks the user's workout status for today.
/// Use this to determine what content to show based on whether the user
/// has already completed a workout.
public class TodayWorkoutStatusService {

    private let context: NSManagedObjectContext
    private let calendar: Calendar
    private let dateProvider: () -> Date

    /// Initialize with a managed object context.
    /// - Parameters:
    ///   - context: The Core Data managed object context to use for queries
    ///   - calendar: Calendar to use for date calculations (defaults to .current)
    ///   - dateProvider: Closure that returns the current date (defaults to Date())
    public init(
        context: NSManagedObjectContext,
        calendar: Calendar = .current,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.context = context
        self.calendar = calendar
        self.dateProvider = dateProvider
    }

    /// Checks if the user has worked out today and their last lift was more than the specified duration ago.
    /// - Parameter minimumElapsedTime: The minimum time that must have passed since the last lift (defaults to 1 hour)
    /// - Returns: `true` if the user has lifts today AND the most recent lift was more than `minimumElapsedTime` ago
    public func hasCompletedWorkoutWithElapsedTime(minimumElapsedTime: TimeInterval = 60 * 60) -> Bool {
        let now = dateProvider()

        guard let liftsToday = fetchLiftsToday() else {
            return false
        }

        guard !liftsToday.isEmpty else {
            return false
        }

        guard let mostRecentTimestamp = mostRecentLiftTimestamp(from: liftsToday) else {
            return false
        }

        let cutoffTime = now.addingTimeInterval(-minimumElapsedTime)
        return mostRecentTimestamp < cutoffTime
    }

    /// Fetches all lifts recorded today.
    /// - Returns: Array of lifts from today, or nil if the fetch fails
    public func fetchLiftsToday() -> [Lift]? {
        let now = dateProvider()
        let dateComponents = calendar.dateComponents([.year, .month, .day], from: now)

        guard let fetchRequest = Lift.CoreData.fetchRequest(day: dateComponents) else {
            return nil
        }

        return try? context.fetch(fetchRequest)
    }

    /// Returns the timestamp of the most recent lift from a collection.
    /// - Parameter lifts: Array of lifts to search
    /// - Returns: The most recent timestamp, or nil if no valid timestamps exist
    public func mostRecentLiftTimestamp(from lifts: [Lift]) -> Date? {
        lifts
            .compactMap { $0.timestamp }
            .max()
    }
}
