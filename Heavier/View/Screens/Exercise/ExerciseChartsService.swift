//
//  ExerciseChartsService.swift
//  Heavier
//
//  Created by Claude on 2026-08-19.
//

import Foundation

/// A single training session's worth of derived progress metrics — one point per chart.
///
/// Weights are in the app's stored (metric) units; localize with `Lift.localize(weight:)`
/// at the point of display.
public struct ExerciseSession: Identifiable, Equatable {
    /// Start of the day the session took place on.
    public let date: Date
    /// Tonnage: sets × reps × weight, summed across every lift in the session.
    public let volume: Float
    /// Highest Epley estimate produced by any set in the session.
    public let estimatedOneRepMax: Float
    /// Heaviest weight touched in the session.
    public let topSetWeight: Float
    /// Top set as a percentage of the best estimated 1RM achieved up to and including
    /// this session. `nil` when the session carried no external load, where the
    /// percentage would be meaningless rather than zero.
    public let relativeIntensity: Float?

    public var id: Date { date }
}

/// Derives the per-session series that back `ExerciseChartsView`.
///
/// Operates on `AnyLift` rather than Core Data objects so the arithmetic can be
/// tested without a managed object context.
public struct ExerciseChartsService {

    private enum Constants {
        /// Epley's divisor: e1RM = weight × (1 + reps / 30).
        static let epleyDivisor: Float = 30.0
        /// Rep ceiling applied before estimating. Epley drifts badly past roughly a
        /// dozen reps, and without a cap a 20-rep back-off set outranks a heavy triple.
        static let maximumRepsForEstimate: Int16 = 12
        /// Relative intensity is reported as a percentage.
        static let percentMultiplier: Float = 100.0
    }

    private let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    /// Collapses `lifts` into one point per calendar day, oldest first.
    ///
    /// Lifts without a timestamp cannot be placed on a time axis and are dropped.
    public func sessions(for lifts: [AnyLift]) -> [ExerciseSession] {
        let dated = lifts.compactMap { lift -> (day: Date, lift: AnyLift)? in
            guard let timestamp = lift.timestamp else {
                return nil
            }
            return (calendar.startOfDay(for: timestamp), lift)
        }

        let liftsByDay = Dictionary(grouping: dated, by: \.day).mapValues { $0.map(\.lift) }

        /// Running best across every session up to the one being built, so a day's
        /// intensity is measured against what the lifter had actually achieved by then.
        var bestEstimateToDate: Float = 0.0

        return liftsByDay.keys.sorted().compactMap { day in
            guard let liftsOnDay = liftsByDay[day] else {
                return nil
            }

            let estimate = liftsOnDay.map(estimatedOneRepMax).max() ?? 0.0
            let topSetWeight = liftsOnDay.map(\.weight).max() ?? 0.0
            bestEstimateToDate = Swift.max(bestEstimateToDate, estimate)

            return ExerciseSession(
                date: day,
                volume: liftsOnDay.reduce(0.0) { total, lift in
                    total + Float(lift.sets) * Float(lift.reps) * lift.weight
                },
                estimatedOneRepMax: estimate,
                topSetWeight: topSetWeight,
                relativeIntensity: relativeIntensity(
                    topSetWeight: topSetWeight,
                    benchmark: bestEstimateToDate
                )
            )
        }
    }

    /// Epley's estimate, with single-rep sets reported at face value.
    private func estimatedOneRepMax(for lift: AnyLift) -> Float {
        guard lift.reps > 1 else {
            return lift.weight
        }
        let reps = Float(Swift.min(lift.reps, Constants.maximumRepsForEstimate))
        return lift.weight * (1.0 + reps / Constants.epleyDivisor)
    }

    private func relativeIntensity(topSetWeight: Float, benchmark: Float) -> Float? {
        guard topSetWeight > 0.0, benchmark > 0.0 else {
            return nil
        }
        return topSetWeight / benchmark * Constants.percentMultiplier
    }
}
