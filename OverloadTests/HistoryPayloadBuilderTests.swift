//
//  HistoryPayloadBuilderTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-22.
//

import Testing
@testable import Heavier
import CoreData

struct HistoryPayloadBuilderTests {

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

    private func createExercise(
        context: NSManagedObjectContext,
        name: String,
        movementType: String? = nil
    ) -> Exercise {
        let exercise = Exercise(context: context)
        exercise.name = name
        exercise.id = UUID()
        exercise.movementType = movementType
        return exercise
    }

    @discardableResult
    private func createLift(
        context: NSManagedObjectContext,
        exercise: Exercise,
        timestamp: Date,
        sets: Int16 = 3,
        reps: Int16 = 10,
        weight: Float = 100.0,
        notes: String? = nil
    ) -> Lift {
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.exercise = exercise
        lift.sets = sets
        lift.reps = reps
        lift.weight = weight
        lift.timestamp = timestamp
        lift.notes = notes
        return lift
    }

    private var utc: TimeZone {
        TimeZone(identifier: "UTC")!
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func builder(units: Settings.Units = .metric) -> HistoryPayloadBuilder {
        HistoryPayloadBuilder(units: units, timeZone: utc, calendar: calendar)
    }

    private func lifts(in payload: [String: Any]) throws -> [[String: Any]] {
        try #require(payload["lifts"] as? [[String: Any]])
    }

    private func exercises(in payload: [String: Any]) throws -> [[String: Any]] {
        try #require(payload["exercises"] as? [[String: Any]])
    }

    // MARK: - Shape

    @Test func emptyHistoryThrowsRatherThanUploadingNothing() async throws {
        let context = createContext()

        #expect(throws: HistoryPayloadError.self) {
            _ = try builder().payload(context: context)
        }
    }

    @Test func liftsCarryTheFieldsTheServerReads() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat", movementType: "legs")
        createLift(
            context: context,
            exercise: squat,
            timestamp: date(2026, 6, 15, hour: 18),
            sets: 3,
            reps: 8,
            weight: 100.0,
            notes: "felt heavy"
        )

        let payload = try builder().payload(context: context)
        let lift = try #require(try lifts(in: payload).first)

