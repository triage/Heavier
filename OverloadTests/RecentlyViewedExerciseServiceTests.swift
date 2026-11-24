//
//  RecentlyViewedExerciseServiceTests.swift
//  HeavierTests
//

import Testing
import Foundation
import CoreData
@testable import Heavier

struct RecentlyViewedExerciseServiceTests {
    private enum Constants {
        /// When the user opens the exercise in the app.
        static let start = Date(timeIntervalSince1970: 1_700_000_000)
        /// Checking the goal in the app and asking Siri again.
        static let shortGap: TimeInterval = 2 * 60
        /// Long enough that the exercise viewed earlier no longer hints at anything.
        static let longGap: TimeInterval = 60 * 60
    }

    /// Mutable clock so a test can move "now" between calls.
    private final class Clock {
        var now = Constants.start
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "RecentlyViewedExerciseServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func createContext() -> NSManagedObjectContext {
        TestCoreDataStack().persistentContainer.newBackgroundContext()
    }

    private func makeService(defaults: UserDefaults, clock: Clock) -> RecentlyViewedExerciseService {
        RecentlyViewedExerciseService(defaults: defaults, dateProvider: { clock.now })
    }

    private func makeExercise(_ name: String, context: NSManagedObjectContext) -> Exercise {
        let exercise = Exercise(context: context)
        exercise.id = UUID()
        exercise.name = name
        return exercise
    }

    private func makeLift(_ exercise: Exercise, at timestamp: Date, context: NSManagedObjectContext) -> Lift {
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.exercise = exercise
        lift.timestamp = timestamp
        lift.sets = 3
        lift.reps = 10
        lift.weight = 60
        return lift
    }

    @Test func nothingViewedHasNoHint() {
        let service = makeService(defaults: makeDefaults(), clock: Clock())
        #expect(service.recentViewing() == nil)
        #expect(service.recentExerciseName() == nil)
    }

    @Test func aJustViewedExerciseIsTheHint() {
        let context = createContext()
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)
        let exercise = makeExercise("Press de banca inclinado", context: context)

        service.recordView(of: exercise)
        clock.now += Constants.shortGap

        #expect(service.recentExerciseName() == "Press de banca inclinado")
        #expect(service.recentExercise(context: context) == exercise)
    }

    @Test func anOldViewIsNoLongerAHint() {
        let context = createContext()
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)

        service.recordView(of: makeExercise("Lat Pulldown", context: context))
        clock.now += Constants.longGap

        #expect(service.recentExerciseName() == nil)
        #expect(service.recentExercise(context: context) == nil)
    }

    @Test func theLatestViewWins() {
        let context = createContext()
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)

        service.recordView(of: makeExercise("Lat Pulldown", context: context))
        clock.now += Constants.shortGap
        service.recordView(of: makeExercise("ベンチプレス", context: context))

        #expect(service.recentExerciseName() == "ベンチプレス")
    }

    @Test func aRenamedExerciseIsStillFoundByID() {
        let context = createContext()
        let service = makeService(defaults: makeDefaults(), clock: Clock())
        let exercise = makeExercise("Lat Pulldown", context: context)

        service.recordView(of: exercise)
        exercise.name = "Wide Grip Lat Pulldown"

        #expect(service.recentExercise(context: context) == exercise)
    }

    @Test func unnamedLiftUsesAnExerciseViewedAfterTheLastLift() {
        let context = createContext()
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)
        let lifted = makeExercise("Squat", context: context)
        let viewed = makeExercise("Lat Pulldown", context: context)
        let lastLift = makeLift(lifted, at: clock.now, context: context)

        clock.now += Constants.shortGap
        service.recordView(of: viewed)
        clock.now += Constants.shortGap

        #expect(service.exerciseWhenUnnamed(lastLift: lastLift, context: context) == viewed)
    }

    @Test func unnamedLiftUsesTheLastLiftWhenItCameAfterTheView() {
        let context = createContext()
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)
        let viewed = makeExercise("Lat Pulldown", context: context)
        let lifted = makeExercise("Squat", context: context)

        service.recordView(of: viewed)
        clock.now += Constants.shortGap
        let lastLift = makeLift(lifted, at: clock.now, context: context)

        #expect(service.exerciseWhenUnnamed(lastLift: lastLift, context: context) == lifted)
    }

    @Test func unnamedLiftWithoutAViewUsesTheLastLift() {
        let context = createContext()
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)
        let lifted = makeExercise("Squat", context: context)
        let lastLift = makeLift(lifted, at: clock.now, context: context)

        #expect(service.exerciseWhenUnnamed(lastLift: lastLift, context: context) == lifted)
        #expect(service.exerciseWhenUnnamed(lastLift: nil, context: context) == nil)
    }

    @Test func unnamedLiftWithoutALastLiftUsesTheView() {
        let context = createContext()
        let service = makeService(defaults: makeDefaults(), clock: Clock())
        let viewed = makeExercise("Lat Pulldown", context: context)

        service.recordView(of: viewed)

        #expect(service.exerciseWhenUnnamed(lastLift: nil, context: context) == viewed)
    }
}
