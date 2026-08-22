//
//  RecommendedLiftSourceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-22.
//

import Testing
import Foundation
@testable import Heavier

/// Puts the two recommenders behind `RecommendedLiftService` side by side.
///
/// Both are reached through the same entry point —
/// `RecommendedLiftService.request(.cloud, …)` and `request(.onDevice, …)` —
/// so one test run asks the cloud function and Apple's on-device model the same
/// questions and prints the answers next to each other. Scenarios come from
/// `Fixtures/exercise_goal_scenarios.json`, bundled with this target.
///
/// The comparison is opt-in, since it makes real network calls and real model
/// calls:
///
///     RUN_RECOMMENDATION_COMPARISON=1 xcodebuild test -scheme Heavier \
///         -only-testing:HeavierTests/RecommendedLiftSourceTests
///
/// Everything else in this file — corpus structure, the expectation checks —
/// runs on every test invocation, offline and free.
struct RecommendedLiftSourceTests {

    // MARK: - Corpus

    @Test func corpusLoadsWithScenarios() throws {
        let corpus = try ScenarioCorpus.load()
        #expect(corpus.version > 0)
        #expect(!corpus.scenarios.isEmpty)
    }

    @Test func scenarioIdsAreUnique() throws {
        let ids = try ScenarioCorpus.load().scenarios.map { $0.id }
        #expect(ids.count == Set(ids).count, "Duplicate scenario ids: \(ids)")
    }

    @Test func everyScenarioMapsToASupportedGoalAndUnits() throws {
        for scenario in try ScenarioCorpus.load().scenarios {
            #expect(scenario.settingsGoal != nil, "\(scenario.id) has goal \(scenario.goal)")
            #expect(scenario.settingsUnits != nil, "\(scenario.id) has units \(scenario.units)")
        }
    }

