//
//  ListServiceTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier
import CoreData

struct ListServiceTests {

    // MARK: - Test Helpers

    private func createContext() -> NSManagedObjectContext {
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        let container = NSPersistentContainer(name: "Overload", managedObjectModel: sharedCoreDataTestModel)
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        }
        return container.newBackgroundContext()
    }

    private func createExercise(context: NSManagedObjectContext, name: String) -> Exercise {
        let exercise = Exercise(context: context)
        exercise.name = name
        exercise.id = UUID()
        return exercise
    }

    @discardableResult
    private func createLift(
        context: NSManagedObjectContext,
        exercise: Exercise,
        timestamp: Date
    ) -> Lift {
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.exercise = exercise
        lift.reps = 10
        lift.sets = 3
        lift.weight = 100
        lift.timestamp = timestamp
        return lift
    }

    // MARK: - rows(from:query:) sorting

    @Test func sortsMostRecentlyLiftedExerciseFirst() async throws {
        let context = createContext()
        let now = Date()

        let older = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: older, timestamp: now.addingTimeInterval(-2 * 60 * 60))

        let newer = createExercise(context: context, name: "Bench Press")
        createLift(context: context, exercise: newer, timestamp: now.addingTimeInterval(-60 * 60))

        try context.save()

        let service = ListService(context: context)
        let rows = service.rows(from: [older, newer], query: "")

        #expect(rows as? [Exercise] == [newer, older])
    }

    @Test func exerciseWithoutLiftsSortsAfterExerciseWithLifts() async throws {
        let context = createContext()
        let now = Date()

        let liftedExercise = createExercise(context: context, name: "Deadlift")
        createLift(context: context, exercise: liftedExercise, timestamp: now)

        let neverLifted = createExercise(context: context, name: "Overhead Press")

        try context.save()

        let service = ListService(context: context)

        let rows1 = service.rows(from: [neverLifted, liftedExercise], query: "")
        #expect(rows1 as? [Exercise] == [liftedExercise, neverLifted])

        let rows2 = service.rows(from: [liftedExercise, neverLifted], query: "")
        #expect(rows2 as? [Exercise] == [liftedExercise, neverLifted])
    }

    @Test func twoExercisesWithoutLiftsDoNotCrashSort() async throws {
        let context = createContext()

        let first = createExercise(context: context, name: "Curl")
        let second = createExercise(context: context, name: "Row")
        try context.save()

        let service = ListService(context: context)
        let rows = service.rows(from: [first, second], query: "")

        #expect(rows.count == 2)
    }

    // MARK: - Direct match / "add new" row

    @Test func directNameMatchIsMovedToTop() async throws {
        let context = createContext()
        let now = Date()

        let match = createExercise(context: context, name: "Bench Press")
        let other = createExercise(context: context, name: "Bench Press Incline")
        createLift(context: context, exercise: other, timestamp: now)
        try context.save()

        let service = ListService(context: context)
        let rows = service.rows(from: [match, other], query: "bench press")

        #expect((rows.first as? Exercise) == match)
    }

    @Test func nonMatchingNonEmptyQuerySurfacesAddNewRow() async throws {
        let context = createContext()
        let exercise = createExercise(context: context, name: "Bench Press")
        try context.save()

        let service = ListService(context: context)
        let rows = service.rows(from: [exercise], query: "Face Pull")

        #expect((rows.first as? String) == "Face Pull")
    }

    @Test func emptyQueryDoesNotInsertAddNewRow() async throws {
        let context = createContext()
        let exercise = createExercise(context: context, name: "Bench Press")
        try context.save()

        let service = ListService(context: context)
        let rows = service.rows(from: [exercise], query: "")

        #expect(rows as? [Exercise] == [exercise])
    }

    // MARK: - Exercise.lastLift caching

    @Test func savingNewLiftUpdatesCachedLastLift() async throws {
        Exercise.observeLiftChanges()
        let context = createContext()
        let now = Date()

        let exercise = createExercise(context: context, name: "Bench Press")
        let earlierLift = createLift(context: context, exercise: exercise, timestamp: now.addingTimeInterval(-60 * 60))
        try context.save()

        #expect(exercise.lastLift === earlierLift)

        let laterLift = createLift(context: context, exercise: exercise, timestamp: now)
        try context.save()

        #expect(exercise.lastLift === laterLift)
        #expect(exercise.lastGroup(context: context)?.contains(laterLift) == true)
    }

    @Test func deletingMostRecentLiftUpdatesCachedLastLift() async throws {
        Exercise.observeLiftChanges()
        let context = createContext()
        let now = Date()

        let exercise = createExercise(context: context, name: "Bench Press")
        let earlierLift = createLift(context: context, exercise: exercise, timestamp: now.addingTimeInterval(-60 * 60))
        let laterLift = createLift(context: context, exercise: exercise, timestamp: now)
        try context.save()

        #expect(exercise.lastLift === laterLift)

        context.delete(laterLift)
        try context.save()

        #expect(exercise.lastLift === earlierLift)
    }

    @Test func invalidatesExerciseOwningChangedLift() async throws {
        let context = createContext()
        let now = Date()

        let exercise = createExercise(context: context, name: "Bench Press")
        let earlierLift = createLift(context: context, exercise: exercise, timestamp: now.addingTimeInterval(-60 * 60))
        try context.save()
        #expect(exercise.lastLift === earlierLift)

        // Unsaved, so no change notification has run; only the direct call below invalidates.
        let laterLift = createLift(context: context, exercise: exercise, timestamp: now)
        Exercise.invalidateLiftCaches(forChangesIn: [NSUpdatedObjectsKey: Set<NSManagedObject>([laterLift])])

        #expect(exercise.lastLift === laterLift)
    }

    @Test func lastLiftIsNilForExerciseWithoutLifts() async throws {
        let context = createContext()
        let exercise = createExercise(context: context, name: "Bench Press")
        try context.save()

        #expect(exercise.lastLift == nil)
    }

    @Test func lastLiftIsNewestByTimestampNotInsertionOrder() async throws {
        let context = createContext()
        let now = Date()

        let exercise = createExercise(context: context, name: "Bench Press")
        let newest = createLift(context: context, exercise: exercise, timestamp: now)
        createLift(context: context, exercise: exercise, timestamp: now.addingTimeInterval(-60 * 60))
        try context.save()

        #expect(exercise.lastLift === newest)
    }

    @Test func lastLiftIgnoresOtherExercisesLifts() async throws {
        let context = createContext()
        let now = Date()

        let bench = createExercise(context: context, name: "Bench Press")
        let benchLift = createLift(context: context, exercise: bench, timestamp: now.addingTimeInterval(-60 * 60))
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: now)
        try context.save()

        #expect(bench.lastLift === benchLift)
    }

    @Test func invalidatedExerciseIsInvalidated() async throws {
        let context = createContext()
        let now = Date()

        let exercise = createExercise(context: context, name: "Bench Press")
        let earlierLift = createLift(context: context, exercise: exercise, timestamp: now.addingTimeInterval(-60 * 60))
        try context.save()
        #expect(exercise.lastLift === earlierLift)

        let laterLift = createLift(context: context, exercise: exercise, timestamp: now)
        Exercise.invalidateLiftCaches(forChangesIn: [NSInvalidatedObjectsKey: Set<NSManagedObject>([exercise, laterLift])])

        #expect(exercise.lastLift === laterLift)
    }

    @Test func movesExerciseToTopAfterSavingNewLift() async throws {
        Exercise.observeLiftChanges()
        let context = createContext()
        let now = Date()

        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: now.addingTimeInterval(-2 * 60 * 60))
        let bench = createExercise(context: context, name: "Bench Press")
        createLift(context: context, exercise: bench, timestamp: now.addingTimeInterval(-60 * 60))
        try context.save()

        let service = ListService(context: context)
        #expect(service.rows(from: [squat, bench], query: "") as? [Exercise] == [bench, squat])

        createLift(context: context, exercise: squat, timestamp: now)
        try context.save()

        #expect(service.rows(from: [squat, bench], query: "") as? [Exercise] == [squat, bench])
    }
}
