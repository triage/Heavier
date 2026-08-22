//
//  ScenarioCorpus.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-22.
//

import Foundation
@testable import Heavier

/// Decodes `Fixtures/exercise_goal_scenarios.json`, the corpus of lift
/// histories `RecommendedLiftSourceTests` puts to both recommenders.
///
/// The fixture is a build resource of this target. Its `lifts` are written in
/// exactly the wire shape the app sends to the `exercise_goal` cloud function,
/// which is also what `RecommendedLiftService.payload(from:)` produces — so the
/// same file can be handed to the cloud verbatim and decoded into
/// `RecommendedLiftHistoryDay` values for the on-device prompt.
struct ScenarioCorpus: Decodable {
    let version: Int
    let scenarios: [Scenario]

    enum LoadError: Error, CustomStringConvertible {
        case notFound(bundlePath: String)

        var description: String {
            switch self {
            case .notFound(let bundlePath):
                return """
                    exercise_goal_scenarios.json is not in the test bundle at \(bundlePath). \
                    It should be a member of the HeavierTests Resources build phase.
                    """
            }
        }
    }

    static func load() throws -> ScenarioCorpus {
        let bundle = Bundle(for: ScenarioCorpusBundleToken.self)
        guard let url = bundle.url(forResource: "exercise_goal_scenarios", withExtension: "json") else {
            throw LoadError.notFound(bundlePath: bundle.bundlePath)
        }
        return try JSONDecoder().decode(ScenarioCorpus.self, from: Data(contentsOf: url))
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
    /// Why the scenario exists. Printed on failure so a red test says what it
    /// was actually testing.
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

    /// The corpus in the shape `RecommendedLiftService.request(_:…)` consumes.
    /// Entries are re-sorted heaviest-first so `topEntry` holds even if a
    /// scenario is hand-edited out of order.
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
}

/// The bounds a scenario declares.
///
/// Bounds are deliberately generous: they exist to catch an answer that is
/// *wrong* — a warmup weight, eight sets, a deload mid-progression — not to pin
/// a number. Both recommenders are allowed to disagree inside them, and that
/// disagreement is what the comparison table reports.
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

    /// Named bounds, for checks that apply to all of them.
    var allBounds: [(String, Bounds)] {
        [("weight", weight), ("reps", reps), ("sets", sets)]
            .compactMap { name, bounds in bounds.map { (name, $0) } }
    }

    /// Grade one recommendation. An empty result means it sits inside every
    /// bound the scenario declares.
    func violations(for response: RecommendedLiftResponse) -> [String] {
        var violations: [String] = []

        violations += check(response.weight, against: weight, named: "weight")
        violations += check(Double(response.reps), against: reps, named: "reps")
        violations += check(Double(response.sets), against: sets, named: "sets")

        if let changeIn, !changeIn.contains(response.change ?? "") {
            let allowed = changeIn.map { "'\($0)'" }.joined(separator: ", ")
            let change = response.change.map { "'\($0)'" } ?? "none"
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

    private func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
