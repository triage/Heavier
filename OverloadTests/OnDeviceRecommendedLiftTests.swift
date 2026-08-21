//
//  OnDeviceRecommendedLiftTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-21.
//

import Testing
import Foundation
@testable import Heavier

/// Covers the pure pieces of the on-device recommendation path: the history
/// value types, the prompt text, and the guardrails that make a small model's
/// output safe to display. None of these need Apple Intelligence, a network, or
/// a Core Data stack.
struct OnDeviceRecommendedLiftTests {

    // MARK: - Helpers

    private struct MockLift: AnyLift {
        var sets: Int16
        var reps: Int16
        var weight: Float
        var timestamp: Date?
    }

    private func day(
        _ date: String,
        _ entries: [(weight: Double, reps: Int, sets: Int)]
    ) -> RecommendedLiftHistoryDay {
        RecommendedLiftHistoryDay(
            date: date,
            entries: entries.map {
                RecommendedLiftHistoryEntry(weight: $0.weight, reps: $0.reps, sets: $0.sets)
            }
        )
    }

    // MARK: - History

    @Test func historyOrdersDaysNewestFirst() {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"

        let older = formatter.date(from: "2025-12-08")!
        let newer = formatter.date(from: "2025-12-10")!

        let history = RecommendedLiftService.history(from: [
            MockLift(sets: 3, reps: 8, weight: 100, timestamp: older),
            MockLift(sets: 3, reps: 8, weight: 100, timestamp: newer)
        ])

        #expect(history.map { $0.date } == ["2025-12-10", "2025-12-08"])
    }

    @Test func historyOrdersEntriesHeaviestFirst() {
        let date = Date()
        let history = RecommendedLiftService.history(from: [
            MockLift(sets: 1, reps: 15, weight: 60, timestamp: date),
            MockLift(sets: 2, reps: 8, weight: 100, timestamp: date),
            MockLift(sets: 1, reps: 8, weight: 80, timestamp: date)
        ])

        #expect(history.count == 1)
        let weights = history[0].entries.map { $0.weight }
        #expect(weights == weights.sorted(by: >))
        #expect(history[0].topEntry?.reps == 8)
    }

    @Test func historyCombinesMatchingSetsAndTotalsThem() {
        let date = Date()
        let history = RecommendedLiftService.history(from: [
            MockLift(sets: 2, reps: 10, weight: 100, timestamp: date),
            MockLift(sets: 3, reps: 10, weight: 100, timestamp: date)
        ])

        #expect(history.count == 1)
        #expect(history[0].entries.count == 1)
        #expect(history[0].entries[0].sets == 5)
        #expect(history[0].totalSets == 5)
    }

    @Test func heaviestWeightIgnoresBodyweightSets() {
        let history = [
            day("2025-12-10", [(weight: 0, reps: 12, sets: 3)]),
            day("2025-12-08", [(weight: 45, reps: 10, sets: 3)])
        ]
        #expect(history.heaviestWeight == 45)
        #expect(history.isBodyweightOnly == false)
    }

    @Test func bodyweightOnlyHistoryIsDetected() {
        let history = [day("2025-12-10", [(weight: 0, reps: 12, sets: 3)])]
        #expect(history.isBodyweightOnly)
        #expect(history.heaviestWeight == nil)
    }

    @Test func emptyHistoryIsNotBodyweightOnly() {
        let history: [RecommendedLiftHistoryDay] = []
        #expect(history.isBodyweightOnly == false)
        #expect(history.heaviestWeight == nil)
    }

    // MARK: - Payload compatibility

