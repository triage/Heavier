//
//  RecordLiftStageTrackerTests.swift
//  HeavierTests
//

import Foundation
import Testing
@testable import Heavier

@MainActor
struct RecordLiftStageTrackerTests {

    private enum Constants {
        /// Seconds the fake clock advances between steps.
        static let step: TimeInterval = 4
        /// A fixed start time, so elapsed times are exact.
        static let start = Date(timeIntervalSince1970: 1_800_000_000)
    }

    /// A clock the test moves forward by hand.
    private final class Clock {
        var now = Constants.start
    }

    /// Fresh, isolated defaults per test.
    private func makeDefaults() -> UserDefaults {
        let suite = "RecordLiftStageTrackerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func firstRunHasNoInterruptedRun() {
        let tracker = RecordLiftStageTracker(defaults: makeDefaults())
        #expect(tracker.begin() == nil)
    }

    @Test func finishedRunIsNotReportedAsInterrupted() {
        let defaults = makeDefaults()
        let first = RecordLiftStageTracker(defaults: defaults)
        _ = first.begin()
        first.enter(.save)
        first.finish()

        let second = RecordLiftStageTracker(defaults: defaults)
        #expect(second.begin() == nil)
    }

    @Test func unfinishedRunIsReportedWithItsLastStageAndElapsedTime() {
        let defaults = makeDefaults()
        let clock = Clock()
        let attemptID = UUID()
        let first = RecordLiftStageTracker(attemptID: attemptID, defaults: defaults, dateProvider: { clock.now })
        _ = first.begin()
        first.heard = "bench press tres series de diez"
        clock.now += Constants.step
        first.enter(.recommendation)
        clock.now += Constants.step
        // Siri kills the run here: no finish().

        let second = RecordLiftStageTracker(defaults: defaults, dateProvider: { clock.now })
        let interrupted = second.begin()
        #expect(interrupted == RecordLiftInterruptedRun(
            attemptID: attemptID,
            stage: .recommendation,
            elapsedAtStage: Constants.step,
            heard: "bench press tres series de diez"
        ))
    }

    @Test func interruptedRunIsReportedOnlyOnce() {
        let defaults = makeDefaults()
        let first = RecordLiftStageTracker(defaults: defaults)
        _ = first.begin()
        first.enter(.parse)

        let second = RecordLiftStageTracker(defaults: defaults)
        #expect(second.begin() != nil)
        second.finish()

        let third = RecordLiftStageTracker(defaults: defaults)
        #expect(third.begin() == nil)
    }

    @Test func onlyFailuresOutsideUserPromptsGoToCrashlytics() {
        #expect(RecordLiftFailureLog.reportsToCrashlytics(stage: .parse, outcome: .failed))
        #expect(RecordLiftFailureLog.reportsToCrashlytics(stage: .save, outcome: .failed))
        #expect(!RecordLiftFailureLog.reportsToCrashlytics(stage: .parse, outcome: .recovered))
        for stage in [RecordLiftFailureLog.Stage.reprompt, .exercisePrompt, .requestValues, .confirm] {
            #expect(!RecordLiftFailureLog.reportsToCrashlytics(stage: stage, outcome: .failed))
        }
    }
}
