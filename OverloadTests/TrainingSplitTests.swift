//
//  TrainingSplitTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier
import CoreData

/// Covers the per-day training split sent to movement_type_recommendation,
/// in particular the sets counted per movement type.
struct TrainingSplitTests {

    private enum Constants {
        /// Noon UTC on 2026-09-22: well clear of midnight, since the split
        /// buckets lifts by UTC date.
        static let day = Date(timeIntervalSince1970: 1_790_078_400)
        static let dayKey = "2026-09-22"
        static let secondsPerDay: TimeInterval = 24 * 60 * 60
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

    @discardableResult
    private func createLift(
        context: NSManagedObjectContext,
        movementType: MovementType,
        sets: Int16,
        timestamp: Date = Constants.day
    ) -> Lift {
        let exercise = Exercise(context: context)
        exercise.id = UUID()
        exercise.name = movementType.rawValue
        exercise.movementType = movementType.rawValue
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.exercise = exercise
        lift.sets = sets
        lift.reps = 10
        lift.weight = 50
        lift.timestamp = timestamp
        return lift
    }

    @Test func sumsSetsPerMovementTypeForTheDay() async throws {
        let context = createContext()
        let lifts = [
            createLift(context: context, movementType: .push, sets: 5),
            createLift(context: context, movementType: .push, sets: 4),
            createLift(context: context, movementType: .pull, sets: 1),
            createLift(context: context, movementType: .core, sets: 3),
        ]

        let days = lifts.trainingMovementTypesByDate()

        #expect(days.count == 1)
        #expect(days[0].date == Constants.dayKey)
        #expect(days[0].setsByMovementType == [.push: 9, .pull: 1, .core: 3])
        // One entry per lift is still sent for servers that don't read sets.
        #expect(days[0].movementTypes.sorted { $0.rawValue < $1.rawValue } == [.core, .pull, .push, .push])
    }

    @Test func liftWithZeroSetsCountsAsOneSet() async throws {
        let context = createContext()
        let lifts = [createLift(context: context, movementType: .legs, sets: 0)]

        #expect(lifts.trainingMovementTypesByDate()[0].setsByMovementType == [.legs: 1])
    }

    @Test func unknownMovementTypeIsLeftOutOfSets() async throws {
        let context = createContext()
        let lifts = [
            createLift(context: context, movementType: .unknown, sets: 6),
            createLift(context: context, movementType: .pull, sets: 2),
        ]

        #expect(lifts.trainingMovementTypesByDate()[0].setsByMovementType == [.pull: 2])
    }

    @Test func setsAreKeptPerDay() async throws {
        let context = createContext()
        let previousDay = Constants.day.addingTimeInterval(-Constants.secondsPerDay)
        let lifts = [
            createLift(context: context, movementType: .push, sets: 3),
            createLift(context: context, movementType: .push, sets: 4, timestamp: previousDay),
        ]

        let days = lifts.trainingMovementTypesByDate()

        #expect(days.map(\.setsByMovementType) == [[.push: 3], [.push: 4]])
    }
}
