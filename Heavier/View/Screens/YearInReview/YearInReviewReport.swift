//
//  YearInReviewReport.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import Foundation

/// A finished Year in Review, decoded from the job document's `review` field.
///
/// Every figure is computed exactly on the server; the model only contributes
/// `muscleGroups` and `persona`, either of which is `nil` when its call failed.
/// Contract: `docs/year-in-review-api.md`.
///
/// Weights (`totalVolume`, the estimated 1RMs) are in kilograms, the unit Core
/// Data stores. Convert with `Lift.localize(weight:)` at the point of display.
struct YearInReviewReport: Codable, Equatable, Sendable {

    struct FavoriteExercise: Codable, Equatable, Sendable, Identifiable {
        let exerciseId: String
        let name: String
        /// Training days this exercise was logged on.
        let days: Int
        let sets: Int

        var id: String { exerciseId }
    }

    struct ImprovedExercise: Codable, Equatable, Sendable, Identifiable {
        let exerciseId: String
        let name: String
        /// Kilograms.
        let startEstimatedOneRepMax: Double
        /// Kilograms.
        let endEstimatedOneRepMax: Double
        /// 0.25 means a 25% gain.
        let fractionGained: Double

        var id: String { exerciseId }
    }

    struct BusiestMonth: Codable, Equatable, Sendable {
        /// 1–12.
        let month: Int
        let days: Int
    }

    struct MuscleGroupShare: Codable, Equatable, Sendable, Identifiable {
        let muscleGroup: MuscleGroup
        let sets: Int
        /// Share of the year's sets, 0–1.
        let fraction: Double

        var id: MuscleGroup { muscleGroup }
    }

    struct Persona: Codable, Equatable, Sendable {
        /// Written by the model in the user's language.
        let title: String
        let description: String
    }

    let schemaVersion: Int
    let year: Int
    let through: String
    let units: String
    let trainingDays: Int
    let averageDaysPerWeek: Double
    let exerciseCount: Int
    let totalSets: Int
    let totalReps: Int
    /// Kilograms. Bodyweight sets contribute nothing.
    let totalVolume: Double
    let favoriteExercises: [FavoriteExercise]
    let mostImproved: [ImprovedExercise]
    let busiestMonth: BusiestMonth?
    let longestWeekStreak: Int
    let muscleGroups: [MuscleGroupShare]?
    let persona: Persona?

    enum Constants {
        /// The only `schemaVersion` this build knows how to render. A newer
        /// server shape is refused rather than half-rendered.
        static let supportedSchemaVersion = 1
    }

    /// Decodes the job document's `review` map, refusing a schema this build
    /// doesn't understand.
    static func decode(firestoreMap: [String: Any]) throws -> YearInReviewReport {
        let data = try JSONSerialization.data(withJSONObject: firestoreMap)
        let report = try JSONDecoder().decode(YearInReviewReport.self, from: data)
        guard report.schemaVersion == Constants.supportedSchemaVersion else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "Unsupported year in review schema \(report.schemaVersion)"
            ))
        }
        return report
    }
}

// MARK: - Muscle groups

/// The fixed, language-neutral codes the server classifies exercises into.
/// Localized here, never on the server.
enum MuscleGroup: String, Codable, CaseIterable, Sendable {
    case chest
    case back
    case shoulders
    case arms
    case legs
    case core
    case fullBody = "full_body"
    case other

    /// An unrecognised code from a newer server lands in `other` rather than
    /// failing the whole review.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MuscleGroup(rawValue: raw) ?? .other
    }

    var localizedName: String {
        switch self {
        case .chest:
            return String(localized: "Chest", comment: "Year in Review - muscle group")
        case .back:
            return String(localized: "Back", comment: "Year in Review - muscle group")
        case .shoulders:
            return String(localized: "Shoulders", comment: "Year in Review - muscle group")
        case .arms:
            return String(localized: "Arms", comment: "Year in Review - muscle group")
        case .legs:
            return String(localized: "Legs", comment: "Year in Review - muscle group")
        case .core:
            return String(localized: "Core", comment: "Year in Review - muscle group")
        case .fullBody:
            return String(localized: "Full body", comment: "Year in Review - muscle group")
        case .other:
            return String(localized: "Other", comment: "Year in Review - muscle group")
        }
    }
}

// MARK: - Sample data

extension YearInReviewReport {

    /// A plausible full year, for previews and the mock backend.
    static let sample = YearInReviewReport(
        schemaVersion: Constants.supportedSchemaVersion,
        year: 2026,
        through: "2026-12-31",
        units: "kg",
        trainingDays: 156,
        averageDaysPerWeek: 3.1,
        exerciseCount: 34,
        totalSets: 2_412,
        totalReps: 21_780,
        totalVolume: 487_250.0,
        favoriteExercises: [
            .init(exerciseId: "ex-1", name: "Back Squat", days: 71, sets: 352),
            .init(exerciseId: "ex-2", name: "Bench Press", days: 64, sets: 301),
            .init(exerciseId: "ex-3", name: "Pull-Up", days: 58, sets: 240)
        ],
        mostImproved: [
            .init(exerciseId: "ex-4", name: "Deadlift", startEstimatedOneRepMax: 140,
                  endEstimatedOneRepMax: 182.5, fractionGained: 0.304),
            .init(exerciseId: "ex-1", name: "Back Squat", startEstimatedOneRepMax: 120,
                  endEstimatedOneRepMax: 148, fractionGained: 0.233),
            .init(exerciseId: "ex-5", name: "Overhead Press", startEstimatedOneRepMax: 55,
                  endEstimatedOneRepMax: 64, fractionGained: 0.164)
        ],
        busiestMonth: .init(month: 3, days: 18),
        longestWeekStreak: 14,
        muscleGroups: [
            .init(muscleGroup: .legs, sets: 820, fraction: 0.34),
            .init(muscleGroup: .back, sets: 579, fraction: 0.24),
            .init(muscleGroup: .chest, sets: 434, fraction: 0.18),
            .init(muscleGroup: .shoulders, sets: 289, fraction: 0.12),
            .init(muscleGroup: .arms, sets: 193, fraction: 0.08),
            .init(muscleGroup: .core, sets: 97, fraction: 0.04)
        ],
        persona: .init(
            title: "The Leg Day Loyalist",
            description: "While others skipped it, you made squats a ritual — and your deadlift followed you all the way up."
        )
    )

    /// The model call failed: no muscle groups, no persona, and a newer lifter
    /// with no exercise trained long enough to count as most improved.
    static let sampleWithoutModel = YearInReviewReport(
        schemaVersion: Constants.supportedSchemaVersion,
        year: 2026,
        through: "2026-12-31",
        units: "kg",
        trainingDays: 12,
        averageDaysPerWeek: 1.4,
        exerciseCount: 6,
        totalSets: 108,
        totalReps: 940,
        totalVolume: 21_400.0,
        favoriteExercises: [
            .init(exerciseId: "ex-1", name: "Sentadilla", days: 10, sets: 30)
        ],
        mostImproved: [],
        busiestMonth: .init(month: 11, days: 7),
        longestWeekStreak: 3,
        muscleGroups: nil,
        persona: nil
    )
}
