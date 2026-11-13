//
//  GoalProgress.swift
//  Heavier
//

import Foundation

/// Judges today's lifts for an exercise against its recommended goal.
///
/// A goal of "S sets of R reps at W" needs S sets that each have at least R reps
/// at a weight of at least W. Sets below the goal weight (warm-ups, back-off sets)
/// or short of the goal reps don't count toward it, so a pile of light sets can't
/// meet the goal on volume alone. A goal weight of 0 is a bodyweight exercise:
/// only sets and reps are judged.
///
/// This local judgement is the offline fallback. The `lift_goal_progress` cloud function
/// (see `GoalProgressService`) applies the same rules and can also adjust the goal when
/// the lifter clearly won't hit it (short on reps, or settled on a lighter weight).
struct GoalProgress: Equatable {

    enum Status: Equatable {
        case notMet
        case met
        /// Met, and went beyond the goal on the counting sets: more sets, more reps, or more weight
        case exceeded
    }

    private enum Constants {
        /// Weights within this fraction of the goal weight count as equal to it, so
        /// lb/kg conversion rounding (e.g. 184.9 lb) is neither a miss nor "heavier"
        static let weightTolerance = 0.01
    }

    let status: Status
    /// The goal today's lifts are judged against: the recommended goal, or an adjusted
    /// one when `isAdjusted`. Its weight is in the user's display units.
    let goal: RecommendedLiftResponse
    /// Whether `goal` was lowered from the recommended goal to match how today is going
    let isAdjusted: Bool
    /// Sets done today that meet the goal's weight and reps
    let countingSets: Int
    /// Goal sets still to do; 0 once the goal is met
    let setsRemaining: Int

    var metGoal: Bool {
        status != .notMet
    }

    /// - Parameters:
    ///   - goal: Today's recommended goal. Its weight is in the user's display units.
    ///   - lifts: Today's lifts for the exercise, including the one just recorded.
    ///   - localizeWeight: Converts a stored lift weight to display units.
    init(
        goal: RecommendedLiftResponse,
        lifts: [AnyLift],
        localizeWeight: (Float) -> Float = { Lift.localize(weight: $0) }
    ) {
        let isBodyweight = goal.weight == 0
        let minimumWeight = goal.weight * (1 - Constants.weightTolerance)
        let heavierThanGoal = goal.weight * (1 + Constants.weightTolerance)

        let counting = lifts.filter { lift in
            Int(lift.reps) >= goal.reps
                && (isBodyweight || Double(localizeWeight(lift.weight)) >= minimumWeight)
        }
        let countingSets = counting.reduce(0) { $0 + Int($1.sets) }

        self.goal = goal
        self.isAdjusted = false
        self.countingSets = countingSets
        self.setsRemaining = max(0, goal.sets - countingSets)

        if countingSets < goal.sets {
            status = .notMet
        } else if countingSets > goal.sets
                    || counting.contains(where: { Int($0.reps) > goal.reps })
                    || (!isBodyweight && counting.contains(where: { Double(localizeWeight($0.weight)) > heavierThanGoal })) {
            status = .exceeded
        } else {
            status = .met
        }
    }

    /// Progress as judged by the `lift_goal_progress` cloud function.
    init(status: Status, goal: RecommendedLiftResponse, isAdjusted: Bool, countingSets: Int, setsRemaining: Int) {
        self.status = status
        self.goal = goal
        self.isAdjusted = isAdjusted
        self.countingSets = countingSets
        self.setsRemaining = setsRemaining
    }
}