    @Test func sessionTotalsMatchTheirEntries() throws {
        for scenario in try ScenarioCorpus.load().scenarios {
            for session in scenario.lifts {
                let summed = session.lifts.reduce(0) { $0 + $1.sets }
                #expect(
                    session.totalSets == summed,
                    "\(scenario.id) \(session.date): total_sets \(session.totalSets) != \(summed)"
                )
            }
        }
    }

    @Test func sessionsAreNewestFirst() throws {
        for scenario in try ScenarioCorpus.load().scenarios {
            let dates = scenario.lifts.map { $0.date }
            #expect(dates == dates.sorted(by: >), "\(scenario.id) sessions out of order: \(dates)")
        }
    }

    @Test func entriesWithinASessionAreHeaviestFirst() throws {
        // Matches the ordering `RecommendedLiftService.history(from:)` produces,
        // so the top set of a session is the first entry on both sides.
        for scenario in try ScenarioCorpus.load().scenarios {
            for session in scenario.lifts {
                let weights = session.lifts.map { $0.weight }
                #expect(
                    weights == weights.sorted(by: >),
                    "\(scenario.id) \(session.date) entries out of order: \(weights)"
                )
            }
        }
    }

    @Test func expectationBoundsAreCoherent() throws {
        for scenario in try ScenarioCorpus.load().scenarios {
            for (name, bounds) in scenario.expect.allBounds {
                guard let low = bounds.min, let high = bounds.max else { continue }
                #expect(low <= high, "\(scenario.id) \(name): min \(low) > max \(high)")
            }
        }
    }

    @Test func setExpectationsRespectTheGoalsCeiling() throws {
        // A scenario must not expect more sets than either recommender is
        // allowed to give — the cloud prompt says "never more than", and the
        // on-device guardrails clamp to the same numbers.
        for scenario in try ScenarioCorpus.load().scenarios {
            guard let goal = scenario.settingsGoal, let sets = scenario.expect.sets?.max else {
                continue
            }
            let ceiling = RecommendedLiftGuardrails.allowedSetRange(for: goal).upperBound
            #expect(
                Int(sets) <= ceiling,
                "\(scenario.id) allows \(Int(sets)) sets, but \(scenario.goal) caps at \(ceiling)"
            )
        }
    }

    @Test func scenarioHistoryRoundTripsThroughTheCloudPayload() throws {
        // The corpus is written in the wire shape the app sends to
        // `exercise_goal`. Rebuilding that payload from the decoded history has
        // to reproduce it exactly, or the two sources are not being asked the
        // same question.
        for scenario in try ScenarioCorpus.load().scenarios {
            let payload = RecommendedLiftService.payload(from: scenario.history)

            #expect(payload.count == scenario.lifts.count, "\(scenario.id) session count")

            for (rebuilt, original) in zip(payload, scenario.lifts) {
                #expect(rebuilt["date"] as? String == original.date, "\(scenario.id) date")
                #expect(
                    rebuilt["total_sets"] as? Int == original.totalSets,
                    "\(scenario.id) \(original.date) total_sets"
                )

                let entries = rebuilt["lifts"] as? [[String: Any]] ?? []
                #expect(entries.count == original.lifts.count, "\(scenario.id) \(original.date)")

                for (rebuiltEntry, originalEntry) in zip(entries, original.lifts) {
                    #expect(rebuiltEntry["weight"] as? Double == originalEntry.weight)
                    #expect(rebuiltEntry["reps"] as? Int == originalEntry.reps)
                    #expect(rebuiltEntry["sets"] as? Int == originalEntry.sets)
                }
            }
        }
    }

    @Test func scenarioTopEntryIsTheHeaviestSetOfTheSession() throws {
        for scenario in try ScenarioCorpus.load().scenarios {
            for day in scenario.history {
                #expect(
                    day.topEntry?.weight == day.entries.map { $0.weight }.max(),
                    "\(scenario.id) \(day.date)"
                )
            }
        }
    }

    // MARK: - Expectation checks

    @Test func expectationsAcceptAnInBoundsAnswer() {
        let expectation = ScenarioExpectation(
            weight: .init(min: 135, max: 155),
            reps: .init(min: 6, max: 12),
            sets: .init(min: 3, max: 5),
            changeIn: nil
        )
        let response = RecommendedLiftResponse(
            weight: 140, reps: 10, sets: 3, change: "weight_increase", reason: "Add 5 lb."
        )
        #expect(expectation.violations(for: response).isEmpty)
    }

    @Test func expectationsFlagEveryOutOfBoundsField() {
        let expectation = ScenarioExpectation(
            weight: .init(min: 135, max: 155),
            reps: .init(min: 6, max: 12),
            sets: .init(min: 3, max: 5),
            changeIn: nil
        )
        let response = RecommendedLiftResponse(
            weight: 400, reps: 2, sets: 9, change: nil, reason: "Go heavy."
        )
        let violations = expectation.violations(for: response)
        #expect(violations.count == 3)
        #expect(violations.contains(where: { $0.hasPrefix("weight") }))
        #expect(violations.contains(where: { $0.hasPrefix("reps") }))
        #expect(violations.contains(where: { $0.hasPrefix("sets") }))
    }

    @Test func expectationsFlagAMissingReason() {
        let expectation = ScenarioExpectation(weight: nil, reps: nil, sets: nil, changeIn: nil)
        let blank = RecommendedLiftResponse(
            weight: 100, reps: 8, sets: 3, change: nil, reason: "   "
        )
        #expect(expectation.violations(for: blank) == ["reason missing or empty"])

        let missing = RecommendedLiftResponse(
            weight: 100, reps: 8, sets: 3, change: nil, reason: nil
        )
        #expect(expectation.violations(for: missing) == ["reason missing or empty"])
    }

    @Test func expectationsFlagChangeOutsideTheAllowedSet() {
        let expectation = ScenarioExpectation(
            weight: nil, reps: nil, sets: nil, changeIn: ["maintain", "weight_increase"]
        )
        let response = RecommendedLiftResponse(
            weight: 100, reps: 8, sets: 3, change: "weight_decrease", reason: "ok"
        )
        #expect(
            expectation.violations(for: response)
                == ["change 'weight_decrease' not in ['maintain', 'weight_increase']"]
        )
    }

    // MARK: - Routing

    @Test func requestRoutesOnDeviceThroughTheInjectedGenerator() async throws {
        let stub = StubGenerator(
            response: RecommendedLiftResponse(
                weight: 140, reps: 10, sets: 3, change: "weight_increase", reason: "Stubbed."
            )
        )
        let corpus = try ScenarioCorpus.load()
        let scenario = try #require(corpus.scenarios.first)

        let response = try await RecommendedLiftService.request(
            .onDevice,
            exerciseName: scenario.exercise,
            lifts: scenario.history,
            goal: .hypertrophy,
            units: .imperial,
            preferredLanguage: "en",
            onDeviceGenerator: stub
        )

        let receivedExerciseName = await stub.receivedExerciseName
        let callCount = await stub.callCount

        #expect(response.reason == "Stubbed.")
        #expect(receivedExerciseName == scenario.exercise)
        #expect(callCount == 1)
    }

    @Test func requestPropagatesAnOnDeviceFailure() async throws {
        let stub = StubGenerator(error: OnDeviceRecommendationError.unusableOutput)
        let corpus = try ScenarioCorpus.load()
        let scenario = try #require(corpus.scenarios.first)

        await #expect(throws: OnDeviceRecommendationError.unusableOutput) {
            try await RecommendedLiftService.request(
                .onDevice,
                exerciseName: scenario.exercise,
                lifts: scenario.history,
                goal: .hypertrophy,
                units: .imperial,
                preferredLanguage: "en",
                onDeviceGenerator: stub
            )
        }
    }

    // MARK: - The comparison

    @Test(
        .enabled(if: SourceComparison.isEnabled),
        .timeLimit(.minutes(20))
    )
    func sourcesAgreeAcrossTheScenarioCorpus() async throws {
        let corpus = try ScenarioCorpus.load()
        let sources = SourceComparison.availableSources()

        try #require(
            !sources.isEmpty,
            "No recommender is reachable: Apple Intelligence is off and FirebaseFunctions is absent"
        )
        if sources.count == 1 {
            print("""
                Only \(sources[0].rawValue) is reachable on this machine — the run will check its \
                answers but there is nothing to compare them against.
                """)
        }

        var outcomes: [ScenarioOutcome] = []

        for scenario in corpus.scenarios {
            guard let goal = scenario.settingsGoal, let units = scenario.settingsUnits else {
                Issue.record("\(scenario.id): unsupported goal/units")
                continue
            }

            var outcome = ScenarioOutcome(scenario: scenario)

            for source in sources {
                do {
                    let response = try await RecommendedLiftService.request(
                        source,
                        exerciseName: scenario.exercise,
                        lifts: scenario.history,
                        goal: goal,
                        units: units,
                        preferredLanguage: "en"
                    )
                    let violations = scenario.expect.violations(for: response)
                    outcome.responses[source] = response
                    outcome.violations[source] = violations

                    #expect(
                        violations.isEmpty,
                        """
                        \(source.rawValue) — \(scenario.id) (\(scenario.intent))
                          got: \(response.sets)x\(response.reps) @ \(response.weight) \
                        \(scenario.units) (\(response.change ?? "-"))
                          violations: \(violations)
                        """
                    )
                } catch {
                    outcome.failures[source] = "\(error)"
                    Issue.record("\(source.rawValue) — \(scenario.id) failed: \(error)")
                }
            }

            outcomes.append(outcome)
        }

        print(ComparisonTable.render(outcomes, sources: sources))
    }
}

