//
//  ExerciseChartsService.swift
//  Heavier
//
//  Created by Claude on 2026-08-19.
//

import Foundation

/// Which family of metrics an exercise's history is best described by.
///
/// Weight-based charts collapse to flat lines at zero for pull-ups, push-ups and
/// dips: tonnage, Epley estimates and top-set weight are all functions of a load
/// that was never recorded. Those exercises progress through reps, so they get a
/// rep-based set of charts instead.
public enum ExerciseChartStyle: Equatable {
    /// External load was recorded often enough for weight-based charts to mean something.
    case loaded
    /// The exercise is carried by reps, not load.
    case bodyweight
}

/// A single training session's worth of derived progress metrics — one point per chart.
///
/// Weights are in the app's stored (metric) units; localize with `Lift.localize(weight:)`
/// at the point of display. Rep counts are unitless and need no conversion.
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
    /// Every rep performed in the session: sets × reps, summed. The bodyweight
    /// analogue of volume load, and the number that actually moves for push-ups.
    public let totalReps: Int
    /// Most reps completed in a single set — the bodyweight analogue of a top set.
    public let bestSetReps: Int
    /// Mean reps per set across the session. Separates "more sets of the same" from
    /// "the sets themselves got harder", which total reps alone cannot show.
    public let averageRepsPerSet: Float
    /// Best set as a percentage of the best single set achieved up to and including
    /// this session. Sits at 100% on every rep PR, and shows how close the back-off
    /// weeks stayed to it. `nil` when the session recorded no reps.
    public let repIntensity: Float?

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
        /// Share of sessions that must carry external load before weight-based charts
        /// are worth drawing. Set at half so that a lifter who has only recently
        /// started adding a belt to their pull-ups still sees the rep history that
        /// makes up most of their log, rather than a run of zeroes with one spike.
        static let loadedSessionShare: Float = 0.5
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

        /// Running bests across every session up to the one being built, so a day's
        /// intensity is measured against what the lifter had actually achieved by then.
        var bestEstimateToDate: Float = 0.0
        var bestSetRepsToDate = 0

        return liftsByDay.keys.sorted().compactMap { day in
            guard let liftsOnDay = liftsByDay[day] else {
                return nil
            }

            let estimate = liftsOnDay.map(estimatedOneRepMax).max() ?? 0.0
            let topSetWeight = liftsOnDay.map(\.weight).max() ?? 0.0
            bestEstimateToDate = Swift.max(bestEstimateToDate, estimate)

            let totalSets = liftsOnDay.reduce(0) { $0 + Int($1.sets) }
            let totalReps = liftsOnDay.reduce(0) { $0 + Int($1.sets) * Int($1.reps) }
            let bestSetReps = liftsOnDay.map { Int($0.reps) }.max() ?? 0
            bestSetRepsToDate = Swift.max(bestSetRepsToDate, bestSetReps)

            return ExerciseSession(
                date: day,
                volume: liftsOnDay.reduce(0.0) { total, lift in
                    total + Float(lift.sets) * Float(lift.reps) * lift.weight
                },
                estimatedOneRepMax: estimate,
                topSetWeight: topSetWeight,
                relativeIntensity: percentage(of: topSetWeight, against: bestEstimateToDate),
                totalReps: totalReps,
                bestSetReps: bestSetReps,
                averageRepsPerSet: totalSets > 0 ? Float(totalReps) / Float(totalSets) : 0.0,
                repIntensity: percentage(
                    of: Float(bestSetReps),
                    against: Float(bestSetRepsToDate)
                )
            )
        }
    }

    /// Whether `lifts` should be charted by load or by reps.
    ///
    /// Judged per session rather than per lift so that one weighted set does not
    /// flip an otherwise unloaded history onto axes where it reads as zero.
    public func style(for lifts: [AnyLift]) -> ExerciseChartStyle {
        let sessions = sessions(for: lifts)
        guard !sessions.isEmpty else {
            return .loaded
        }
        let loaded = sessions.filter { $0.topSetWeight > 0.0 }.count
        return Float(loaded) >= Float(sessions.count) * Constants.loadedSessionShare ? .loaded : .bodyweight
    }

    /// Epley's estimate, with single-rep sets reported at face value.
    private func estimatedOneRepMax(for lift: AnyLift) -> Float {
        guard lift.reps > 1 else {
            return lift.weight
        }
        let reps = Float(Swift.min(lift.reps, Constants.maximumRepsForEstimate))
        return lift.weight * (1.0 + reps / Constants.epleyDivisor)
    }

    /// `value` as a percentage of `benchmark`, or `nil` when either is absent and the
    /// ratio would be a misleading zero rather than a real reading.
    private func percentage(of value: Float, against benchmark: Float) -> Float? {
        guard value > 0.0, benchmark > 0.0 else {
            return nil
        }
        return value / benchmark * Constants.percentMultiplier
    }
}
