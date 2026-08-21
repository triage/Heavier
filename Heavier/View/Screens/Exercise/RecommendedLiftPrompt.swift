//
//  RecommendedLiftPrompt.swift
//  Heavier
//
//  Created by Eric Schulte on 8/21/26.
//

import Foundation

/// Builds the instructions and prompt handed to Apple's on-device foundation
/// model when recommending a daily goal.
///
/// Kept separate from the model call so the wording can be unit tested without a
/// device that supports Apple Intelligence. The guidance mirrors the
/// `exercise_goal` cloud function, but is deliberately terser: the on-device
/// model has a small context window and follows short, concrete rules far better
/// than long prose.
enum RecommendedLiftPrompt {

    private enum Constants {
        /// Training days included in the prompt. Progressive overload only needs
        /// the recent trend, and the on-device context window is small enough
        /// that a long history crowds out the instructions.
        static let maximumSessionsInPrompt = 6

        /// Weight/rep combinations shown per session. Beyond this a session is
        /// mostly warmup noise, which the model should be ignoring anyway.
        static let maximumEntriesPerSession = 5

        /// Above this a weight is corrupt rather than heavy. Formatting bails
        /// out rather than trapping on an out-of-range `Int` conversion.
        static let formattingUpperBound = 1_000_000.0
    }

    // MARK: - Instructions

    /// The static half of the prompt: who the model is and what the rules are.
    /// Depends only on the user's settings, so a session built from it can be
    /// reused across exercises.
    static func instructions(
        goal: Settings.Goal,
        units: Settings.Units,
        preferredLanguage: String
    ) -> String {
        let reps = RecommendedLiftGuardrails.nominalRepRange(for: goal)
        let sets = RecommendedLiftGuardrails.allowedSetRange(for: goal)
        let unitsLabel = units.jsonDescription

        var lines: [String] = [
            "You are a strength coach. You read a lifter's recent history for one exercise "
                + "and recommend the sets, reps, and weight they should do today.",
            "",
            "The lifter's goal is \(goal.jsonDescription).",
            "- Recommend \(reps.lowerBound) to \(reps.upperBound) reps per set.",
            "- Recommend \(sets.lowerBound) to \(sets.upperBound) sets. Never more than \(sets.upperBound).",
            "- Weight is in \(unitsLabel) and must be a multiple of \(formatted(Double(units.interval))).",
            "",
            "Rules:",
            "- Apply progressive overload: add a little weight, or add reps at the same weight.",
            "- When you add weight, do not also add reps.",
            "- Stay close to the last session. Never jump more than one increment of "
                + "\(formatted(Double(units.interval))) \(unitsLabel) above the heaviest weight in the history.",
            "- If the lifter's reps dropped across sets last time, they failed the weight: "
                + "repeat the same weight and aim for even sets.",
            "- Ignore light warmup sets. Base the recommendation on the working sets.",
            "- Isolation, cable, and calf work can use reps above the range above.",
            "- A weight of 0 means bodyweight. If the history is all bodyweight, recommend 0.",
            "",
            "Write `reason` as one short sentence explaining the change, addressed to the lifter."
        ]

        if let languageInstruction = languageInstruction(for: preferredLanguage) {
            lines.append(languageInstruction)
        }

        return lines.joined(separator: "\n")
    }

    /// The cloud function keeps the language instruction out of its cached
    /// prefix; on-device there is no cache to protect, but the same rule applies
    /// — only ask for a translation when one is actually needed.
    static func languageInstruction(for preferredLanguage: String) -> String? {
        let language = preferredLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !language.isEmpty else { return nil }
        guard !language.lowercased().hasPrefix("en") else { return nil }
        return "Write `reason` in \(language), not English."
    }

    // MARK: - Prompt

    /// The dynamic half of the prompt: this exercise's recent history.
    ///
    /// Rendered as compact lines rather than JSON. The on-device model parses
    /// short natural-language rows more reliably than nested JSON, and it costs
    /// a fraction of the tokens.
    static func prompt(
        exerciseName: String?,
        history: [RecommendedLiftHistoryDay],
        units: Settings.Units
    ) -> String {
        let name = exerciseName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading: String
        if let name, !name.isEmpty {
            heading = "Exercise: \(name)"
        } else {
            heading = "Exercise: unnamed"
        }

        let sessions = history.prefix(Constants.maximumSessionsInPrompt)
        let rendered = sessions.enumerated().map { index, day in
            let label = index == 0 ? "\(day.date) (most recent)" : day.date
            return "\(label): \(describe(day: day, units: units))"
        }

        return ([heading, "", "Recent sessions, newest first:"] + rendered + [
            "",
            "Recommend today's sets, reps, and weight."
        ]).joined(separator: "\n")
    }

    private static func describe(day: RecommendedLiftHistoryDay, units: Settings.Units) -> String {
        let entries = day.entries.prefix(Constants.maximumEntriesPerSession)
        guard !entries.isEmpty else {
            return "no sets recorded"
        }
        return entries.map { describe(entry: $0, units: units) }.joined(separator: ", ")
    }

    private static func describe(entry: RecommendedLiftHistoryEntry, units: Settings.Units) -> String {
        let load = entry.weight > 0
            ? "\(formatted(entry.weight)) \(units.jsonDescription)"
            : "bodyweight"
        let sets = entry.sets == 1 ? "1 set" : "\(entry.sets) sets"
        return "\(sets) x \(entry.reps) reps @ \(load)"
    }

    /// Weights are stored in kilograms and converted on the way out, so an
    /// imperial 225 lb round-trips as 225.00002. Round to a single decimal and
    /// drop it when it adds nothing, so the model sees "225 lb" and "2.5 kg"
    /// rather than "225.00002 lb".
    private static func formatted(_ value: Double) -> String {
        guard value.isFinite, abs(value) < Constants.formattingUpperBound else {
            return "0"
        }
        let oneDecimal = (value * 10).rounded() / 10
        if oneDecimal == oneDecimal.rounded() {
            return String(Int(oneDecimal))
        }
        return String(format: "%.1f", oneDecimal)
    }
}
