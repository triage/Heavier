//
//  TodayWorkoutStatusServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-02-01.
//

import Testing
@testable import Heavier
import CoreData

struct TodayWorkoutStatusServiceTests {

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

    private func createExercise(context: NSManagedObjectContext) -> Exercise {
        let exercise = Exercise(context: context)
        exercise.name = "Test Exercise"
        exercise.id = UUID()
        return exercise
    }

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

    // MARK: - hasCompletedWorkoutWithElapsedTime Tests

    @Test func returnsFalseWhenNoLiftsToday() async throws {
        let context = createContext()
        let fixedDate = Date()

        let service = TodayWorkoutStatusService(
            context: context,
            dateProvider: { fixedDate }
        )

        let result = service.hasCompletedWorkoutWithElapsedTime()
        #expect(result == false)
    }

    @Test func returnsFalseWhenLastLiftWasLessThanOneHourAgo() async throws {
        let context = createContext()
        let fixedDate = Date()
        let thirtyMinutesAgo = fixedDate.addingTimeInterval(-30 * 60)

        let exercise = createExercise(context: context)
        _ = createLift(context: context, exercise: exercise, timestamp: thirtyMinutesAgo)
        try context.save()

        let service = TodayWorkoutStatusService(
            context: context,
            dateProvider: { fixedDate }
        )

        let result = service.hasCompletedWorkoutWithElapsedTime()
        #expect(result == false)
    }

    @Test func returnsTrueWhenLastLiftWasMoreThanOneHourAgo() async throws {
        let context = createContext()
        let fixedDate = Date()
        let twoHoursAgo = fixedDate.addingTimeInterval(-2 * 60 * 60)

        let exercise = createExercise(context: context)
        _ = createLift(context: context, exercise: exercise, timestamp: twoHoursAgo)
        try context.save()

        let service = TodayWorkoutStatusService(
            context: context,
            dateProvider: { fixedDate }
        )

        let result = service.hasCompletedWorkoutWithElapsedTime()
        #expect(result == true)
    }

    @Test func returnsFalseWhenLastLiftWasExactlyOneHourAgo() async throws {
        let context = createContext()
        let fixedDate = Date()
        let exactlyOneHourAgo = fixedDate.addingTimeInterval(-60 * 60)

        let exercise = createExercise(context: context)
        _ = createLift(context: context, exercise: exercise, timestamp: exactlyOneHourAgo)
        try context.save()

        let service = TodayWorkoutStatusService(
            context: context,
            dateProvider: { fixedDate }
        )

        let result = service.hasCompletedWorkoutWithElapsedTime()
        #expect(result == false)
    }

    @Test func usesCustomElapsedTimeThreshold() async throws {
        let context = createContext()
        let fixedDate = Date()
        let fortyMinutesAgo = fixedDate.addingTimeInterval(-40 * 60)

        let exercise = createExercise(context: context)
        _ = createLift(context: context, exercise: exercise, timestamp: fortyMinutesAgo)
        try context.save()

        let service = TodayWorkoutStatusService(
            context: context,
            dateProvider: { fixedDate }
        )

        // With default 1 hour threshold, should return false
        let resultDefault = service.hasCompletedWorkoutWithElapsedTime()
        #expect(resultDefault == false)

        // With 30 minute threshold, should return true
        let resultCustom = service.hasCompletedWorkoutWithElapsedTime(minimumElapsedTime: 30 * 60)
        #expect(resultCustom == true)
    }

    @Test func usesNewestLiftTimestampWhenMultipleLiftsExist() async throws {
        let context = createContext()
        let fixedDate = Date()
        let threeHoursAgo = fixedDate.addingTimeInterval(-3 * 60 * 60)
        let thirtyMinutesAgo = fixedDate.addingTimeInterval(-30 * 60)

        let exercise = createExercise(context: context)
        _ = createLift(context: context, exercise: exercise, timestamp: threeHoursAgo)
        _ = createLift(context: context, exercise: exercise, timestamp: thirtyMinutesAgo)
        try context.save()

        let service = TodayWorkoutStatusService(
            context: context,
            dateProvider: { fixedDate }
        )

        // Should return false because the newest lift was only 30 minutes ago
        let result = service.hasCompletedWorkoutWithElapsedTime()
        #expect(result == false)
    }

    @Test func returnsFalseWhenLiftsExistButOnDifferentDay() async throws {
        let context = createContext()
        let fixedDate = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: fixedDate)!

        let exercise = createExercise(context: context)
        _ = createLift(context: context, exercise: exercise, timestamp: yesterday)
        try context.save()

        let service = TodayWorkoutStatusService(
            context: context,
            dateProvider: { fixedDate }
        )

        let result = service.hasCompletedWorkoutWithElapsedTime()
        #expect(result == false)
    }

    // MARK: - mostRecentLiftTimestamp Tests

    @Test func mostRecentLiftTimestampReturnsNilForEmptyArray() async throws {
        let context = createContext()

        let service = TodayWorkoutStatusService(context: context)

        let result = service.mostRecentLiftTimestamp(from: [])
        #expect(result == nil)
    }

    @Test func mostRecentLiftTimestampReturnsCorrectTimestamp() async throws {
        let context = createContext()
        let now = Date()
        let oneHourAgo = now.addingTimeInterval(-60 * 60)
        let twoHoursAgo = now.addingTimeInterval(-2 * 60 * 60)

        let exercise = createExercise(context: context)
        let lift1 = createLift(context: context, exercise: exercise, timestamp: twoHoursAgo)
        let lift2 = createLift(context: context, exercise: exercise, timestamp: oneHourAgo)
        let lift3 = createLift(context: context, exercise: exercise, timestamp: now)

        let service = TodayWorkoutStatusService(context: context)

        let result = service.mostRecentLiftTimestamp(from: [lift1, lift2, lift3])
        #expect(result == now)
    }
}