        #expect(lift["day"] as? String == "2026-06-15")
        #expect(lift["ts"] as? String == "2026-06-15T18:00:00Z")
        #expect(lift["sets"] as? Int == 3)
        #expect(lift["reps"] as? Int == 8)
        #expect(lift["notes"] as? String == "felt heavy")
        #expect(lift["exerciseId"] as? String == "ex-\(squat.id!.uuidString)")
    }

    @Test func exercisesCarryTheirMovementType() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat", movementType: "legs")
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 15))

        let payload = try builder().payload(context: context)
        let exercise = try #require(try exercises(in: payload).first)

        #expect(exercise["name"] as? String == "Squat")
        #expect(exercise["movementType"] as? String == "legs")
    }

    @Test func anUnclassifiedExerciseSendsNullRatherThanBeingDropped() async throws {
        let context = createContext()
        let mystery = createExercise(context: context, name: "Farmer Carry", movementType: nil)
        createLift(context: context, exercise: mystery, timestamp: date(2026, 6, 15))

        let payload = try builder().payload(context: context)
        let exercise = try #require(try exercises(in: payload).first)

        #expect(exercise["movementType"] is NSNull)
    }

    // MARK: - The four things that corrupt a report quietly

    @Test func weightsGoOutInDisplayUnits() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        // Core Data stores kilograms whatever the user reads.
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 15), weight: 100.0)

        let metric = try builder(units: .metric).payload(context: context)
        let imperial = try builder(units: .imperial).payload(context: context)

        #expect(metric["units"] as? String == "kg")
        #expect(try #require(lifts(in: metric).first?["weight"] as? Float) == 100.0)

        #expect(imperial["units"] as? String == "lb")
        let pounds = try #require(lifts(in: imperial).first?["weight"] as? Float)
        #expect(abs(pounds - 220.462) < 0.001)
    }

    @Test func bodyweightStaysZeroRatherThanBecomingMissing() async throws {
        let context = createContext()
        let pullup = createExercise(context: context, name: "Pull Up")
        createLift(context: context, exercise: pullup, timestamp: date(2026, 6, 15), weight: 0.0)

        let payload = try builder(units: .imperial).payload(context: context)

        #expect(try #require(lifts(in: payload).first?["weight"] as? Float) == 0.0)
    }

    @Test func oneRowIsASetGroupNotASet() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 15), sets: 3, reps: 10)

        let payload = try builder().payload(context: context)

        #expect(try lifts(in: payload).count == 1)
    }

    @Test func dayIsTheLocalCalendarDayNotUTC() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        // 03:00 UTC on the 16th is still the evening of the 15th in New York.
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 16, hour: 3))

        let newYork = TimeZone(identifier: "America/New_York")!
        var newYorkCalendar = Calendar(identifier: .gregorian)
        newYorkCalendar.timeZone = newYork
        let local = HistoryPayloadBuilder(units: .imperial, timeZone: newYork, calendar: newYorkCalendar)

        let payload = try local.payload(context: context)

        #expect(try #require(lifts(in: payload).first?["day"] as? String) == "2026-06-15")
        #expect(payload["timezone"] as? String == "America/New_York")
    }

    // MARK: - What gets left out

    @Test func onlyExercisesWithLiftsAreIncluded() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        // The app seeds hundreds of these. Sending them presents a catalogue
        // as though it were training history.
        _ = createExercise(context: context, name: "Zercher Squat")
        _ = createExercise(context: context, name: "Jefferson Deadlift")
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 15))

        let payload = try builder().payload(context: context)

        #expect(try exercises(in: payload).count == 1)
    }

    @Test func anExerciseLiftedTwiceAppearsOnce() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 15))
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 17))

        let payload = try builder().payload(context: context)

        #expect(try exercises(in: payload).count == 1)
        #expect(try lifts(in: payload).count == 2)
    }

    // MARK: - Encoding

    @Test func encodedPayloadIsBase64OfGzippedJSON() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: date(2026, 6, 15))

        let encoded = try builder().encodedPayload(context: context)
        let compressed = try #require(Data(base64Encoded: encoded))

        // The server decodes base64, then gunzips. Check the container it will
        // be handed actually announces itself as gzip.
        #expect(Array(compressed.prefix(3)) == [0x1f, 0x8b, 0x08])

        let inflated = try (Data(compressed.dropFirst(10).dropLast(8)) as NSData)
            .decompressed(using: .zlib) as Data
        let decoded = try #require(
            try JSONSerialization.jsonObject(with: inflated) as? [String: Any]
        )

        #expect(decoded["units"] as? String == "kg")
        #expect((decoded["lifts"] as? [[String: Any]])?.count == 1)
    }

    // MARK: - Date interval

    @Test func dateIntervalExportsOnlyLiftsInsideIt() async throws {
        let context = createContext()
        let squat = createExercise(context: context, name: "Squat")
        createLift(context: context, exercise: squat, timestamp: date(2025, 12, 31, hour: 23))
        createLift(context: context, exercise: squat, timestamp: date(2026, 1, 1, hour: 0))
        createLift(context: context, exercise: squat, timestamp: date(2026, 12, 31, hour: 23))
        createLift(context: context, exercise: squat, timestamp: date(2027, 1, 1, hour: 0))
        try context.save()

        let year = DateInterval(start: date(2026, 1, 1, hour: 0), end: date(2027, 1, 1, hour: 0))
        let builder = HistoryPayloadBuilder(units: .metric, timeZone: utc, calendar: calendar, dateInterval: year)
        let days = try lifts(in: try builder.payload(context: context)).compactMap { $0["day"] as? String }

        #expect(days == ["2026-01-01", "2026-12-31"])
    }
}
