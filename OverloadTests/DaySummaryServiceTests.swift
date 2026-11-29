//
//  DaySummaryServiceTests.swift
//  HeavierTests
//

import Testing
import CoreData
@testable import Heavier

struct DaySummaryServiceTests {

    // MARK: - Test Helpers

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    /// Noon on the day under test
    private var today: Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
    }

    private func daysAgo(_ days: Int, hour: Int = 12, minute: Int = 0) -> Date {
        let day = calendar.date(byAdding: .day, value: -days, to: today)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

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

    private func exercise(
        _ name: String,
        movementType: MovementType?,
        in context: NSManagedObjectContext
    ) -> Exercise {
        let exercise = Exercise(context: context)
        exercise.id = UUID()
        exercise.name = name
        exercise.movementType = movementType?.rawValue
        return exercise
    }

    @discardableResult
    private func lift(
        _ exercise: Exercise?,
        sets: Int16,
        reps: Int16,
        weight: Float,
        at date: Date,
        in context: NSManagedObjectContext
    ) -> Lift {
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.exercise = exercise
        lift.sets = sets
        lift.reps = reps
        lift.weight = weight
        lift.timestamp = date
        return lift
    }

    private func summary(
        for lifts: [Lift],
        in context: NSManagedObjectContext
    ) throws -> DaySummary? {
        try context.save()
        return DaySummaryService(context: context, calendar: calendar).summary(for: lifts, on: today)
    }

    /// Squat (legs) 3x5 and 2x5 @100, plank (core) 3x1 bodyweight
    private func legsAndCoreDay(in context: NSManagedObjectContext) -> [Lift] {
        let squat = exercise("Squat", movementType: .legs, in: context)
        let plank = exercise("Планка", movementType: .core, in: context)
        return [
            lift(squat, sets: 3, reps: 5, weight: 100, at: today, in: context),
            lift(squat, sets: 2, reps: 5, weight: 100, at: today, in: context),
            lift(plank, sets: 3, reps: 1, weight: 0, at: today, in: context)
        ]
    }

    // MARK: - Counts and movement types

    @Test func countsExercisesSetsRepsAndVolume() throws {
        let context = createContext()
        let result = try #require(try summary(for: legsAndCoreDay(in: context), in: context))

        #expect(result.exerciseCount == 2)
        #expect(result.setCount == 8)
        #expect(result.repCount == 28)
        #expect(result.volumeKg == 2500)
    }

    @Test func allBodyweightDayHasZeroVolume() throws {
        let context = createContext()
        let pullUp = exercise("Klimmzug", movementType: .pull, in: context)
        let lifts = [lift(pullUp, sets: 3, reps: 8, weight: 0, at: today, in: context)]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.volumeKg == 0)
        #expect(result.setCount == 3)
        #expect(result.repCount == 24)
    }

    @Test func slicesBySetsWithPrimaryType() throws {
        let context = createContext()
        let result = try #require(try summary(for: legsAndCoreDay(in: context), in: context))

        #expect(result.movementTypeSlices == [
            .init(movementType: .legs, sets: 5),
            .init(movementType: .core, sets: 3)
        ])
        #expect(result.primaryMovementType == .legs)
    }

    @Test func primaryTieBreaksByAllCasesOrder() throws {
        let context = createContext()
        let lifts = [
            lift(exercise("Row", movementType: .pull, in: context), sets: 3, reps: 5, weight: 50, at: today, in: context),
            lift(exercise("Press", movementType: .push, in: context), sets: 3, reps: 5, weight: 50, at: today, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.primaryMovementType == .push)
        #expect(result.movementTypeSlices.map(\.movementType) == [.push, .pull])
    }

    @Test func missingMovementTypeGroupsAsOther() throws {
        let context = createContext()
        let lifts = [
            lift(exercise("A", movementType: nil, in: context), sets: 4, reps: 5, weight: 50, at: today, in: context),
            lift(exercise("B", movementType: .unknown, in: context), sets: 1, reps: 5, weight: 50, at: today, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.movementTypeSlices == [.init(movementType: .unknown, sets: 5)])
        #expect(result.primaryMovementType == nil)
    }

    @Test func otherSliceSortsLast() throws {
        let context = createContext()
        let lifts = [
            lift(exercise("A", movementType: nil, in: context), sets: 6, reps: 5, weight: 50, at: today, in: context),
            lift(exercise("Squat", movementType: .legs, in: context), sets: 2, reps: 5, weight: 50, at: today, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.movementTypeSlices.map(\.movementType) == [.legs, .unknown])
        #expect(result.primaryMovementType == .legs)
    }

    @Test func skipsLiftsWithoutExercise() throws {
        let context = createContext()
        let squat = exercise("Squat", movementType: .legs, in: context)
        let orphan = lift(nil, sets: 9, reps: 9, weight: 900, at: today, in: context)
        let real = lift(squat, sets: 3, reps: 5, weight: 100, at: today, in: context)

        // The model requires `exercise` on save, so an orphan only ever exists unsaved
        let service = DaySummaryService(context: context, calendar: calendar)
        let result = try #require(service.summary(for: [orphan, real], on: today))

        #expect(result.exerciseCount == 1)
        #expect(result.setCount == 3)
        #expect(result.repCount == 15)
        #expect(result.volumeKg == 1500)
        #expect(service.summary(for: [orphan], on: today) == nil)
    }

    // MARK: - Volume against the last similar day

    private let tolerance = 0.0001

    /// One 1x1 lift of a fresh exercise, so `weight` is the lift's whole volume
    private func single(
        _ movementType: MovementType?,
        volume: Float,
        at date: Date,
        in context: NSManagedObjectContext
    ) -> Lift {
        lift(exercise(UUID().uuidString, movementType: movementType, in: context), sets: 1, reps: 1, weight: volume, at: date, in: context)
    }

    @Test func comparesToMostRecentSameTypeDay() throws {
        let context = createContext()
        let current = single(.legs, volume: 1080, at: today, in: context)
        _ = single(.push, volume: 5000, at: daysAgo(3), in: context)
        _ = single(.legs, volume: 1000, at: daysAgo(7), in: context)
        _ = single(.legs, volume: 500, at: daysAgo(10), in: context)

        let result = try #require(try summary(for: [current], in: context))

        let change = try #require(result.volumeChangeVsLastSimilar)
        #expect(abs(change - 0.08) < tolerance)
    }

    @Test func nilWhenNoEarlierSameTypeDay() throws {
        let context = createContext()
        let current = single(.legs, volume: 1000, at: today, in: context)
        _ = single(.push, volume: 1000, at: daysAgo(2), in: context)

        let result = try #require(try summary(for: [current], in: context))

        #expect(result.volumeChangeVsLastSimilar == nil)
    }

    @Test func includesTheOldestDayInsideLookback() throws {
        let context = createContext()
        let current = single(.legs, volume: 1500, at: today, in: context)
        _ = single(.legs, volume: 1000, at: daysAgo(90, hour: 0), in: context)

        let result = try #require(try summary(for: [current], in: context))

        #expect(result.volumeChangeVsLastSimilar == 0.5)
    }

    @Test func ignoresDaysBeyondLookback() throws {
        let context = createContext()
        let current = single(.legs, volume: 1000, at: today, in: context)
        _ = single(.legs, volume: 1000, at: daysAgo(91, hour: 23, minute: 59), in: context)

        let result = try #require(try summary(for: [current], in: context))

        #expect(result.volumeChangeVsLastSimilar == nil)
    }

    @Test func ignoresSameDayLifts() throws {
        let context = createContext()
        let current = single(.legs, volume: 1000, at: today, in: context)
        _ = single(.legs, volume: 500, at: daysAgo(0, hour: 0), in: context)

        let result = try #require(try summary(for: [current], in: context))

        #expect(result.volumeChangeVsLastSimilar == nil)
    }

    @Test func nilWhenPreviousDayHasZeroVolume() throws {
        let context = createContext()
        let current = single(.legs, volume: 1000, at: today, in: context)
        _ = single(.legs, volume: 0, at: daysAgo(2), in: context)
        _ = single(.legs, volume: 500, at: daysAgo(4), in: context)

        let result = try #require(try summary(for: [current], in: context))

        #expect(result.volumeChangeVsLastSimilar == nil)
    }

    @Test func nilWhenTodayHasZeroVolume() throws {
        let context = createContext()
        let current = single(.legs, volume: 0, at: today, in: context)
        _ = single(.legs, volume: 500, at: daysAgo(2), in: context)

        let result = try #require(try summary(for: [current], in: context))

        #expect(result.volumeChangeVsLastSimilar == nil)
    }

    @Test func nilWhenTodayHasNoPrimaryType() throws {
        let context = createContext()
        let current = single(nil, volume: 1000, at: today, in: context)
        _ = single(nil, volume: 500, at: daysAgo(2), in: context)

        let result = try #require(try summary(for: [current], in: context))

        #expect(result.volumeChangeVsLastSimilar == nil)
    }

    @Test func groupsLateNightLiftIntoItsDay() throws {
        let context = createContext()
        let current = single(.legs, volume: 1200, at: today, in: context)
        _ = single(.legs, volume: 1000, at: daysAgo(1, hour: 23, minute: 50), in: context)
        // Would win if the 23:50 lift were grouped into any other day
        _ = single(.legs, volume: 400, at: daysAgo(2), in: context)

        let result = try #require(try summary(for: [current], in: context))

        let change = try #require(result.volumeChangeVsLastSimilar)
        #expect(abs(change - 0.2) < tolerance)
    }

    // MARK: - New bests

    @Test func countsExerciseThatBeatsPreviousMax() throws {
        let context = createContext()
        let squat = exercise("Squat", movementType: .legs, in: context)
        let bench = exercise("Bankdrücken", movementType: .push, in: context)
        lift(squat, sets: 1, reps: 5, weight: 100, at: daysAgo(3), in: context)
        lift(bench, sets: 1, reps: 5, weight: 80, at: daysAgo(3), in: context)
        let lifts = [
            lift(squat, sets: 1, reps: 5, weight: 90, at: today, in: context),
            lift(squat, sets: 1, reps: 1, weight: 105, at: today, in: context),
            lift(bench, sets: 1, reps: 5, weight: 80, at: today, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.newBestCount == 1)
    }

    @Test func bestMustBeatDaysOlderThanTheSimilarDayLookback() throws {
        let context = createContext()
        let squat = exercise("Squat", movementType: .legs, in: context)
        lift(squat, sets: 1, reps: 5, weight: 200, at: daysAgo(400), in: context)
        lift(squat, sets: 1, reps: 5, weight: 100, at: daysAgo(3), in: context)
        let lifts = [lift(squat, sets: 1, reps: 5, weight: 150, at: today, in: context)]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.newBestCount == 0)
    }

    @Test func firstTimeExerciseIsNotABest() throws {
        let context = createContext()
        let deadlift = exercise("Peso muerto", movementType: .pull, in: context)
        let lifts = [lift(deadlift, sets: 1, reps: 5, weight: 140, at: today, in: context)]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.newBestCount == 0)
    }

    @Test func sameDayEarlierSetIsNotHistory() throws {
        let context = createContext()
        let squat = exercise("Squat", movementType: .legs, in: context)
        let lifts = [
            lift(squat, sets: 1, reps: 5, weight: 100, at: daysAgo(0, hour: 0), in: context),
            lift(squat, sets: 1, reps: 5, weight: 110, at: today, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.newBestCount == 0)
    }

    @Test func bodyweightIsIgnored() throws {
        let context = createContext()
        let pullUp = exercise("懸垂", movementType: .pull, in: context)
        lift(pullUp, sets: 3, reps: 8, weight: 0, at: daysAgo(3), in: context)
        let lifts = [lift(pullUp, sets: 3, reps: 10, weight: 0, at: today, in: context)]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.newBestCount == 0)
    }

    // MARK: - The day's lifts

    /// The day's fetch includes the next midnight, so the service has to draw the line
    @Test func excludesALiftAtTheNextMidnight() throws {
        let context = createContext()
        let squat = exercise("Squat", movementType: .legs, in: context)
        let bench = exercise("Bench", movementType: .push, in: context)
        lift(bench, sets: 1, reps: 5, weight: 50, at: daysAgo(3), in: context)
        let lifts = [
            lift(squat, sets: 1, reps: 5, weight: 100, at: daysAgo(0, hour: 0), in: context),
            lift(squat, sets: 2, reps: 5, weight: 100, at: daysAgo(0, hour: 23, minute: 59), in: context),
            // Would add an exercise, a best, and take over as the primary type
            lift(bench, sets: 9, reps: 5, weight: 60, at: daysAgo(-1, hour: 0), in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.exerciseCount == 1)
        #expect(result.setCount == 3)
        #expect(result.repCount == 15)
        #expect(result.volumeKg == 1500)
        #expect(result.movementTypeSlices == [.init(movementType: .legs, sets: 3)])
        #expect(result.primaryMovementType == .legs)
        #expect(result.newBestCount == 0)
    }

    @Test func noSummaryWhenTheOnlyLiftIsAtTheNextMidnight() throws {
        let context = createContext()
        let squat = exercise("Squat", movementType: .legs, in: context)
        let lifts = [lift(squat, sets: 1, reps: 5, weight: 100, at: daysAgo(-1, hour: 0), in: context)]

        #expect(try summary(for: lifts, in: context) == nil)
    }

    // MARK: - Muscles

    private func tagged(
        _ muscles: String?,
        movementType: MovementType?,
        sets: Int16,
        in context: NSManagedObjectContext
    ) -> Lift {
        let tagged = exercise(UUID().uuidString, movementType: movementType, in: context)
        tagged.muscles = muscles
        return lift(tagged, sets: sets, reps: 5, weight: 50, at: today, in: context)
    }

    @Test func setsCountTowardEachMuscleMostFirst() throws {
        let context = createContext()
        let lifts = [
            tagged("quads,glutes", movementType: .legs, sets: 5, in: context),
            tagged("hamstrings,glutes", movementType: .legs, sets: 3, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.muscleSets == [
            .init(muscle: .glutes, sets: 8),
            .init(muscle: .quads, sets: 5),
            .init(muscle: .hamstrings, sets: 3)
        ])
    }

    @Test func missedMusclesCoverEveryTrainedType() throws {
        let context = createContext()
        let lifts = [
            tagged("quads,hamstrings,glutes,calves", movementType: .legs, sets: 5, in: context),
            tagged("abs", movementType: .core, sets: 2, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.missedMuscles == [.lowerBack, .obliques, .adductors, .abductors])
    }

    /// A gap that is only missing data must not be claimed
    @Test(arguments: [nil, "", "not_a_muscle"])
    func untaggedExerciseHidesMissedMuscles(muscles: String?) throws {
        let context = createContext()
        let lifts = [
            tagged("quads", movementType: .legs, sets: 5, in: context),
            tagged(muscles, movementType: .legs, sets: 3, in: context)
        ]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.muscleSets == [.init(muscle: .quads, sets: 5)])
        #expect(result.missedMuscles.isEmpty)
    }

    @Test func otherTypeAddsMusclesButExpectsNone() throws {
        let context = createContext()
        let lifts = [tagged("forearms", movementType: nil, sets: 3, in: context)]

        let result = try #require(try summary(for: lifts, in: context))

        #expect(result.muscleSets == [.init(muscle: .forearms, sets: 3)])
        #expect(result.missedMuscles.isEmpty)
    }

    /// The codes the server's `exercise_resolve_muscles` answers with
    @Test func muscleCodesMatchTheServer() {
        #expect(Muscle.allCases.map(\.rawValue) == [
            "chest", "front_delts", "side_delts", "rear_delts", "triceps", "biceps", "forearms",
            "lats", "upper_back", "traps", "lower_back", "abs", "obliques",
            "quads", "hamstrings", "glutes", "adductors", "abductors", "calves"
        ])
    }

    @Test func storesOnlyKnownCodes() {
        #expect(Muscle.stored(codes: ["lats", "wings", "biceps"]) == "lats,biceps")
        #expect(Muscle.stored(codes: ["wings"]) == nil)
        #expect(Muscle.stored(codes: []) == nil)
    }

    // MARK: - Model migration

    @Test func model11MigratesLightweightToTheCurrentModel() throws {
        let momd = try #require(Bundle(for: Exercise.self).url(forResource: "Overload", withExtension: "momd"))
        let old = try #require(NSManagedObjectModel(contentsOf: momd.appendingPathComponent("Overload 11.mom")))

        // Throws when Core Data can't migrate the store by itself, which is what launch relies on
        _ = try NSMappingModel.inferredMappingModel(forSourceModel: old, destinationModel: sharedCoreDataTestModel)
        #expect(sharedCoreDataTestModel.entitiesByName["Exercise"]?.attributesByName["muscles"]?.isOptional == true)
    }
}
