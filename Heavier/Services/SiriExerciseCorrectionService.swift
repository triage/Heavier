//
//  SiriExerciseCorrectionService.swift
//  Heavier
//

import Foundation
import CoreData

/// Learns which exercise the user meant when Siri mis-hears an exercise name.
///
/// Siri regularly transcribes an exercise wrong ("leg curl" heard as "drag curl"), and the
/// user retries until it comes out right. This service remembers those retries:
///
/// 1. Every `RecordLiftIntent` run records the exercise names it heard as an *attempt*.
///    An attempt that never reaches `recordSuccess` (declined, cancelled, abandoned) stays
///    behind as an unsuccessful attempt.
/// 2. When a run records a lift, the names from the user's recent unsuccessful attempts
///    are stored as *corrections* pointing at the exercise that was finally recorded.
/// 3. On later runs, when the heard exercise has no recorded lifts (or doesn't exist) and a
///    correction is stored for that name, `correctedExercise` returns the exercise the user
///    ended up recording last time.
///
/// Names are compared case- and width-insensitively, with no language-specific word
/// matching, so this works for exercise names in any language or script.
/// State is stored in `UserDefaults`; nothing leaves the device.
final class SiriExerciseCorrectionService {
    private enum Constants {
        /// UserDefaults key holding the pending (not yet successful) attempts.
        static let attemptsKey = "SiriExerciseCorrection.attempts"
        /// UserDefaults key holding learned misheard-name → exercise-name corrections.
        static let correctionsKey = "SiriExerciseCorrection.corrections"
        /// How long an unsuccessful attempt is considered part of the same "retry streak".
        /// Retries after a mis-hearing happen within a minute or two; anything older is
        /// probably an unrelated abandoned request and must not become a correction.
        static let attemptWindow: TimeInterval = 10 * 60
        /// Upper bound on stored corrections so the store can't grow without limit.
        /// The least recently learned corrections are dropped first.
        static let maxCorrections = 200
    }

    /// A pending attempt: the names heard during one intent run.
    struct Attempt: Codable, Equatable {
        let id: UUID
        var names: [String]
        let date: Date
    }

    /// A learned correction: the exercise name the user eventually recorded.
    struct Correction: Codable, Equatable {
        let exerciseName: String
        let date: Date
    }

    /// The correction applied by the last `correctedExercise` call on this instance, if any.
    struct AppliedCorrection: Equatable {
        /// The misheard name (as heard) that was corrected.
        let misheardName: String
        /// The exercise name the correction resolved to.
        let exerciseName: String
    }

    private let defaults: UserDefaults
    private let dateProvider: () -> Date

    /// Set when `correctedExercise` swaps in a learned exercise, so the caller can
    /// forget the correction if the user rejects it.
    private(set) var appliedCorrection: AppliedCorrection?

    init(
        defaults: UserDefaults = .standard,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.dateProvider = dateProvider
    }

    // MARK: - Recording

    /// Record exercise names heard during the intent run identified by `attemptID`.
    /// Calling it again with the same id adds names to that attempt.
    func recordAttempt(id attemptID: UUID, names: [String?]) {
        let cleaned = names.compactMap { $0 }.filter { !Self.normalize($0).isEmpty }
        guard !cleaned.isEmpty else { return }

        var attempts = recentAttempts()
        if let index = attempts.firstIndex(where: { $0.id == attemptID }) {
            for name in cleaned where !attempts[index].names.contains(name) {
                attempts[index].names.append(name)
            }
        } else {
            attempts.append(Attempt(id: attemptID, names: cleaned, date: dateProvider()))
        }
        save(attempts, forKey: Constants.attemptsKey)
    }

    /// The run identified by `attemptID` recorded a lift for `exerciseName`.
    /// Every name from the user's other recent attempts becomes a correction to `exerciseName`,
    /// then the pending attempts are cleared.
    func recordSuccess(id attemptID: UUID, exerciseName: String) {
        let successKey = Self.normalize(exerciseName)
        guard !successKey.isEmpty else { return }

        let now = dateProvider()
        var corrections = storedCorrections()
        for attempt in recentAttempts() where attempt.id != attemptID {
            for name in attempt.names {
                let key = Self.normalize(name)
                guard !key.isEmpty, key != successKey else { continue }
                corrections[key] = Correction(exerciseName: exerciseName, date: now)
            }
        }
        // The successful name is right by definition; don't let it be corrected away.
        corrections.removeValue(forKey: successKey)

        save(Self.trimmed(corrections), forKey: Constants.correctionsKey)
        defaults.removeObject(forKey: Constants.attemptsKey)
    }

    /// Forget the correction for `misheardName`, e.g. after the user rejected it.
    func removeCorrection(for misheardName: String) {
        var corrections = storedCorrections()
        corrections.removeValue(forKey: Self.normalize(misheardName))
        save(corrections, forKey: Constants.correctionsKey)
    }

    // MARK: - Lookup

    /// The exercise name a correction for `name` points to, if one has been learned.
    func correctionTarget(for name: String) -> String? {
        storedCorrections()[Self.normalize(name)]?.exerciseName
    }

    /// The exercise to use instead of a heard name that has no lifts.
    ///
    /// Checks each candidate name in order for a learned correction whose exercise still
    /// exists. Callers should only ask when the heard exercise has no recorded lifts or
    /// doesn't exist, so a real exercise the user has logged is never replaced.
    func correctedExercise(for names: [String?], context: NSManagedObjectContext) -> Exercise? {
        appliedCorrection = nil
        let corrections = storedCorrections()
        for name in names.compactMap({ $0 }) {
            let key = Self.normalize(name)
            guard let correction = corrections[key],
                  Self.normalize(correction.exerciseName) != key,
                  let exercise = try? Exercise.CoreData.findExactMatch(
                    name: correction.exerciseName,
                    caseSensitive: false,
                    context: context
                  ) else {
                continue
            }
            appliedCorrection = AppliedCorrection(misheardName: name, exerciseName: correction.exerciseName)
            return exercise
        }
        return nil
    }

    // MARK: - Storage

    /// Attempts still inside the retry window, oldest first.
    func recentAttempts() -> [Attempt] {
        let cutoff = dateProvider().addingTimeInterval(-Constants.attemptWindow)
        return load([Attempt].self, forKey: Constants.attemptsKey)?.filter { $0.date >= cutoff } ?? []
    }

    func storedCorrections() -> [String: Correction] {
        load([String: Correction].self, forKey: Constants.correctionsKey) ?? [:]
    }

    private func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// Keep only the most recently learned corrections.
    private static func trimmed(_ corrections: [String: Correction]) -> [String: Correction] {
        guard corrections.count > Constants.maxCorrections else { return corrections }
        let kept = corrections
            .sorted { $0.value.date > $1.value.date }
            .prefix(Constants.maxCorrections)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    /// Language-neutral key for a name: trimmed, case- and width-folded.
    static func normalize(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}
