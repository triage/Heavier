//
//  RecordLiftStageTracker.swift
//  Heavier
//
//  Tracks the stage of a `RecordLiftIntent` run, and spots runs that never finished.
//

import Foundation

/// A run of `RecordLiftIntent` that started but never reached an end the code saw:
/// Siri timed it out, or the process was killed or crashed.
struct RecordLiftInterruptedRun: Codable, Equatable {
    let attemptID: UUID
    /// The last stage the run entered.
    let stage: RecordLiftFailureLog.Stage
    /// Seconds from the run's start until it entered `stage`.
    let elapsedAtStage: TimeInterval
    /// What Siri heard, if the run got that far.
    let heard: String?
}

/// Tracks which stage a `RecordLiftIntent` run is in, so a failure can be attributed to the
/// step that caused it.
///
/// Siri's "Something went wrong" also happens when the run is cut short (a Siri timeout,
/// a crash), and then no `catch` runs. So the run's stage is also kept in `UserDefaults`
/// while it's in flight. `begin()` returns the previous run if it was left behind, and
/// `finish()` clears it.
@MainActor
final class RecordLiftStageTracker {
    private enum Constants {
        /// `UserDefaults` key of the in-flight run.
        static let inFlightRunKey = "RecordLiftIntent.inFlightRun"
    }

    let attemptID: UUID
    private let defaults: UserDefaults
    private let dateProvider: () -> Date
    private let startedAt: Date

    /// The stage the run is in. Setting it updates the in-flight record.
    private(set) var stage: RecordLiftFailureLog.Stage = .parse

    /// What Siri heard (updated after a re-prompt), sent with every failure.
    var heard: String? {
        didSet { saveInFlight() }
    }

    /// Set when the failure that ends the run was already logged with a more specific
    /// reason, so the catch-all in `perform()` doesn't log it a second time.
    private(set) var failureLogged = false

    init(
        attemptID: UUID = UUID(),
        defaults: UserDefaults = .standard,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.attemptID = attemptID
        self.defaults = defaults
        self.dateProvider = dateProvider
        self.startedAt = dateProvider()
    }

    /// Seconds since the run started.
    var elapsed: TimeInterval {
        dateProvider().timeIntervalSince(startedAt)
    }

    /// Starts tracking this run.
    /// - Returns: The previous run, if it started but never finished.
    func begin() -> RecordLiftInterruptedRun? {
        let previous = defaults.data(forKey: Constants.inFlightRunKey).flatMap {
            try? JSONDecoder().decode(RecordLiftInterruptedRun.self, from: $0)
        }
        saveInFlight()
        return previous
    }

    /// Moves the run to `stage`.
    func enter(_ stage: RecordLiftFailureLog.Stage) {
        self.stage = stage
        saveInFlight()
    }

    /// Marks the run as ended (success or a failure the code saw).
    func finish() {
        defaults.removeObject(forKey: Constants.inFlightRunKey)
    }

    /// Logs a run-ending failure at the current stage and marks it logged.
    func fail(_ reason: RecordLiftFailureLog.Reason, detail: String? = nil) {
        RecordLiftFailureLog.log(
            stage: stage,
            reason: reason,
            attemptID: attemptID,
            elapsed: elapsed,
            detail: detail,
            heard: heard
        )
        failureLogged = true
    }

    private func saveInFlight() {
        let run = RecordLiftInterruptedRun(attemptID: attemptID, stage: stage, elapsedAtStage: elapsed, heard: heard)
        if let data = try? JSONEncoder().encode(run) {
            defaults.set(data, forKey: Constants.inFlightRunKey)
        }
    }
}