// MARK: - Opt-in

/// Gate for the run that makes real calls.
enum SourceComparison {
    /// Set to any value to opt in.
    static let optInKey = "RUN_RECOMMENDATION_COMPARISON"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment[optInKey] != nil
    }

    /// The recommenders this machine can actually reach. On-device needs Apple
    /// Intelligence; a machine without it still gets a useful cloud-only run.
    static func availableSources() -> [RecommendedLiftService.Source] {
        RecommendedLiftService.Source.allCases.filter { source in
            switch source {
            case .onDevice:
                return OnDeviceRecommendedLiftGenerator().isAvailable
            case .cloud:
                #if canImport(FirebaseFunctions)
                return true
                #else
                return false
                #endif
            }
        }
    }
}

// MARK: - Stub generator

/// Stands in for the on-device model so the routing tests need neither Apple
/// Intelligence nor a network.
actor StubGenerator: RecommendedLiftGenerating {
    private let response: RecommendedLiftResponse?
    private let error: Error?
    private(set) var callCount = 0
    private(set) var receivedExerciseName: String?

    nonisolated var isAvailable: Bool { true }

    init(response: RecommendedLiftResponse) {
        self.response = response
        self.error = nil
    }

    init(error: Error) {
        self.response = nil
        self.error = error
    }

    func recommendation(for input: RecommendedLiftInput) async throws -> RecommendedLiftResponse {
        callCount += 1
        receivedExerciseName = input.exerciseName
        if let error { throw error }
        guard let response else { throw OnDeviceRecommendationError.unusableOutput }
        return response
    }
}

// MARK: - Results

struct ScenarioOutcome {
    let scenario: Scenario
    var responses: [RecommendedLiftService.Source: RecommendedLiftResponse] = [:]
    var violations: [RecommendedLiftService.Source: [String]] = [:]
    var failures: [RecommendedLiftService.Source: String] = [:]
}

/// Renders the side-by-side view the comparison exists to produce. Printed by
/// the test rather than written to a file — the point is to read it in the log
/// next to the assertions it came from.
enum ComparisonTable {

