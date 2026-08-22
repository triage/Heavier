//
//  OnDeviceRecommendedLiftIntegrationTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-22.
//

import Testing
import Foundation
@testable import Heavier

/// Runs the shared scenario corpus through Apple's on-device model.
///
/// The corpus at `Fixtures/exercise_goal_scenarios.json` is the same file the
/// Python integration tests feed to the `exercise_goal` cloud function, and the
/// expectation checks here mirror `scenario_corpus.check_expectations`. Both
/// sides emit the same report shape, so the two can be diffed:
///
///     # cloud half, from API/functions
///     ANTHROPIC_API_KEY=sk-... EXERCISE_GOAL_REPORT=/tmp/cloud.json \
///         pytest -m integration tests/test_exercise_goal_integration.py
///
///     # on-device half — needs a device or simulator with Apple Intelligence on
///     RUN_ONDEVICE_INTEGRATION=1 EXERCISE_GOAL_REPORT=/tmp/on-device.json \
///         xcodebuild test -scheme Heavier -only-testing:HeavierTests/OnDeviceRecommendedLiftIntegrationTests
///
///     python scripts/compare_recommended_lift.py /tmp/cloud.json /tmp/on-device.json
///
/// The model run is opt-in: without `RUN_ONDEVICE_INTEGRATION` the inference
/// test is skipped so ordinary test runs stay fast and work on any machine. The
/// corpus and mapping tests always run, so a broken fixture is caught early.
struct OnDeviceRecommendedLiftIntegrationTests {

    // MARK: - Corpus

    @Test func corpusLoadsWithScenarios() throws {
        let corpus = try ScenarioCorpus.load()
        #expect(corpus.version > 0)
        #expect(!corpus.scenarios.isEmpty)
    }

    @Test func everyScenarioMapsToASupportedGoalAndUnits() throws {
        for scenario in try ScenarioCorpus.load().scenarios {
            #expect(scenario.settingsGoal != nil, "\(scenario.id) has goal \(scenario.goal)")
            #expect(scenario.settingsUnits != nil, "\(scenario.id) has units \(scenario.units)")
        }
    }

    @Test func scenarioHistoryRoundTripsThroughTheCloudPayload() throws {
        // The corpus is written in the wire shape the app sends to
        // `exercise_goal`. Rebuilding that payload from the decoded history has
        // to reproduce it exactly, or the two sides are not being asked the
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
            for dayHistory in scenario.history {
                let heaviest = dayHistory.entries.map { $0.weight }.max()
                #expect(dayHistory.topEntry?.weight == heaviest, "\(scenario.id) \(dayHistory.date)")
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

    // MARK: - The model run

    @Test(
        .enabled(if: OnDeviceIntegration.isEnabled),
        .timeLimit(.minutes(10))
    )
    func onDeviceRecommendationsMatchScenarioExpectations() async throws {
        let corpus = try ScenarioCorpus.load()
        let generator = OnDeviceRecommendedLiftGenerator()
        var rows: [[String: Any]] = []

        for scenario in corpus.scenarios {
            guard let goal = scenario.settingsGoal, let units = scenario.settingsUnits else {
                Issue.record("\(scenario.id): unsupported goal/units")
                continue
            }

            let input = RecommendedLiftInput(
                exerciseName: scenario.exercise,
                history: scenario.history,
                goal: goal,
                units: units,
                preferredLanguage: "en"
            )

            do {
                let response = try await generator.recommendation(for: input)
                let violations = scenario.expect.violations(for: response)
                rows.append(scenario.reportRow(response: response, violations: violations))

                #expect(
                    violations.isEmpty,
                    """
                    \(scenario.id) (\(scenario.intent))
                      got: \(response.sets)x\(response.reps) @ \(response.weight) \(scenario.units) \
                    (\(response.change ?? "-"))
                      violations: \(violations)
                    """
                )
            } catch {
                rows.append(scenario.reportRow(response: nil, error: "\(error)"))
                Issue.record("\(scenario.id) failed: \(error)")
            }
        }

        let path = try ScenarioReport.write(rows: rows, corpusVersion: corpus.version)
        print("Wrote on-device report (\(rows.count) scenarios) to \(path)")
    }
}

// MARK: - Opt-in

/// Gate for the model run. Both conditions have to hold: the developer asked
/// for it, and this machine can actually serve an on-device request.
enum OnDeviceIntegration {
    /// Set to any value to opt in to the on-device model run.
    static let optInKey = "RUN_ONDEVICE_INTEGRATION"
    /// Where to write the report. Defaults to a file in the temporary directory.
    static let reportPathKey = "EXERCISE_GOAL_REPORT"
    /// Overrides the bundled corpus, so a checkout's fixture can be used directly.
    static let corpusPathKey = "EXERCISE_GOAL_SCENARIOS"

    static var isEnabled: Bool {
        guard ProcessInfo.processInfo.environment[optInKey] != nil else { return false }
        return OnDeviceRecommendedLiftGenerator().isAvailable
    }
}

// MARK: - Corpus decoding

struct ScenarioCorpus: Decodable {
    let version: Int
    let scenarios: [Scenario]

    enum LoadError: Error, CustomStringConvertible {
        case notFound(searched: [String])

        var description: String {
            switch self {
            case .notFound(let searched):
                return "exercise_goal_scenarios.json not found. Looked in: \(searched.joined(separator: ", "))"
            }
        }
    }

