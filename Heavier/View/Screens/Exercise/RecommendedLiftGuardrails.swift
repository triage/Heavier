//
//  RecommendedLiftGuardrails.swift
//  Heavier
//
//  Created by Eric Schulte on 8/21/26.
//

import Foundation

/// Deterministic bounds applied to a recommendation produced by the on-device
/// model.
///
/// The on-device foundation model is small, and small models are unreliable at
/// arithmetic: it will occasionally suggest 8 sets, or a weight nowhere near
/// anything the lifter has actually handled. Rather than trusting the model to
/// respect the rules in its instructions, we let it propose and then snap the
/// proposal onto values that are safe to show. Everything here is pure and
/// synchronous so it can be unit tested without a model.
enum RecommendedLiftGuardrails {

    private enum Constants {
        /// Most a recommendation may exceed the heaviest weight in recent
        /// history. Progressive overload is incremental — a jump larger than
        /// this is the model hallucinating, not coaching.
        static let maximumWeightIncreaseFraction = 0.15

        /// Most a recommendation may fall below the heaviest weight in recent
        /// history. Deloads are legitimate, but a recommendation below this is
        /// almost certainly the model latching onto a warmup set.
        static let maximumWeightDecreaseFraction = 0.30

        /// Floor for reps and sets. A recommendation of zero would render as
        /// "0 sets 0 reps" in the UI.
        static let minimumRepsOrSets = 1

        /// Longest `reason` we will show. The on-device model sometimes runs on;
        /// the UI is a single supporting line under the goal.
        static let maximumReasonCharacters = 240

        /// Weights closer together than this count as the same weight. Loads are
        /// stored in kilograms and converted for imperial users, so an unchanged
        /// 225 lb comes back as 225.00002 — without a tolerance every imperial
        /// "maintain" would be reported as a decrease.
        static let weightComparisonTolerance = 0.05
    }

    // MARK: - Goal ranges

    /// Rep range the instructions ask the model to work within, per goal.
    /// Mirrors the guidance in the `exercise_goal` cloud function so both paths
    /// recommend comparable work.
    static func nominalRepRange(for goal: Settings.Goal) -> ClosedRange<Int> {
        switch goal {
        case .hypertrophy:
            return 6...12
        case .strength:
            return 1...6
        case .endurance:
            return 12...20
        }
    }

    /// Rep range a recommendation is clamped into. Wider at the top than
    /// ``nominalRepRange(for:)`` because isolation and constant-tension
    /// movements (lateral raises, calf raises, cable work) legitimately run well
    /// above the goal's usual ceiling.
    static func allowedRepRange(for goal: Settings.Goal) -> ClosedRange<Int> {
        switch goal {
        case .hypertrophy:
            return 5...25
        case .strength:
            return 1...8
        case .endurance:
            return 10...50
        }
    }

    /// Set range per goal. Clamped strictly — unlike reps there is no exercise
    /// type that justifies exceeding it.
    static func allowedSetRange(for goal: Settings.Goal) -> ClosedRange<Int> {
        switch goal {
        case .hypertrophy:
            return 3...5
        case .strength:
            return 3...6
        case .endurance:
            return 2...4
        }
    }

    // MARK: - Sanitizing

    /// Snap a model proposal onto a recommendation that is safe to display.
    ///
    /// - Returns: `nil` when the proposal is unusable (non-finite or negative
    ///   numbers), which callers should treat as a reason to fall back to the
    ///   cloud recommendation rather than showing nonsense.
    static func sanitize(
        weight: Double,
        reps: Int,
        sets: Int,
        reason: String?,
        goal: Settings.Goal,
        units: Settings.Units,
        history: [RecommendedLiftHistoryDay]
    ) -> RecommendedLiftResponse? {
        guard weight.isFinite, weight >= 0, reps > 0, sets > 0 else {
            return nil
        }

        let clampedReps = clamp(reps, to: allowedRepRange(for: goal))
        let clampedSets = clamp(sets, to: allowedSetRange(for: goal))
        let clampedWeight = sanitizeWeight(weight, units: units, history: history)

        return RecommendedLiftResponse(
            weight: clampedWeight,
            reps: clampedReps,
            sets: clampedSets,
            change: change(
                weight: clampedWeight,
                reps: clampedReps,
                sets: clampedSets,
                history: history
            ).rawValue,
            reason: sanitizeReason(reason)
        )
    }

    /// Round onto a weight the lifter can actually load, and keep it within
    /// striking distance of what they have recently handled.
    static func sanitizeWeight(
        _ weight: Double,
        units: Settings.Units,
        history: [RecommendedLiftHistoryDay]
    ) -> Double {
        // A movement only ever performed at bodyweight stays at bodyweight, no
        // matter what the model proposed.
        if history.isBodyweightOnly {
            return 0
        }

        guard let heaviest = history.heaviestWeight, heaviest > 0 else {
            return rounded(weight, units: units)
        }

        let upperBound = heaviest * (1 + Constants.maximumWeightIncreaseFraction)
        let lowerBound = heaviest * (1 - Constants.maximumWeightDecreaseFraction)
        let bounded = Swift.min(Swift.max(weight, lowerBound), upperBound)
        let snapped = rounded(bounded, units: units)

        // Rounding can push a small weight to zero, which the UI reads as
        // bodyweight. Fall back to the smallest loadable increment instead.
        return snapped > 0 ? snapped : Double(units.interval)
    }

    /// Round to the smallest increment the lifter can actually load
    /// (5 lb plates imperial, 2.5 kg metric).
    static func rounded(_ weight: Double, units: Settings.Units) -> Double {
        let interval = Double(units.interval)
        guard interval > 0 else { return weight }
        let capped = Swift.min(weight, Double(units.maxWeight))
        return (capped / interval).rounded() * interval
    }

    static func sanitizeReason(_ reason: String?) -> String? {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty else {
            return nil
        }
        guard reason.count > Constants.maximumReasonCharacters else {
            return reason
        }
        return String(reason.prefix(Constants.maximumReasonCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    // MARK: - Change

    /// How a recommendation differs from the last session. Derived here rather
    /// than asked of the model — it is a comparison of two numbers, and the
    /// model has no business getting it wrong.
    ///
    /// Raw values match the vocabulary the `exercise_goal` cloud function emits
    /// so both paths write the same strings into the response cache.
    enum Change: String {
        case weightIncrease = "weight_increase"
        case weightDecrease = "weight_decrease"
        case repIncrease = "rep_increase"
        case repDecrease = "rep_decrease"
        case setIncrease = "set_increase"
        case setDecrease = "set_decrease"
        case maintain
    }

    static func change(
        weight: Double,
        reps: Int,
        sets: Int,
        history: [RecommendedLiftHistoryDay]
    ) -> Change {
        guard let previous = history.first?.topEntry else {
            return .maintain
        }
        if weight > previous.weight + Constants.weightComparisonTolerance { return .weightIncrease }
        if weight < previous.weight - Constants.weightComparisonTolerance { return .weightDecrease }
        if reps > previous.reps { return .repIncrease }
        if reps < previous.reps { return .repDecrease }
        if sets > previous.sets { return .setIncrease }
        if sets < previous.sets { return .setDecrease }
        return .maintain
    }

    // MARK: - Helpers

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        Swift.min(
            Swift.max(value, Swift.max(range.lowerBound, Constants.minimumRepsOrSets)),
            range.upperBound
        )
    }
}
