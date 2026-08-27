//
//  LiftsSectionTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-27.
//

import Testing
@testable import Heavier
import CoreData
import Foundation

struct LiftsSectionTests {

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

    private func createExercise(context: NSManagedObjectContext, name: String = "Romanian Deadlift") -> Exercise {
        let exercise = Exercise(context: context)
        exercise.name = name
        exercise.id = UUID()
        return exercise
    }

    @discardableResult private func createLift(
        context: NSManagedObjectContext,
        exercise: Exercise,
        timestamp: Date,
        sets: Int16 = 1,
        reps: Int16 = 10,
        weight: Float = 100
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
        calendar.timeZone = .current
        return calendar
    }

    private func date(day: Int, hour: Int) -> Date {
        DateComponents(calendar: calendar, year: 2026, month: 1, day: day, hour: hour).date!
    }

    private let dayKeyPath = "dayGroupingIdentifier"

    // MARK: - Grouping by day

    @Test func liftsOnTheSameDayCollapseIntoOneSection() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 9)),
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 11))
        ]

        let sections = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        #expect(sections.count == 1)
        #expect(sections.first?.numberOfObjects == 2)
    }

    @Test func liftsOnDifferentDaysBecomeSeparateSections() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, timestamp: date(day: 6, hour: 9)),
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 9)),
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 11))
        ]

        let sections = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        #expect(sections.count == 2)
        #expect(sections.first?.numberOfObjects == 1)
        #expect(sections.last?.numberOfObjects == 2)
    }

    @Test func sectionsKeepTheOrderTheLiftsArrivedIn() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let newest = date(day: 6, hour: 9)
        let lifts = [
            createLift(context: context, exercise: exercise, timestamp: newest),
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 9))
        ]

        let sections = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        #expect(sections.first?.lifts?.first?.timestamp == newest)
    }

    @Test func liftsWithoutAnExerciseAreSkipped() {
        let context = createContext()
        let orphan = Lift(context: context)
        orphan.id = UUID()
        orphan.timestamp = date(day: 5, hour: 9)

        let sections = LiftsSection.sections(lifts: [orphan], sectionNameKeyPath: dayKeyPath)

        #expect(sections.isEmpty)
    }

    // MARK: - Newly added lifts

    /// The regression this guards: a lift saved for a day the exercise already had
    /// lifts on has to land in that day's existing section, and has to change the
    /// section's identity so the list redraws the row.
    @Test func aLiftAddedToAnExistingDayJoinsThatDaysSection() {
        let context = createContext()
        let exercise = createExercise(context: context)
        var lifts = [
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 9)),
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 10))
        ]

        let before = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        lifts.append(createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 11)))
        let after = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        #expect(after.count == 1)
        #expect(after.first?.numberOfObjects == 3)
        #expect(before.first?.id != after.first?.id)
    }

    @Test func aLiftAddedToAnExistingDayJoinsItsWeightAndRepsGroup() {
        let context = createContext()
        let exercise = createExercise(context: context)
        var lifts = [
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 9)),
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 10))
        ]
        lifts.append(createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 11)))

        let sections = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        #expect(sections.first?.groups?.count == 1)
        #expect(sections.first?.groups?.first?.count == 3)
    }

    @Test func aLiftAtADifferentWeightStartsItsOwnGroup() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let lifts = [
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 9), weight: 100),
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 10), weight: 110)
        ]

        let sections = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        #expect(sections.count == 1)
        #expect(sections.first?.groups?.count == 2)
    }

    /// Editing a lift already in a section has to change that section's identity,
    /// otherwise the list has no reason to redraw the day's row.
    @Test func editingALiftsWeightChangesItsSectionsIdentity() {
        let context = createContext()
        let exercise = createExercise(context: context)
        let edited = createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 9), weight: 100)
        let lifts = [
            edited,
            createLift(context: context, exercise: exercise, timestamp: date(day: 5, hour: 10), weight: 100)
        ]

        let before = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)
        edited.weight = 110
        let after = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: dayKeyPath)

        #expect(before.first?.id != after.first?.id)
        #expect(after.first?.groups?.count == 2)
    }

    // MARK: - Grouping by exercise

    @Test func sectioningByExerciseSplitsOnTheExercisesId() {
        let context = createContext()
        let squat = createExercise(context: context, name: "Front Squat")
        let deadlift = createExercise(context: context, name: "Romanian Deadlift")
        let lifts = [
            createLift(context: context, exercise: squat, timestamp: date(day: 5, hour: 9)),
            createLift(context: context, exercise: squat, timestamp: date(day: 5, hour: 10)),
            createLift(context: context, exercise: deadlift, timestamp: date(day: 5, hour: 11))
        ]

        let sections = LiftsSection.sections(
            lifts: lifts,
            sectionNameKeyPath: Lift.CoreData.KeyPath.exerciseId
        )

        #expect(sections.count == 2)
        #expect(sections.first?.exercise == squat)
        #expect(sections.last?.exercise == deadlift)
    }
}