    /// Reads the corpus from `EXERCISE_GOAL_SCENARIOS` if set, otherwise from
    /// the test bundle, where the fixture is included as a resource.
    static func load() throws -> ScenarioCorpus {
        var searched: [String] = []

        if let override = ProcessInfo.processInfo.environment[OnDeviceIntegration.corpusPathKey] {
            searched.append(override)
            if FileManager.default.fileExists(atPath: override) {
                return try decode(Data(contentsOf: URL(fileURLWithPath: override)))
            }
        }

        let bundle = Bundle(for: ScenarioCorpusBundleToken.self)
        searched.append("\(bundle.bundlePath)/exercise_goal_scenarios.json")
        guard let url = bundle.url(forResource: "exercise_goal_scenarios", withExtension: "json") else {
            throw LoadError.notFound(searched: searched)
        }
        return try decode(Data(contentsOf: url))
    }

    private static func decode(_ data: Data) throws -> ScenarioCorpus {
        try JSONDecoder().decode(ScenarioCorpus.self, from: data)
    }
}

/// Anchors `Bundle(for:)` on the test bundle. Swift Testing suites are structs,
/// so there is no test class to point at.
private final class ScenarioCorpusBundleToken {}

struct Scenario: Decodable, Sendable {
    let id: String
    let exercise: String
    let goal: String
    let units: String
    let intent: String
    let lifts: [Session]
    let expect: ScenarioExpectation

    struct Session: Decodable, Sendable {
        let date: String
        let totalSets: Int
        let lifts: [Entry]

        enum CodingKeys: String, CodingKey {
            case date
            case lifts
            case totalSets = "total_sets"
        }
    }

    struct Entry: Decodable, Sendable {
        let weight: Double
        let reps: Int
        let sets: Int
    }

    var settingsGoal: Settings.Goal? {
        switch goal {
        case "hypertrophy": return .hypertrophy
        case "strength": return .strength
        case "endurance": return .endurance
        default: return nil
        }
    }

    var settingsUnits: Settings.Units? {
        switch units {
        case "lb": return .imperial
        case "kg": return .metric
        default: return nil
        }
    }

    /// The corpus in the shape the on-device generator consumes. Entries are
    /// re-sorted heaviest-first so `topEntry` holds even if a scenario is
    /// hand-edited out of order.
    var history: [RecommendedLiftHistoryDay] {
        lifts.map { session in
            RecommendedLiftHistoryDay(
                date: session.date,
                entries: session.lifts
                    .map {
                        RecommendedLiftHistoryEntry(weight: $0.weight, reps: $0.reps, sets: $0.sets)
                    }
                    .sorted { lhs, rhs in
                        if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                        return lhs.reps > rhs.reps
                    }
            )
        }
    }

    func reportRow(
        response: RecommendedLiftResponse?,
        violations: [String] = [],
        error: String? = nil
    ) -> [String: Any] {
        [
            "id": id,
            "exercise": exercise,
            "goal": goal,
            "units": units,
            "weight": Self.json(response?.weight),
            "reps": Self.json(response?.reps),
            "sets": Self.json(response?.sets),
            "change": Self.json(response?.change),
            "reason": Self.json(response?.reason),
            "violations": violations,
            "error": Self.json(error)
        ]
    }

    /// `JSONSerialization` needs `NSNull` where the report has a null.
    private static func json(_ value: Any?) -> Any {
        value ?? NSNull()
    }
}

/// The bounds a scenario declares. Mirrors
/// `scenario_corpus.check_expectations` — including the wording of each
/// violation, so the two reports can be compared line for line.
struct ScenarioExpectation: Decodable, Sendable {
    let weight: Bounds?
    let reps: Bounds?
    let sets: Bounds?
    let changeIn: [String]?

    enum CodingKeys: String, CodingKey {
        case weight
        case reps
        case sets
        case changeIn = "change_in"
    }

    struct Bounds: Decodable, Sendable {
        let min: Double?
        let max: Double?
    }

    func violations(for response: RecommendedLiftResponse) -> [String] {
        var violations: [String] = []

        violations += check(response.weight, against: weight, named: "weight")
        violations += check(Double(response.reps), against: reps, named: "reps")
        violations += check(Double(response.sets), against: sets, named: "sets")

        if let changeIn, !changeIn.contains(response.change ?? "") {
            let allowed = changeIn.map { "'\($0)'" }.joined(separator: ", ")
            let change = response.change.map { "'\($0)'" } ?? "None"
            violations.append("change \(change) not in [\(allowed)]")
        }

        if (response.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
            violations.append("reason missing or empty")
        }

        return violations
    }

    private func check(_ value: Double, against bounds: Bounds?, named name: String) -> [String] {
        guard let bounds else { return [] }
        var violations: [String] = []
        if let low = bounds.min, value < low {
            violations.append("\(name) \(format(value)) below min \(format(low))")
        }
        if let high = bounds.max, value > high {
            violations.append("\(name) \(format(value)) above max \(format(high))")
        }
        return violations
    }

    /// Matches Python's `_fmt`: whole numbers print without a decimal point.
    private func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}

// MARK: - Report

enum ScenarioReport {
    static func write(rows: [[String: Any]], corpusVersion: Int) throws -> String {
        let payload: [String: Any] = [
            "source": "on-device",
            "model": "apple-on-device",
            "corpus_version": corpusVersion,
            "generated_at": ISO8601DateFormatter().string(from: Date()),
            "results": rows
        ]

        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys]
        )
        let path = ProcessInfo.processInfo.environment[OnDeviceIntegration.reportPathKey]
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("on-device-exercise-goal.json").path

        try data.write(to: URL(fileURLWithPath: path))
        return path
    }
}
