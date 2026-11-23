//
//  ExerciseViewTrackerTests.swift
//  HeavierTests
//

import Testing
import Foundation
@testable import Heavier

struct ExerciseViewTrackerTests {
    private enum Constants {
        /// When the simulated user opens an exercise.
        static let start = Date(timeIntervalSince1970: 1_700_000_000)
        /// A rest between sets: the exercise on screen is still a hint.
        static let shortGap: TimeInterval = 5 * 60
        /// Long past the tracker's max age: the exercise on screen is stale.
        static let longGap: TimeInterval = 3 * 60 * 60
    }

    /// Mutable clock so a test can move "now" between calls.
    private final class Clock {
        var now = Constants.start
    }

    private func makeTracker(clock: Clock = Clock()) -> ExerciseViewTracker {
        let suiteName = "ExerciseViewTrackerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return ExerciseViewTracker(defaults: defaults, dateProvider: { clock.now })
    }

    @Test func nothingViewedReturnsNil() {
        #expect(makeTracker().currentExerciseName == nil)
    }

    @Test func viewedExerciseIsReturned() {
        let tracker = makeTracker()
        tracker.startedViewing(exerciseName: "Press de banca")
        #expect(tracker.currentExerciseName == "Press de banca")
    }

    @Test func blankNameIsNotTracked() {
        let tracker = makeTracker()
        #expect(tracker.startedViewing(exerciseName: "  ") == nil)
        #expect(tracker.startedViewing(exerciseName: nil) == nil)
        #expect(tracker.currentExerciseName == nil)
    }

    @Test func disappearingClearsIt() throws {
        let tracker = makeTracker()
        let token = try #require(tracker.startedViewing(exerciseName: "Bankdrücken"))
        tracker.stoppedViewing(token: token)
        #expect(tracker.currentExerciseName == nil)
    }

    @Test func newScreenAppearingBeforeOldDisappearsIsKept() throws {
        let tracker = makeTracker()
        let first = try #require(tracker.startedViewing(exerciseName: "ベンチプレス"))
        tracker.startedViewing(exerciseName: "スクワット")
        tracker.stoppedViewing(token: first)
        #expect(tracker.currentExerciseName == "スクワット")
    }

    @Test func oldScreenDisappearingBeforeNewAppearsIsReplaced() throws {
        let tracker = makeTracker()
        let first = try #require(tracker.startedViewing(exerciseName: "Squat"))
        tracker.stoppedViewing(token: first)
        tracker.startedViewing(exerciseName: "Deadlift")
        #expect(tracker.currentExerciseName == "Deadlift")
    }

    @Test func recentViewSurvivesARest() {
        let clock = Clock()
        let tracker = makeTracker(clock: clock)
        tracker.startedViewing(exerciseName: "Squat")
        clock.now = Constants.start.addingTimeInterval(Constants.shortGap)
        #expect(tracker.currentExerciseName == "Squat")
    }

    @Test func staleViewIsIgnored() {
        let clock = Clock()
        let tracker = makeTracker(clock: clock)
        tracker.startedViewing(exerciseName: "Squat")
        clock.now = Constants.start.addingTimeInterval(Constants.longGap)
        #expect(tracker.currentExerciseName == nil)
    }

    @Test func stillViewingRestartsTheAge() throws {
        let clock = Clock()
        let tracker = makeTracker(clock: clock)
        let token = try #require(tracker.startedViewing(exerciseName: "Squat"))
        clock.now = Constants.start.addingTimeInterval(Constants.longGap)
        tracker.stillViewing(token: token)
        clock.now = clock.now.addingTimeInterval(Constants.shortGap)
        #expect(tracker.currentExerciseName == "Squat")
    }

    @Test func stillViewingWithAnOldTokenDoesNothing() throws {
        let clock = Clock()
        let tracker = makeTracker(clock: clock)
        let old = try #require(tracker.startedViewing(exerciseName: "Squat"))
        tracker.startedViewing(exerciseName: "Deadlift")
        clock.now = Constants.start.addingTimeInterval(Constants.longGap)
        tracker.stillViewing(token: old)
        #expect(tracker.currentExerciseName == nil)
    }
}
