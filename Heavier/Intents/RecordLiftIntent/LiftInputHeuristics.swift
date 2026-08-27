//
//  LiftInputHeuristics.swift
//  Heavier
//
//  On-device fallback parsing for Siri lift input.
//

import Foundation

/// Splits a spoken lift description into an exercise name, reps, sets and weight
/// using regular expressions, with no network round trip.
///
/// The cloud function (`lift_resolve_params`) is the primary parser and is far
/// better at garbled speech, written-out numbers and word order. This type is the
/// fallback for when that call fails — offline, timeout, a Firebase error. Without
/// it `RecordLiftIntent` falls back to using the *entire* utterance as the exercise
/// name, which creates exercises named "Close grip cable Row 12 reps at 143 pounds"
/// and loses the numbers entirely.
///
/// It is deliberately conservative: quantities are only recognised when they are
/// explicitly stated next to a keyword ("12 reps", "at 143 pounds"), and words are
/// only removed from the name when they are part of a matched quantity phrase.
struct LiftInputHeuristics {

    private enum Constants {
        /// A number, optionally with a decimal part: "143", "62.5".
        static let number = "\\d+(?:\\.\\d+)?"
        /// Words marking a number as a weight.
        static let weightUnits = "pounds?|lbs?\\.?|kilograms?|kilos?|kgs?"
        /// Words marking a number as a rep count.
        static let repWords = "reps?|repetitions?"
        /// Words marking a number as a set count.
        static let setWords = "sets?"
        /// Words that connect quantities to the exercise and are left stranded
        /// once a quantity phrase is removed.
        static let connectors = "at|of|for|x|by|and|with"
    }

    /// The fields recovered from an utterance. Any of them may be absent.
    struct Parsed: Equatable {
        /// The utterance with every recognised quantity phrase removed, or nil
        /// if nothing was left over.
        let name: String?
        let reps: Int?
        let sets: Int?
        let weight: Double?
    }

    // Quantity patterns, in the order they are stripped from the name. The
    // combined "3 sets of 10" form comes first so that its trailing rep count
    // isn't orphaned by the shorter "3 sets" match.
    private static let setsAndRepsPattern =
        "(\(Constants.number))\\s*(?:\(Constants.setWords))\\s*(?:\(Constants.connectors))?\\s*(\(Constants.number))"
    private static let repsPattern = "(\(Constants.number))\\s*(?:\(Constants.repWords))\\b"
    private static let setsPattern = "(\(Constants.number))\\s*(?:\(Constants.setWords))\\b"
    private static let weightPattern = "(\(Constants.number))\\s*(?:\(Constants.weightUnits))\\b"
    /// A keyword whose number has already been consumed, e.g. the "reps" in
    /// "3 sets of 10 reps" once "3 sets of 10" is gone.
    private static let orphanKeywordPattern =
        "\\b(?:\(Constants.weightUnits)|\(Constants.repWords)|\(Constants.setWords))\\b"
    private static let leadingJunkPattern =
        "^(?:\\s|[,.;:-]|\\b(?:\(Constants.connectors))\\b)+"
    /// Trailing junk includes a bare number: "cable row at 143" (no unit) should
    /// not leave the 143 in the name.
    private static let trailingJunkPattern =
        "(?:\\s|[,.;:-]|\\b(?:\(Constants.connectors))\\b|\(Constants.number))+$"

    /// Parses `input` into whatever fields can be identified with confidence.
    static func parse(_ input: String) -> Parsed {
        let reps = firstNumber(in: input, pattern: repsPattern)
            ?? firstNumber(in: input, pattern: setsAndRepsPattern, captureGroup: 2)
        let sets = firstNumber(in: input, pattern: setsPattern)
        let weight = firstNumber(in: input, pattern: weightPattern)

        var name = input
        for pattern in [setsAndRepsPattern, repsPattern, setsPattern, weightPattern, orphanKeywordPattern] {
            name = replacingMatches(in: name, pattern: pattern, with: " ")
        }
        name = replacingMatches(in: name, pattern: leadingJunkPattern, with: "")
        name = replacingMatches(in: name, pattern: trailingJunkPattern, with: "")
        name = replacingMatches(in: name, pattern: "\\s{2,}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return Parsed(
            name: name.isEmpty ? nil : name,
            reps: reps.map { Int($0) },
            sets: sets.map { Int($0) },
            weight: weight
        )
    }

    // MARK: - Regex helpers

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func firstNumber(
        in input: String,
        pattern: String,
        captureGroup: Int = 1
    ) -> Double? {
        guard let regex = regex(pattern),
              let match = regex.firstMatch(
                in: input,
                range: NSRange(input.startIndex..., in: input)
              ),
              match.numberOfRanges > captureGroup,
              let range = Range(match.range(at: captureGroup), in: input)
        else {
            return nil
        }
        return Double(input[range])
    }

    private static func replacingMatches(
        in input: String,
        pattern: String,
        with replacement: String
    ) -> String {
        guard let regex = regex(pattern) else {
            return input
        }
        return regex.stringByReplacingMatches(
            in: input,
            range: NSRange(input.startIndex..., in: input),
            withTemplate: replacement
        )
    }
}
