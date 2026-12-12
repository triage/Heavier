//
//  SpokenWeightUnitsTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier
import Foundation
import CoreData

struct SpokenWeightUnitsTests {

    private enum Constants {
        /// Allowed float error after a lb/kg round trip
        static let tolerance: Float = 0.001
        /// Allowed error for the Double conversions
        static let doubleTolerance = 0.001
    }

    private func decode(_ json: String) throws -> RecordLiftIntent.ParamsResolved {
        try JSONDecoder().decode(RecordLiftIntent.ParamsResolved.self, from: Data(json.utf8))
    }

    // MARK: - Cloud function codes

    @Test func codesMapToUnits() {
        #expect(Settings.Units(spokenWeightUnitsCode: "kg") == .metric)
        #expect(Settings.Units(spokenWeightUnitsCode: "lb") == .imperial)
        #expect(Settings.Units(spokenWeightUnitsCode: "KG") == .metric)
    }

    @Test func missingOrUnknownCodeIsNil() {
        #expect(Settings.Units(spokenWeightUnitsCode: nil) == nil)
        #expect(Settings.Units(spokenWeightUnitsCode: "stone") == nil)
    }

    @Test func decodesSpokenKilograms() throws {
        let params = try decode(#"{"name": "squat", "weight": 20, "weightUnits": "kg", "reps": 5, "sets": 3}"#)
        #expect(params.spokenUnits == .metric)
    }

    @Test func responseWithoutWeightUnitsHasNoSpokenUnits() throws {
        // Older cloud function deployments don't send weightUnits
        let params = try decode(#"{"name": "squat", "weight": 20, "reps": 5, "sets": 3}"#)
        #expect(params.spokenUnits == nil)
    }

    @Test func unitsWithoutWeightAreIgnored() throws {
        let params = try decode(#"{"name": "squat", "weightUnits": "lb", "reps": 5}"#)
        #expect(params.spokenUnits == nil)
    }

    // MARK: - Conversion

    @Test func kilogramsAreStoredAsIs() {
        #expect(Settings.Units.metric.storedWeight(fromWeight: 20) == 20)
        #expect(Settings.Units.metric.weight(fromStoredWeight: 20) == 20)
    }

    @Test func poundsAreStoredAsKilograms() {
        let stored = Settings.Units.imperial.storedWeight(fromWeight: 220.462)
        #expect(abs(stored - 100) < Constants.tolerance)
        #expect(abs(Settings.Units.imperial.weight(fromStoredWeight: stored) - 220.462) < Constants.tolerance)
    }

    @Test func convertsBetweenUnits() {
        #expect(abs(Settings.Units.imperial.convert(weight: 220.462, to: .metric) - 100) < Constants.doubleTolerance)
        #expect(abs(Settings.Units.metric.convert(weight: 100, to: .imperial) - 220.462) < Constants.doubleTolerance)
        #expect(Settings.Units.metric.convert(weight: 62.5, to: .metric) == 62.5)
    }

    // MARK: - Goal replay

    @Test func goalInSettingUnitsIsSpokenAsIs() {
        let goal = RecommendedLiftResponse(weight: 135, reps: 8, sets: 3, change: nil, reason: nil)
        #expect(RecordLiftIntent.goalWeightDescription(goal, in: .imperial, goalUnits: .imperial) == "135")
    }

    @Test func fractionalGoalInSettingUnitsKeepsItsFraction() {
        let goal = RecommendedLiftResponse(weight: 17.5, reps: 8, sets: 3, change: nil, reason: nil)
        #expect(RecordLiftIntent.goalWeightDescription(goal, in: .imperial, goalUnits: .imperial) == decimal("17", "5"))
    }

    @Test func lookupGoalKeepsItsFraction() {
        // The goal was spoken as Int(weight), which truncated 17.5 to 17
        let goal = RecommendedLiftResponse(weight: 17.5, reps: 8, sets: 3, change: nil, reason: nil)
        let message = LiftEntity.buildLookupMessage(
            exerciseName: "Curl",
            liftsToday: [],
            liftsOnPreviousDay: [],
            previousDate: nil,
            recommended: goal,
            units: Settings.Units.imperial.spokenName
        )
        #expect(message.contains(decimal("17", "5")))
    }

    @Test func bodyweightLookupGoalHasNoWeight() {
        // A goal weight of 0 is a bodyweight exercise: no "at 0 pounds"
        let goal = RecommendedLiftResponse(weight: 0, reps: 12, sets: 3, change: nil, reason: nil)
        let units = Settings.Units.imperial.spokenName
        let message = LiftEntity.buildLookupMessage(
            exerciseName: "Push-up",
            liftsToday: [],
            liftsOnPreviousDay: [],
            previousDate: nil,
            recommended: goal,
            units: units
        )
        #expect(!message.contains(units))
        #expect(message.contains("12"))
    }

    @Test func bodyweightLookupLiftsHaveNoWeight() {
        let context = createContext()
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.sets = 3
        lift.reps = 12
        lift.weight = 0
        lift.timestamp = Date()
        let units = Settings.Units.metric.spokenName
        let message = LiftEntity.buildLookupMessage(
            exerciseName: "Push-up",
            liftsToday: [lift],
            liftsOnPreviousDay: [],
            previousDate: nil,
            recommended: nil,
            units: units
        )
        #expect(!message.contains(units))
        #expect(message.contains("12"))
    }

    @Test func weightedLookupLiftsKeepTheirWeight() {
        let context = createContext()
        let lift = Lift(context: context)
        lift.id = UUID()
        lift.sets = 3
        lift.reps = 8
        lift.weight = 20
        lift.timestamp = Date()
        let units = Settings.Units.metric.spokenName
        let message = LiftEntity.buildLookupMessage(
            exerciseName: "Curl",
            liftsToday: [lift],
            liftsOnPreviousDay: [],
            previousDate: nil,
            recommended: nil,
            units: units
        )
        #expect(message.contains(units))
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

    // MARK: - Lift weights

    @Test func liftWeightKeepsFractionalPounds() {
        // 17.5 lb is stored as kilograms and converted back to 17.4999…; it must be spoken as 17.5, not 18
        let stored = Settings.Units.imperial.storedWeight(fromWeight: 17.5)
        let spoken = Settings.Units.imperial.weight(fromStoredWeight: stored)
        #expect(NumberFormatter.Heavier.liftWeightFormatter.string(from: spoken as NSNumber) == decimal("17", "5"))
    }

    @Test func liftWeightKeepsQuarterKilograms() {
        #expect(NumberFormatter.Heavier.liftWeightFormatter.string(from: 11.25 as NSNumber) == decimal("11", "25"))
    }

    @Test func wholeLiftWeightHasNoFraction() {
        let stored = Settings.Units.imperial.storedWeight(fromWeight: 135)
        let spoken = Settings.Units.imperial.weight(fromStoredWeight: stored)
        #expect(NumberFormatter.Heavier.liftWeightFormatter.string(from: spoken as NSNumber) == "135")
    }

    /// `whole` and `fraction` joined with the current locale's decimal separator, so the
    /// expectations hold whatever locale the tests run in
    private func decimal(_ whole: String, _ fraction: String) -> String {
        "\(whole)\(Locale.current.decimalSeparator ?? ".")\(fraction)"
    }

    @Test func poundGoalIsSpokenInKilograms() {
        // 135 lb ≈ 61.2 kg
        let goal = RecommendedLiftResponse(weight: 135, reps: 8, sets: 3, change: nil, reason: nil)
        #expect(RecordLiftIntent.goalWeightDescription(goal, in: .metric, goalUnits: .imperial) == "61")
    }

    @Test func kilogramGoalIsSpokenInPounds() {
        // 60 kg ≈ 132.3 lb
        let goal = RecommendedLiftResponse(weight: 60, reps: 8, sets: 3, change: nil, reason: nil)
        #expect(RecordLiftIntent.goalWeightDescription(goal, in: .imperial, goalUnits: .metric) == "132")
    }
}