    private enum Constants {
        /// A weight difference at or below one plate is the two models landing
        /// on adjacent notches of the same answer, not a disagreement.
        static let increment: [String: Double] = ["lb": 5.0, "kg": 2.5]
        static let scenarioColumnWidth = 38
        static let answerColumnWidth = 20
    }

    /// Two answers to the same scenario, from the two sources being compared.
    private struct Pair {
        let left: RecommendedLiftResponse
        let right: RecommendedLiftResponse
        let units: String

        /// True when the two land within one plate of each other — adjacent
        /// notches of the same answer rather than a disagreement.
        var weightsAgree: Bool {
            abs(right.weight - left.weight) <= (Constants.increment[units] ?? 5.0)
        }
    }

    static func render(
        _ outcomes: [ScenarioOutcome],
        sources: [RecommendedLiftService.Source]
    ) -> String {
        var lines: [String] = ["", "Daily goal recommendations by source:", ""]

        var header = pad("scenario", Constants.scenarioColumnWidth)
        for source in sources {
            header += pad(source.rawValue, Constants.answerColumnWidth)
        }
        header += "notes"
        lines.append(header)
        lines.append(String(repeating: "-", count: header.count))

        for outcome in outcomes {
            var row = pad(outcome.scenario.id, Constants.scenarioColumnWidth)
            for source in sources {
                row += pad(describe(outcome, source: source), Constants.answerColumnWidth)
            }
            row += notes(for: outcome, sources: sources).joined(separator: "; ")
            lines.append(row)
        }

        lines.append("")
        lines.append(contentsOf: summary(outcomes, sources: sources))
        return lines.joined(separator: "\n")
    }

    private static func describe(
        _ outcome: ScenarioOutcome,
        source: RecommendedLiftService.Source
    ) -> String {
        if outcome.failures[source] != nil { return "ERROR" }
        guard let response = outcome.responses[source] else { return "-" }
        return "\(response.sets)x\(response.reps) @ \(number(response.weight))"
    }

    private static func notes(
        for outcome: ScenarioOutcome,
        sources: [RecommendedLiftService.Source]
    ) -> [String] {
        var notes: [String] = []

        for source in sources {
            if let failure = outcome.failures[source] {
                notes.append("\(source.rawValue) errored: \(failure)")
            }
            if let violations = outcome.violations[source], !violations.isEmpty {
                notes.append("\(source.rawValue): \(violations.joined(separator: "; "))")
            }
        }

        if sources.count == 2,
           let first = outcome.responses[sources[0]],
           let second = outcome.responses[sources[1]] {
            let drift = abs(second.weight - first.weight)
            let increment = Constants.increment[outcome.scenario.units] ?? 5.0
            if drift > increment {
                notes.append("weight differs by \(number(drift)) \(outcome.scenario.units)")
            }
            if first.reps != second.reps { notes.append("reps differ") }
            if first.sets != second.sets { notes.append("sets differ") }
        }

        return notes
    }

    private static func summary(
        _ outcomes: [ScenarioOutcome],
        sources: [RecommendedLiftService.Source]
    ) -> [String] {
        var lines: [String] = []

        for source in sources {
            let answered = outcomes.filter { $0.responses[source] != nil }.count
            let clean = outcomes.filter {
                $0.responses[source] != nil && ($0.violations[source] ?? []).isEmpty
            }.count
            lines.append(
                "\(source.rawValue): answered \(answered)/\(outcomes.count), "
                    + "in bounds \(clean)/\(outcomes.count)"
            )
        }

        guard sources.count == 2 else { return lines }

        let pairs = outcomes.compactMap { outcome -> Pair? in
            guard let left = outcome.responses[sources[0]],
                  let right = outcome.responses[sources[1]] else { return nil }
            return Pair(left: left, right: right, units: outcome.scenario.units)
        }

        guard !pairs.isEmpty else {
            lines.append("No scenario produced an answer from both sources.")
            return lines
        }

        let withinIncrement = pairs.filter { $0.weightsAgree }.count
        let sameReps = pairs.filter { $0.left.reps == $0.right.reps }.count
        let sameSets = pairs.filter { $0.left.sets == $0.right.sets }.count
        let sameChange = pairs.filter { $0.left.change == $0.right.change }.count

        lines.append("Compared \(pairs.count) scenario(s) answered by both:")
        lines.append("  weight within one increment : \(withinIncrement)/\(pairs.count)")
        lines.append("  identical reps              : \(sameReps)/\(pairs.count)")
        lines.append("  identical sets              : \(sameSets)/\(pairs.count)")
        lines.append("  identical change label      : \(sameChange)/\(pairs.count)")
        return lines
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width
            ? text + " "
            : text + String(repeating: " ", count: width - text.count)
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
