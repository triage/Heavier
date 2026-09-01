//
//  LiftGroupingTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-09-01.
//

import Testing
@testable import Heavier
import CoreData
import Foundation

/// Covers the grouping the exercise history renders for one day. The sections
/// themselves are SwiftUI's job now - `OlderLifts` declares a
/// `SectionedFetchRequest` - so what is left to test is how a day's lifts collapse
/// into the weight and reps entries shown in the row.
struct LiftGroupingTests {

    // MARK: - Test Helpers

    private func createContext() -> NSManagedObjectContext {
        let description = NSPersistentStoreDescription()
        description.url = URL(fileURLWithPath: "/dev/null")
        let container = NSPersistentContainer(name: "Overload")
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
        exercise.name = "Romanian Deadlift"
        exercise.id = UUID()
        return exercise
    }

    private func createLift(
        context: NSManagedObjectContext,
        exercise: Exercise,
        hour: Int,
        sets: Int16 = 1,
        reps: Int16 = 7,
        weight: Float = 25
    ) -> Lift {
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.exercise = exercise
        lift.sets = sets
        lift.reps = reps
        lift.weight = weight
        lift.timestamp = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            year: 2026,
            month: 1,
            day: 5,
            hour: hour
        ).date!
        return lift
    }

    // MARK: - Grouping

    @Test func liftsAtTheSameWeightAndRepsFormOneGroup() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, hour: 9),
            createLift(context: context, exercise: exercise, hour: 10),
            createLift(context: context, exercise: exercise, hour: 11)
        ]

        let groups = lifts.weightAndRepGroups

        #expect(groups.count == 1)
        #expect(groups.first?.count == 3)
    }

    /// The reported case: three sets at one weight, then a fourth at another. The
    /// row has to show both, not just the first group.
    @Test func aLiftAtADifferentWeightAndRepsStartsItsOwnGroup() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, hour: 9),
            createLift(context: context, exercise: exercise, hour: 10),
            createLift(context: context, exercise: exercise, hour: 11),
            createLift(context: context, exercise: exercise, hour: 12, reps: 8, weight: 30)
        ]

        let groups = lifts.weightAndRepGroups

        #expect(groups.count == 2)
        #expect(groups.first?.count == 3)
        #expect(groups.last?.count == 1)
    }

    @Test func sameRepsAtADifferentWeightIsItsOwnGroup() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, hour: 9, weight: 25),
            createLift(context: context, exercise: exercise, hour: 10, weight: 30)
        ]

        #expect(lifts.weightAndRepGroups.count == 2)
    }

    @Test func groupsAreOrderedByWhenTheyWereLastPerformed() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let later = createLift(context: context, exercise: exercise, hour: 12, reps: 8, weight: 30)
        let lifts = [
            later,
            createLift(context: context, exercise: exercise, hour: 9),
            createLift(context: context, exercise: exercise, hour: 10)
        ]

        let groups = lifts.weightAndRepGroups

        #expect(groups.last?.first == later)
    }

    @Test func noLiftsMakeNoGroups() {
        #expect([Lift]().weightAndRepGroups.isEmpty)
    }

    // MARK: - What the row renders

    @Test func aGroupsDescriptionSumsItsSets() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, hour: 9),
            createLift(context: context, exercise: exercise, hour: 10),
            createLift(context: context, exercise: exercise, hour: 11)
        ]

        let description = lifts.weightAndRepGroups.first?.shortDescription(units: .imperial)

        #expect(description?.hasPrefix("3 x 7") == true)
    }

    // MARK: - Day identifiers

    @Test func liftsOnTheSameDayShareADayIdentifier() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let first = createLift(context: context, exercise: exercise, hour: 9)
        let second = createLift(context: context, exercise: exercise, hour: 22)

        #expect(first.dayGroupingIdentifier == second.dayGroupingIdentifier)
    }

    @Test func aLiftWithoutATimestampHasNoDayIdentifier() {
        let context = createContext()
        let lift = Lift(context: context)
        lift.id = UUID()

        #expect(lift.dayGroupingIdentifier == nil)
    }
}
