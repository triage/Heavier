//
//  RecommendedLiftHistory.swift
//  Heavier
//
//  Created by Eric Schulte on 8/21/26.
//

import Foundation

/// A single weight/rep combination performed on a given day, with every matching
/// set collapsed into one entry.
struct RecommendedLiftHistoryEntry: Sendable, Equatable {
    /// Weight for one rep, already localized into the user's preferred units.
    /// `0` means the movement was performed at bodyweight.
    let weight: Double
    let reps: Int
    let sets: Int
}

/// One day of training for a single exercise.
struct RecommendedLiftHistoryDay: Sendable, Equatable {
    /// `yyyy-MM-dd`, in UTC — matches the wire format the cloud function expects.
    let date: String
    /// Combinations performed that day, heaviest first.
    let entries: [RecommendedLiftHistoryEntry]

    var totalSets: Int {
        entries.reduce(0) { $0 + $1.sets }
    }
}

extension RecommendedLiftHistoryDay {
    /// The heaviest combination of the day. Treated as the day's work set when
    /// deciding how a recommendation compares to the previous session.
    var topEntry: RecommendedLiftHistoryEntry? {
        entries.first
    }
}

extension Array where Element == RecommendedLiftHistoryDay {
    /// Heaviest weight seen anywhere in the history. `nil` when the exercise has
    /// only ever been performed at bodyweight (or there is no history at all).
    var heaviestWeight: Double? {
        let weights = flatMap { $0.entries }.map { $0.weight }.filter { $0 > 0 }
        return weights.max()
    }

    /// `true` when every recorded set was performed at bodyweight, which means a
    /// weighted recommendation would be nonsense for this movement.
    var isBodyweightOnly: Bool {
        let entries = flatMap { $0.entries }
        return !entries.isEmpty && entries.allSatisfy { $0.weight <= 0 }
    }
}
