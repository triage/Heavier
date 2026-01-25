//
//  LiftEntity.swift
//  Heavier
//
//  Created by Eric Schulte on 11/28/24.
//

import Foundation
import AppIntents
import CoreLocation

@available(iOS 18.0, *)
@AssistantEntity(schema: .journal.entry)
struct LiftEntity {
    
    enum Context {
        case record
        case searchFound
        case searchNotFound
        case exerciseNotFound
        case lookup
    }
    
    static var defaultQuery = Query()
    var displayRepresentation: DisplayRepresentation {
        switch context {
        case .record:
            if let message = message {
                return DisplayRepresentation(title: LocalizedStringResource(stringLiteral: String(message.characters)))
            }
        case .searchFound:
            if let weight = weight, let weightFormatted = NumberFormatter.Heavier.weightFormatter.string(from: Lift.localize(weight: weight) as NSNumber) {
                if let reps = reps,
                   let sets = sets,
                   let units = units,
                   let message = message,
                   let entryDate = entryDate
                {
                    let dateFormatted = DateFormatter.Heaver.monthNameFormatter.string(from: entryDate)
                    let message = String(localized: "Your most recent lift of \(String(message.characters)) was on \(dateFormatted). You did \(Lift.setsDescription(Int(sets))) \(reps) with \(weightFormatted) \(units).")
                    return DisplayRepresentation(title: LocalizedStringResource(stringLiteral: message))
                }
            }
        case .searchNotFound:
            if let message = message {
                return DisplayRepresentation(title: LocalizedStringResource("We were unable to find a recent lift for \(message)"))
            }
        case .exerciseNotFound:
            if let query = query {
                return DisplayRepresentation(title: LocalizedStringResource("We were unable to find any lift for \(query)"))
            }
        case .lookup:
            if let message = message {
                return DisplayRepresentation(title: LocalizedStringResource(stringLiteral: String(message.characters)))
            }
        }
        return DisplayRepresentation(title: LocalizedStringResource("Something went wrong"))
    }
    
    let id: UUID
    var title: String?
    var message: AttributedString?
    let sets: Int16?
    let reps: Int16?
    let weight: Float?
    let units: String?
    let context: Context
    let query: String?
    let dailyVolume: Float?
    let previousDate: LiftsOnDateSummary?
    let recommended: RecommendedLiftResponse?

    var mediaItems: [IntentFile]
    var entryDate: Date?
    var location: CLPlacemark?
    
    struct Query: EntityStringQuery {
        func entities(for identifiers: [LiftEntity.ID]) async throws -> [LiftEntity] {
            let request = Exercise.CoreData.matchingIdentifiers(identifiers)
            let context = PersistenceController.shared.container.viewContext
            guard let results = try? context.fetch(request) else {
                return []
            }
            return results.compactMap { LiftEntity(exercise: $0) }
        }
        func entities(matching string: String) async throws -> [LiftEntity] {
            let request = Exercise.CoreData.searchFetchRequest(string)
            let context = PersistenceController.shared.container.viewContext
            guard let results = try? context.fetch(request) else {
                return []
            }
            return results.compactMap { LiftEntity(exercise: $0) }
        }
    }
    
    init(failedQuery: String) {
        id = UUID()
        context = .searchNotFound
        sets = nil
        reps = nil
        units = nil
        weight = nil
        query = failedQuery
        previousDate = nil
        dailyVolume = nil
        recommended = nil
        message = .init(localized: "No lifts found")
        entryDate = nil
        mediaItems = []
    }
    
    init(exercise: Exercise) {
        // Initialize these once, before the if/else
        self.previousDate = nil
        self.dailyVolume = nil
        self.recommended = nil
        self.query = nil
        
        if let lift = exercise.lastLift, let name = exercise.name, let id = lift.id {
            self.id = id
            self.context = .searchFound
            self.reps = lift.reps
            self.sets = lift.sets
            self.weight = lift.weight
            self.units = Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
            self.entryDate = lift.timestamp
            self.message = AttributedString(name)
            self.mediaItems = []
        } else {
            self.id = UUID()
            self.context = .searchNotFound
            self.sets = nil
            self.reps = nil
            self.units = nil
            self.weight = nil
            self.message = .init(localized: "No lifts found")
            self.entryDate = nil
            self.mediaItems = []
        }
    }
    
    init?(lift: Lift, context _context: Context, recommended: RecommendedLiftResponse?) {
        guard let id = lift.id, let exercise = lift.exercise else {
            return nil
        }
        self.id = id

        let liftsToday = exercise.liftsToday()
        dailyVolume = liftsToday?.volume

        if let previousDate = exercise.liftsOnPreviousDay() {
            self.previousDate = LiftsOnDateSummary(date: previousDate.0, volume: previousDate.1.volume)
        } else {
            self.previousDate = nil
        }
        context = _context
        reps = lift.reps
        sets = lift.sets
        weight = lift.weight
        units = Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
        query = nil
        self.recommended = recommended
        entryDate = lift.timestamp
        if let displayRepresentation = RecordLiftIntent.displayRepresentation(lift: lift, recommendedLiftResponse: recommended) {
            message = AttributedString(displayRepresentation)
        } else {
            message = nil
        }
        mediaItems = []
    }

    /// Initializer for lookup intent - returns last lift info and today's goal
    init?(exercise: Exercise, lastLift: Lift, recommended: RecommendedLiftResponse?, context _context: Context) {
        guard _context == .lookup, let id = lastLift.id, let name = exercise.name else {
            return nil
        }
        self.id = id
        
        let liftsToday = exercise.liftsToday()
        
        context = _context
        reps = lastLift.reps
        sets = lastLift.sets
        weight = lastLift.weight
        units = Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
        query = nil
        self.recommended = recommended
        dailyVolume = liftsToday?.volume
        if let previousDate = exercise.liftsOnPreviousDay() {
            self.previousDate = LiftsOnDateSummary(date: previousDate.0, volume: previousDate.1.volume)
        } else {
            previousDate = nil
        }
        entryDate = lastLift.timestamp
        mediaItems = []

        // Build the lookup message
        self.message = AttributedString(LiftEntity.buildLookupMessage(
            exerciseName: name,
            lastLift: lastLift,
            recommended: recommended,
            units: self.units!
        ))
    }

    private static func buildLookupMessage(
        exerciseName: String,
        lastLift: Lift,
        recommended: RecommendedLiftResponse?,
        units: String
    ) -> String {
        var message = ""

        // Last lift info
        if let timestamp = lastLift.timestamp,
           let weightFormatted = NumberFormatter.Heavier.weightFormatter.string(from: Lift.localize(weight: lastLift.weight) as NSNumber) {
            let dateFormatted = DateFormatter.Heaver.monthNameFormatter.string(from: timestamp)
            message = String(localized: "Your last \(exerciseName) was on \(dateFormatted). You did \(Lift.setsDescription(Int(lastLift.sets))) of \(lastLift.reps) at \(weightFormatted) \(units).")
        }

        // Today's goal
        if let recommended = recommended {
            let goalMessage = String(localized: "\nToday's goal: \(recommended.sets) sets of \(recommended.reps) at \(Int(recommended.weight)) \(units).")
            message.append(goalMessage)

            if let reason = recommended.reason, !reason.isEmpty {
                message.append(" \(reason)")
            }
        }

        return message
    }
}

