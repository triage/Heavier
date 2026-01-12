//
//  TrainingSplit.swift
//  Heavier
//
//  Created by GitHub Copilot on 01/11/26.
//

import Foundation

/// Represents a single training session's date and the movement types trained that day.
public struct DayMovementTypes {
    public let date: String
    public let movementTypes: [MovementType]
}

extension Array where Element == Lift {
    /// Analyzes the training split from a collection of lifts.
    /// Groups lifts by date and determines movement types for each session.
    ///
    /// - Returns: An array of `DayMovementTypes` (date + movement types), sorted by date descending.
    public func trainingMovementTypesByDate() -> [DayMovementTypes] {
        guard !isEmpty else { return [] }

        // Group lifts by date (yyyy-MM-dd format)
        let ymdFormatter = DateFormatter()
        ymdFormatter.calendar = Calendar(identifier: .gregorian)
        ymdFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        ymdFormatter.dateFormat = "yyyy-MM-dd"

        var sessionsByDate: [String: [MovementType]] = [:]
        for lift in self {
            guard let timestamp = lift.timestamp, let movementType = lift.exercise?.movementType else { continue }
            let dateKey = ymdFormatter.string(from: timestamp)
            if let mt = MovementType(rawValue: movementType) {
                sessionsByDate[dateKey, default: []].append(mt)
            }
        }

        // Convert to DayMovementTypes and filter out 'unknown'
        var results: [DayMovementTypes] = []
        for (dateKey, movementTypes) in sessionsByDate {
            var filtered = movementTypes
            if filtered.count > 1 {
                filtered = filtered.filter { $0 != .unknown }
            }
            results.append(DayMovementTypes(date: dateKey, movementTypes: filtered))
        }

        // Sort by date descending (most recent first)
        results.sort { $0.date > $1.date }

        return results
    }
}
