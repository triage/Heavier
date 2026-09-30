//
//  AnalysisStatsServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-22.
//

import Testing
@testable import Heavier
import CoreData

struct AnalysisStatsServiceTests {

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
        timestamp: Date,
        sets: Int16 = 3,
        reps: Int16 = 10,
        weight: Float = 100.0
    ) -> Lift {
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.exercise = exercise
        lift.sets = sets
        lift.reps = reps
        lift.weight = weight
        lift.timestamp = timestamp
        return lift
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    // MARK: - Empty store

    @Test func returnsEmptyStatsWhenThereAreNoLifts() async throws {
        let context = createContext()
        try context.save()
        let service = AnalysisStatsService(context: context, calendar: calendar)

        #expect(service.stats() == .empty)
    }

    // MARK: - Totals

    @Test func countsLiftsDaysAndExercises() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        let bench = createExercise(context: context, name: "Bench Press")
        // An exercise the user has never touched — the app seeds hundreds of
        // these, and they are a catalogue rather than history.
        _ = createExercise(context: context, name: "Never Lifted")

        // Two lifts on one day, one on another.
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 1, hour: 9))
        createLift(context: context, exercise: bench, timestamp: date(2026, 1, 1, hour: 10))
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 8))

        try context.save()
        let service = AnalysisStatsService(
            context: context,
            calendar: calendar,
            dateProvider: { self.date(2026, 1, 10) }
        )
        let stats = service.stats()

        #expect(stats.liftCount == 3)
        #expect(stats.workoutDays == 2)
        #expect(stats.uniqueExercises == 2)
    }

    @Test func volumeIsSetsTimesRepsTimesWeight() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")

        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 1), sets: 3, reps: 10, weight: 100.0)
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 2), sets: 5, reps: 5, weight: 60.0)

        try context.save()
        let service = AnalysisStatsService(context: context, calendar: calendar)

        #expect(service.stats().totalVolume == 4_500.0)
    }

    @Test func bodyweightLiftsContributeNoVolumeButStillCount() async throws {
        let context = createContext()
        let pullup = createExercise(context: context, name: "Pull Up")

        createLift(context: context, exercise: pullup, timestamp: date(2026, 1, 1), sets: 4, reps: 8, weight: 0.0)

        try context.save()
        let service = AnalysisStatsService(context: context, calendar: calendar)
        let stats = service.stats()

        #expect(stats.totalVolume == 0.0)
        #expect(stats.liftCount == 1)
    }

    // MARK: - Days since the first lift

    @Test func daysSinceFirstLiftIsInclusiveOfBothEnds() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 1))

        try context.save()
        let service = AnalysisStatsService(
            context: context,
            calendar: calendar,
            dateProvider: { self.date(2026, 1, 10) }
        )

        #expect(service.stats().daysSinceFirstLift == 10)
    }

    @Test func aHistoryThatStartsTodayIsOneDayNotZero() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 1, hour: 8))

        try context.save()
        let service = AnalysisStatsService(
            context: context,
            calendar: calendar,
            dateProvider: { self.date(2026, 1, 1, hour: 20) }
        )

        #expect(service.stats().daysSinceFirstLift == 1)
    }

    // MARK: - Eligibility, mirroring the server's gate

    @Test func spanWeeksMeasuresFirstToLastTrainingDay() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 1))
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 15))

        try context.save()
        let service = AnalysisStatsService(context: context, calendar: calendar)

        #expect(service.stats().spanWeeks == 2.0)
    }

    @Test func aThinHistoryIsNotEligible() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        for day in 1...5 {
            createLift(context: context, exercise: squat, timestamp: date(2026, 1, day))
        }

        try context.save()
        let service = AnalysisStatsService(context: context, calendar: calendar)
        let stats = service.stats()

        #expect(stats.isEligibleForAnalysis == false)
        #expect(stats.trainingDaysRemaining == 15)
    }

    @Test func enoughDaysOverALongEnoughSpanIsEligible() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        // 20 training days spread a week apart: 20 days, 19 weeks of span.
        for week in 0..<20 {
            let timestamp = calendar.date(byAdding: .day, value: week * 7, to: date(2026, 1, 1))!
            createLift(context: context, exercise: squat, timestamp: timestamp)
        }

        try context.save()
        let service = AnalysisStatsService(context: context, calendar: calendar)
        let stats = service.stats()

        #expect(stats.workoutDays == 20)
        #expect(stats.isEligibleForAnalysis)
        #expect(stats.trainingDaysRemaining == 0)
    }

    @Test func enoughDaysCrammedIntoTooShortASpanIsNotEligible() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        // 20 consecutive days is under three weeks — the server wants eight.
        for day in 1...20 {
            createLift(context: context, exercise: squat, timestamp: date(2026, 1, day))
        }

        try context.save()
        let service = AnalysisStatsService(context: context, calendar: calendar)
        let stats = service.stats()

        #expect(stats.workoutDays == 20)
        #expect(stats.isEligibleForAnalysis == false)
    }
}
