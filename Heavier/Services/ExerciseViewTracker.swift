//
//  ExerciseViewTracker.swift
//  Heavier
//

import Foundation

/// Remembers which exercise the user has open in the app, so `RecordLiftIntent` can send
/// it to the cloud parser as `exerciseView`: a hint for exercise names Siri mis-hears, and
/// for input that names no exercise at all ("3 sets of 10 at 100").
///
/// Each appearance of an exercise screen gets a token. Disappearing clears the stored
/// exercise only when it still holds that token, so pushing one exercise screen over
/// another (or popping back) can't clear the one now on screen, whichever order SwiftUI
/// sends the appear and disappear events in.
///
/// Stored in `UserDefaults` rather than memory so the intent sees it however the system
/// launches it.
final class ExerciseViewTracker {
    private enum Constants {
        /// UserDefaults key holding the exercise on screen (`Entry`, JSON encoded).
        static let storageKey = "exercise_view"
        /// How long a viewed exercise stays a hint after the user last had it in front of
        /// them. An exercise screen left open while the phone sits locked between sets is
        /// still what the user is doing; one left open from yesterday's workout is not.
        static let maxAge: TimeInterval = 60 * 60
    }

    private struct Entry: Codable {
        let token: UUID
        let exerciseName: String
        let viewedAt: Date
    }

    private let defaults: UserDefaults
    private let dateProvider: () -> Date

    init(
        defaults: UserDefaults = .standard,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.dateProvider = dateProvider
    }

    /// Record that `exerciseName` is now on screen.
    /// - Returns: The token to pass to `stoppedViewing(token:)` when the screen goes away.
    @discardableResult
    func startedViewing(exerciseName: String?) -> UUID? {
        guard let exerciseName, !exerciseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let token = UUID()
        store(Entry(token: token, exerciseName: exerciseName, viewedAt: dateProvider()))
        return token
    }

    /// Restart the age of the exercise on screen, if it is still the one `token` recorded.
    /// Called when the app leaves the foreground, so the hint's age counts from when the
    /// user last had it in front of them rather than from when they opened it.
    func stillViewing(token: UUID) {
        guard let entry, entry.token == token else {
            return
        }
        store(Entry(token: token, exerciseName: entry.exerciseName, viewedAt: dateProvider()))
    }

    /// Clear the exercise on screen, if it is still the one `token` recorded.
    func stoppedViewing(token: UUID) {
        guard entry?.token == token else {
            return
        }
        defaults.removeObject(forKey: Constants.storageKey)
    }

    /// Name of the exercise on screen, or nil when none is, or it was opened too long ago.
    var currentExerciseName: String? {
        guard let entry, dateProvider().timeIntervalSince(entry.viewedAt) <= Constants.maxAge else {
            return nil
        }
        return entry.exerciseName
    }

    private var entry: Entry? {
        guard let data = defaults.data(forKey: Constants.storageKey) else {
            return nil
        }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    private func store(_ entry: Entry) {
        guard let data = try? JSONEncoder().encode(entry) else {
            return
        }
        defaults.set(data, forKey: Constants.storageKey)
    }
}