    @Test func payloadKeepsTheCloudWireShape() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 2)])]
        let payload = RecommendedLiftService.payload(from: history)

        #expect(payload.count == 1)
        #expect(payload[0]["date"] as? String == "2025-12-10")
        #expect(payload[0]["total_sets"] as? Int == 2)

        let lifts = payload[0]["lifts"] as? [[String: Any]]
        #expect(lifts?.count == 1)
        #expect(lifts?[0]["weight"] as? Double == 200)
        #expect(lifts?[0]["reps"] as? Int == 8)
        #expect(lifts?[0]["sets"] as? Int == 2)
    }

    // MARK: - Guardrails: sets and reps

    @Test func setsAreClampedToTheGoalRange() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 3)])]

        let tooMany = RecommendedLiftGuardrails.sanitize(
            weight: 200, reps: 8, sets: 9, reason: nil,
            goal: .hypertrophy, units: .imperial, history: history
        )
        #expect(tooMany?.sets == 5)

        let tooFew = RecommendedLiftGuardrails.sanitize(
            weight: 200, reps: 8, sets: 1, reason: nil,
            goal: .hypertrophy, units: .imperial, history: history
        )
        #expect(tooFew?.sets == 3)
    }

    @Test func repsAreClampedToTheGoalsAllowedRange() {
        let history = [day("2025-12-10", [(weight: 200, reps: 5, sets: 3)])]

        let strength = RecommendedLiftGuardrails.sanitize(
            weight: 200, reps: 30, sets: 4, reason: nil,
            goal: .strength, units: .imperial, history: history
        )
        #expect(strength?.reps == 8)

        // Hypertrophy tolerates high-rep isolation work well above the nominal
        // 6-12 range, so 20 reps survives untouched.
        let hypertrophy = RecommendedLiftGuardrails.sanitize(
            weight: 200, reps: 20, sets: 4, reason: nil,
            goal: .hypertrophy, units: .imperial, history: history
        )
        #expect(hypertrophy?.reps == 20)
    }

    @Test func nominalRangesSitInsideAllowedRanges() {
        for goal in Settings.Goal.allCases {
            let nominal = RecommendedLiftGuardrails.nominalRepRange(for: goal)
            let allowed = RecommendedLiftGuardrails.allowedRepRange(for: goal)
            #expect(allowed.lowerBound <= nominal.lowerBound)
            #expect(allowed.upperBound >= nominal.upperBound)
        }
    }

    // MARK: - Guardrails: weight

    @Test func weightIsRoundedToALoadableIncrement() {
        #expect(RecommendedLiftGuardrails.rounded(202, units: .imperial) == 200)
        #expect(RecommendedLiftGuardrails.rounded(203, units: .imperial) == 205)
        #expect(RecommendedLiftGuardrails.rounded(101, units: .metric) == 100)
        #expect(RecommendedLiftGuardrails.rounded(101.5, units: .metric) == 102.5)
    }

    @Test func weightIsCappedAtTheMaximumTheAppSupports() {
        let capped = RecommendedLiftGuardrails.rounded(10_000, units: .imperial)
        #expect(capped == Double(Settings.Units.imperial.maxWeight))
    }

    @Test func implausiblyHeavyRecommendationsAreClampedToRecentHistory() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 3)])]
        let clamped = RecommendedLiftGuardrails.sanitizeWeight(
            500, units: .imperial, history: history
        )
        // 15% above the heaviest recent weight, snapped to a 5 lb increment.
        #expect(clamped == 230)
    }

    @Test func implausiblyLightRecommendationsAreClampedToRecentHistory() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 3)])]
        let clamped = RecommendedLiftGuardrails.sanitizeWeight(
            60, units: .imperial, history: history
        )
        // 30% below the heaviest recent weight.
        #expect(clamped == 140)
    }

    @Test func plausibleWeightsPassThroughRounded() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 3)])]
        #expect(
            RecommendedLiftGuardrails.sanitizeWeight(207, units: .imperial, history: history) == 205
        )
        let metric = [day("2025-12-10", [(weight: 100, reps: 8, sets: 3)])]
        #expect(
            RecommendedLiftGuardrails.sanitizeWeight(103, units: .metric, history: metric) == 102.5
        )
    }

    @Test func bodyweightExercisesStayAtBodyweight() {
        let history = [day("2025-12-10", [(weight: 0, reps: 12, sets: 3)])]
        #expect(RecommendedLiftGuardrails.sanitizeWeight(135, units: .imperial, history: history) == 0)
    }

    @Test func weightNeverRoundsAwayToBodyweightWhenTheLifterUsesLoad() {
        // A 2 lb history rounds toward zero; the smallest loadable increment is
        // used instead so the UI does not claim this is a bodyweight movement.
        let history = [day("2025-12-10", [(weight: 2, reps: 12, sets: 3)])]
        let sanitized = RecommendedLiftGuardrails.sanitizeWeight(2, units: .imperial, history: history)
        #expect(sanitized == Double(Settings.Units.imperial.interval))
    }

    // MARK: - Guardrails: rejection

    @Test func nonsenseProposalsAreRejected() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 3)])]
        let cases: [(Double, Int, Int)] = [
            (Double.nan, 8, 3),
            (Double.infinity, 8, 3),
            (-10, 8, 3),
            (200, 0, 3),
            (200, 8, 0),
            (200, -1, 3)
        ]
        for (weight, reps, sets) in cases {
            let result = RecommendedLiftGuardrails.sanitize(
                weight: weight, reps: reps, sets: sets, reason: nil,
                goal: .hypertrophy, units: .imperial, history: history
            )
            #expect(result == nil, "Expected \(weight)/\(reps)/\(sets) to be rejected")
        }
    }

    // MARK: - Guardrails: reason

    @Test func blankReasonsBecomeNil() {
        #expect(RecommendedLiftGuardrails.sanitizeReason(nil) == nil)
        #expect(RecommendedLiftGuardrails.sanitizeReason("   ") == nil)
        #expect(RecommendedLiftGuardrails.sanitizeReason("\n") == nil)
    }

    @Test func reasonsAreTrimmedButOtherwiseKept() {
        #expect(RecommendedLiftGuardrails.sanitizeReason("  Add 5 lb.  ") == "Add 5 lb.")
    }

    @Test func ramblingReasonsAreTruncated() {
        let long = String(repeating: "a", count: 400)
        let sanitized = RecommendedLiftGuardrails.sanitizeReason(long)
        #expect(sanitized?.hasSuffix("…") == true)
        #expect((sanitized?.count ?? 0) < long.count)
    }

    // MARK: - Guardrails: change

    @Test func changeIsDerivedByComparingToTheMostRecentSession() {
        let history = [
            day("2025-12-10", [(weight: 200, reps: 8, sets: 3)]),
            day("2025-12-08", [(weight: 195, reps: 8, sets: 3)])
        ]

        #expect(
            RecommendedLiftGuardrails.change(weight: 205, reps: 8, sets: 3, history: history)
                == .weightIncrease
        )
        #expect(
            RecommendedLiftGuardrails.change(weight: 190, reps: 8, sets: 3, history: history)
                == .weightDecrease
        )
        #expect(
            RecommendedLiftGuardrails.change(weight: 200, reps: 10, sets: 3, history: history)
                == .repIncrease
        )
        #expect(
            RecommendedLiftGuardrails.change(weight: 200, reps: 6, sets: 3, history: history)
                == .repDecrease
        )
        #expect(
            RecommendedLiftGuardrails.change(weight: 200, reps: 8, sets: 4, history: history)
                == .setIncrease
        )
        #expect(
            RecommendedLiftGuardrails.change(weight: 200, reps: 8, sets: 2, history: history)
                == .setDecrease
        )
        #expect(
            RecommendedLiftGuardrails.change(weight: 200, reps: 8, sets: 3, history: history)
                == .maintain
        )
    }

    @Test func floatingPointDriftDoesNotLookLikeADeload() {
        // Imperial loads round-trip through kilograms, so an unchanged 225 lb
        // reads back as 225.00002. That must still be "maintain".
        let history = [day("2025-12-10", [(weight: 225.00002, reps: 8, sets: 3)])]
        #expect(
            RecommendedLiftGuardrails.change(weight: 225, reps: 8, sets: 3, history: history)
                == .maintain
        )
    }

    @Test func changeWithoutHistoryIsMaintain() {
        #expect(
            RecommendedLiftGuardrails.change(weight: 200, reps: 8, sets: 3, history: []) == .maintain
        )
    }

    @Test func sanitizedResponseCarriesTheCloudsChangeVocabulary() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 3)])]
        let response = RecommendedLiftGuardrails.sanitize(
            weight: 205, reps: 8, sets: 3, reason: "Add a plate.",
            goal: .hypertrophy, units: .imperial, history: history
        )
        #expect(response?.change == "weight_increase")
        #expect(response?.reason == "Add a plate.")
    }

    // MARK: - Prompt: instructions

    @Test func instructionsStateTheGoalsRepAndSetRanges() {
        let instructions = RecommendedLiftPrompt.instructions(
            goal: .strength, units: .imperial, preferredLanguage: "en"
        )
        #expect(instructions.contains("strength"))
        #expect(instructions.contains("1 to 6 reps"))
        #expect(instructions.contains("3 to 6 sets"))
        #expect(instructions.contains(Settings.Units.imperial.jsonDescription))
    }

    @Test func instructionsQuoteTheLoadableIncrement() {
        let metric = RecommendedLiftPrompt.instructions(
            goal: .hypertrophy, units: .metric, preferredLanguage: "en"
        )
        #expect(metric.contains("2.5"))

        let imperial = RecommendedLiftPrompt.instructions(
            goal: .hypertrophy, units: .imperial, preferredLanguage: "en"
        )
        #expect(imperial.contains("multiple of 5"))
    }

    @Test func englishSpeakersAreNotAskedForATranslation() {
        #expect(RecommendedLiftPrompt.languageInstruction(for: "en") == nil)
        #expect(RecommendedLiftPrompt.languageInstruction(for: "en-US") == nil)
        #expect(RecommendedLiftPrompt.languageInstruction(for: "  ") == nil)
    }

    @Test func otherLanguagesAreRequestedByName() {
        let instruction = RecommendedLiftPrompt.languageInstruction(for: "fr-FR")
        #expect(instruction?.contains("fr-FR") == true)
    }

    // MARK: - Prompt: history rendering

    @Test func promptNamesTheExerciseAndRendersSessions() {
        let units = Settings.Units.imperial.jsonDescription
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 2)])]
        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: "Romanian Deadlift", history: history, units: .imperial
        )
        #expect(prompt.contains("Romanian Deadlift"))
        #expect(prompt.contains("2025-12-10"))
        #expect(prompt.contains("2 sets x 8 reps @ 200 \(units)"))
        #expect(prompt.contains("most recent"))
    }

    @Test func promptRendersBodyweightSetsWithoutALoad() {
        let history = [day("2025-12-10", [(weight: 0, reps: 12, sets: 3)])]
        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: "Pull Up", history: history, units: .imperial
        )
        #expect(prompt.contains("bodyweight"))
        #expect(prompt.contains("3 sets x 12 reps"))
    }

    @Test func promptTrimsHistoryToFitTheOnDeviceContextWindow() {
        let history = (1...12).map { index in
            day(String(format: "2025-12-%02d", index), [(weight: 200, reps: 8, sets: 3)])
        }.sorted { $0.date > $1.date }

        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: "Squat", history: history, units: .imperial
        )

        #expect(prompt.contains("2025-12-12"))
        #expect(prompt.contains("2025-12-07"))
        #expect(!prompt.contains("2025-12-06"))
    }

    @Test func promptTrimsWarmupNoiseWithinASession() {
        let entries = (1...8).map { index in
            (weight: Double(100 + index * 10), reps: 8, sets: 1)
        }
        let history = [day("2025-12-10", entries.sorted { $0.weight > $1.weight })]

        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: "Bench Press", history: history, units: .imperial
        )

        // Heaviest five survive; the lightest warmups are dropped.
        let units = Settings.Units.imperial.jsonDescription
        #expect(prompt.contains("180 \(units)"))
        #expect(prompt.contains("140 \(units)"))
        #expect(!prompt.contains("130 \(units)"))
    }

    @Test func promptHidesFloatingPointDriftFromTheModel() {
        let units = Settings.Units.imperial.jsonDescription
        let history = [day("2025-12-10", [(weight: 225.00002, reps: 8, sets: 3)])]
        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: "Squat", history: history, units: .imperial
        )
        #expect(prompt.contains("225 \(units)"))
        #expect(!prompt.contains("225.0"))
    }

    @Test func promptKeepsHalfKiloIncrements() {
        let units = Settings.Units.metric.jsonDescription
        let history = [day("2025-12-10", [(weight: 102.5, reps: 8, sets: 3)])]
        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: "Squat", history: history, units: .metric
        )
        #expect(prompt.contains("102.5 \(units)"))
    }

    @Test func promptSurvivesAnUnnamedExercise() {
        let history = [day("2025-12-10", [(weight: 200, reps: 8, sets: 2)])]
        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: nil, history: history, units: .imperial
        )
        #expect(prompt.contains("Exercise:"))
    }
}
