//
//  SiriExerciseCorrectionServiceTests.swift
//  HeavierTests
//

import Testing
import Foundation
import CoreData
@testable import Heavier

struct SiriExerciseCorrectionServiceTests {
    private enum Constants {
        /// Start of the simulated retry streak.
        static let start = Date(timeIntervalSince1970: 1_700_000_000)
        /// A gap between two Siri attempts in the same retry streak.
        static let shortGap: TimeInterval = 30
        /// A gap long enough that an earlier abandoned attempt is unrelated.
        static let longGap: TimeInterval = 60 * 60
    }

    /// Mutable clock so a test can move "now" between calls.
    private final class Clock {
        var now = Constants.start
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "SiriExerciseCorrectionServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeService(defaults: UserDefaults, clock: Clock) -> SiriExerciseCorrectionService {
        SiriExerciseCorrectionService(defaults: defaults, dateProvider: { clock.now })
    }

    private func createContext() -> NSManagedObjectContext {
        TestCoreDataStack().persistentContainer.newBackgroundContext()
    }

    @discardableResult
    private func createExercise(_ name: String, liftCount: Int, context: NSManagedObjectContext) -> Exercise {
        let exercise = Exercise(context: context)
        exercise.name = name
        exercise.id = UUID()
        for _ in 0..<liftCount {
            let lift = Lift(context: context)
            lift.id = UUID()
            lift.timestamp = Constants.start
            lift.exercise = exercise
        }
        return exercise
    }

    @Test func failedAttemptsBecomeCorrectionsAfterSuccess() {
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)

        service.recordAttempt(id: UUID(), names: ["drag curl", "Drag Curl"])
        clock.now += Constants.shortGap
        service.recordAttempt(id: UUID(), names: ["dragon curl"])
        clock.now += Constants.shortGap
        let success = UUID()
        service.recordAttempt(id: success, names: ["leg curl"])
        service.recordSuccess(id: success, exerciseName: "Leg Curl")

        #expect(service.correctionTarget(for: "drag curl") == "Leg Curl")
        #expect(service.correctionTarget(for: "DRAG CURL") == "Leg Curl")
        #expect(service.correctionTarget(for: "dragon curl") == "Leg Curl")
        #expect(service.correctionTarget(for: "leg curl") == nil)
        #expect(service.recentAttempts().isEmpty)
    }

    @Test func successWithoutEarlierAttemptsLearnsNothing() {
        let service = makeService(defaults: makeDefaults(), clock: Clock())
        let success = UUID()
        service.recordAttempt(id: success, names: ["Leg Curl"])
        service.recordSuccess(id: success, exerciseName: "Leg Curl")

        #expect(service.storedCorrections().isEmpty)
    }

    @Test func staleAttemptsAreNotLearned() {
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)

        service.recordAttempt(id: UUID(), names: ["drag curl"])
        clock.now += Constants.longGap
        service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        #expect(service.correctionTarget(for: "drag curl") == nil)
    }

    @Test func successfulNameIsNeverCorrectedAway() {
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)

        service.recordAttempt(id: UUID(), names: ["drag curl"])
        service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")
        #expect(service.correctionTarget(for: "drag curl") == "Leg Curl")

        // Later the user really does record "Drag Curl".
        clock.now += Constants.longGap
        service.recordAttempt(id: UUID(), names: ["leg curl"])
        service.recordSuccess(id: UUID(), exerciseName: "Drag Curl")

        #expect(service.correctionTarget(for: "drag curl") == nil)
        #expect(service.correctionTarget(for: "leg curl") == "Drag Curl")
    }

    @Test func correctionsPersistAcrossInstances() {
        let defaults = makeDefaults()
        let clock = Clock()
        let first = makeService(defaults: defaults, clock: clock)
        first.recordAttempt(id: UUID(), names: ["drag curl"])

        // Each Siri invocation creates its own service instance.
        let second = makeService(defaults: defaults, clock: clock)
        second.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        #expect(makeService(defaults: defaults, clock: clock).correctionTarget(for: "drag curl") == "Leg Curl")
    }

    @Test func nonEnglishNamesAreLearned() {
        let clock = Clock()
        let service = makeService(defaults: makeDefaults(), clock: clock)

        service.recordAttempt(id: UUID(), names: ["Beinbeuger Maschine"])
        service.recordAttempt(id: UUID(), names: ["レッグカール"])
        service.recordAttempt(id: UUID(), names: ["ЖИМ ЛЁЖА"])
        service.recordSuccess(id: UUID(), exerciseName: "Beinbeuger")

        #expect(service.correctionTarget(for: "beinbeuger maschine") == "Beinbeuger")
        #expect(service.correctionTarget(for: "レッグカール") == "Beinbeuger")
        #expect(service.correctionTarget(for: "жим лёжа") == "Beinbeuger")
    }

    @Test func correctedExerciseReturnsLearnedExercise() {
        let context = createContext()
        let legCurl = createExercise("Leg Curl", liftCount: 3, context: context)
        createExercise("Drag Curl", liftCount: 0, context: context)
        let service = makeService(defaults: makeDefaults(), clock: Clock())
        service.recordAttempt(id: UUID(), names: ["drag curl"])
        service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        let corrected = service.correctedExercise(for: [nil, "Drag Curl"], context: context)

        #expect(corrected == legCurl)
        #expect(service.appliedCorrection == SiriExerciseCorrectionService.AppliedCorrection(misheardName: "Drag Curl", exerciseName: "Leg Curl"))
    }

    @Test func correctedExerciseIgnoresDeletedTarget() {
        let context = createContext()
        let service = makeService(defaults: makeDefaults(), clock: Clock())
        service.recordAttempt(id: UUID(), names: ["drag curl"])
        service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        #expect(service.correctedExercise(for: ["drag curl"], context: context) == nil)
        #expect(service.appliedCorrection == nil)
    }

    @Test func removedCorrectionIsNoLongerApplied() {
        let context = createContext()
        createExercise("Leg Curl", liftCount: 1, context: context)
        let service = makeService(defaults: makeDefaults(), clock: Clock())
        service.recordAttempt(id: UUID(), names: ["drag curl"])
        service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        service.removeCorrection(for: "Drag Curl")

        #expect(service.correctedExercise(for: ["drag curl"], context: context) == nil)
    }
}
