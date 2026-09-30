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

    // MARK: - The reported split

    /// Ten sets at one weight and reps, then one of them edited down to 9 reps.
    /// The row has to resplit into 9 x 10 and 1 x 9.
    @Test func editingOneLiftsRepsSplitsTheGroup() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = (0..<10).map { index in
            createLift(context: context, exercise: exercise, hour: index, reps: 10, weight: 45)
        }

        #expect(lifts.weightAndRepGroups.count == 1)

        lifts.last?.reps = 9
        let groups = lifts.weightAndRepGroups

        #expect(groups.count == 2)
        #expect(groups.map(\.count).sorted() == [1, 9])
        let descriptions = groups.compactMap { $0.shortDescription(units: .imperial) }
        #expect(descriptions.contains { $0.hasPrefix("9 x 10") })
        #expect(descriptions.contains { $0.hasPrefix("1 x 9") })
    }

    // MARK: - Row identity

    /// The row is handed managed object references, so only a value derived from
    /// their attributes tells SwiftUI that an edit changed what it should draw.
    @Test func editingALiftsRepsChangesTheRowIdentifier() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let edited = createLift(context: context, exercise: exercise, hour: 9)
        let lifts = [edited, createLift(context: context, exercise: exercise, hour: 10)]

        let before = lifts.dayRowIdentifier
        edited.reps = 9

        #expect(lifts.dayRowIdentifier != before)
    }

    @Test func editingALiftsWeightChangesTheRowIdentifier() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let edited = createLift(context: context, exercise: exercise, hour: 9)
        let lifts = [edited]

        let before = lifts.dayRowIdentifier
        edited.weight = 50

        #expect(lifts.dayRowIdentifier != before)
    }

    @Test func editingALiftsSetsChangesTheRowIdentifier() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let edited = createLift(context: context, exercise: exercise, hour: 9)
        let lifts = [edited]

        let before = lifts.dayRowIdentifier
        edited.sets = 3

        #expect(lifts.dayRowIdentifier != before)
    }

    /// Notes are drawn by `GroupedLiftsOnDay`, so they belong to the row's identity
    /// too - `identifiableHashValue` leaves them out, which is why this does not
    /// reuse it.
    @Test func editingALiftsNotesChangesTheRowIdentifier() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let edited = createLift(context: context, exercise: exercise, hour: 9)
        let lifts = [edited]

        let before = lifts.dayRowIdentifier
        edited.notes = "Belt on"

        #expect(lifts.dayRowIdentifier != before)
    }

    @Test func anUntouchedDayKeepsItsRowIdentifier() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, hour: 9),
            createLift(context: context, exercise: exercise, hour: 10)
        ]

        #expect(lifts.dayRowIdentifier == lifts.dayRowIdentifier)
    }

    @Test func addingALiftToTheDayChangesTheRowIdentifier() {
        let context = createContext()
        let exercise = createExercise(context: context)
        var lifts = [createLift(context: context, exercise: exercise, hour: 9)]

        let before = lifts.dayRowIdentifier
        lifts.append(createLift(context: context, exercise: exercise, hour: 10))

        #expect(lifts.dayRowIdentifier != before)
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
