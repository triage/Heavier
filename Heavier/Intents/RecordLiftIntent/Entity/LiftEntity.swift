//
//  LiftEntity.swift
//  Heavier
//
//  Created by Eric Schulte on 11/28/24.
//

import Foundation
import AppIntents
import CoreLocation

@AppEntity(schema: .journal.entry)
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
            if let weight = weight, let weightFormatted = NumberFormatter.Heavier.liftWeightFormatter.string(from: Lift.localize(weight: weight) as NSNumber) {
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
    
    /// - Parameters:
    ///   - units: The unit to speak weights in; Siri passes the unit the lift was spoken in.
    ///   - goalProgress: Today's progress toward `recommended`; judged locally when nil.
    init?(lift: Lift, context _context: Context, recommended: RecommendedLiftResponse?, units recordedUnits: Settings.Units = Settings().units, goalProgress: GoalProgress? = nil) {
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
        units = recordedUnits.spokenName
        query = nil
        self.recommended = recommended
        entryDate = lift.timestamp
        if let displayRepresentation = RecordLiftIntent.displayRepresentation(lift: lift, recommendedLiftResponse: recommended, units: recordedUnits, goalProgress: goalProgress) {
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
        let liftsToday = exercise.liftsToday() ?? []
        let (previousDayDate, liftsOnPreviousDay) = exercise.liftsOnPreviousDay() ?? (nil, [])

        self.id = id
        context = _context
        reps = lastLift.reps
        sets = lastLift.sets
        weight = lastLift.weight
        units = Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
        query = nil
        dailyVolume = liftsToday.volume

        if let previousDayDate = previousDayDate {
            self.previousDate = LiftsOnDateSummary(date: previousDayDate, volume: liftsOnPreviousDay.volume)
        } else {
            self.previousDate = nil
        }
        self.recommended = recommended
        self.entryDate = lastLift.timestamp
        self.mediaItems = []

        // Build the lookup message
        self.message = AttributedString(LiftEntity.buildLookupMessage(
            exerciseName: name,
            liftsToday: liftsToday,
            liftsOnPreviousDay: liftsOnPreviousDay,
            previousDate: previousDayDate,
            recommended: recommended,
            units: self.units!
        ))
    }

    static func buildLookupMessage(
        exerciseName: String,
        liftsToday: [Lift],
        liftsOnPreviousDay: [Lift],
        previousDate: Date?,
        recommended: RecommendedLiftResponse?,
        units: String
    ) -> String {
        var message = ""

        // Format previous day lifts
        if !liftsOnPreviousDay.isEmpty, let previousDate = previousDate {
            let dateFormatted = DateFormatter.Heaver.monthDayFormatter.string(from: previousDate)
            let groupedPrevious = liftsOnPreviousDay.groupedByWeightAndReps
            let groupSummaries = formatGroupedLifts(groupedPrevious, units: units)
            message = String(localized: "On \(dateFormatted), you did \(exerciseName): \(groupSummaries).")
        }

        // Format today's lifts if any
        if !liftsToday.isEmpty {
            let groupedToday = liftsToday.groupedByWeightAndReps
            let groupSummaries = formatGroupedLifts(groupedToday, units: units)
            if message.isEmpty {
                message = String(localized: "Today you did \(exerciseName): \(groupSummaries).")
            } else {
                message.append(String(localized: " Today you did: \(groupSummaries)."))
            }
        }

        // Today's goal
        if let recommended = recommended, recommended.weight == 0 {
            // A goal weight of 0 is a bodyweight exercise: speak sets and reps only, not "at 0 pounds"
            let goalMessage = String(
                localized: " Today's goal is \(recommended.sets) sets of \(recommended.reps) reps.",
                comment: "Part of the lookup message that includes today's recommended goal for a bodyweight exercise (no weight). The first argument is the recommended number of sets. The second argument is the recommended number of reps."
            )
            message.append(goalMessage)
        } else if let recommended = recommended {
            // The goal comes back in the user's unit setting; keep its fraction (17.5 lb), don't truncate it
            let goalWeight = NumberFormatter.Heavier.liftWeightFormatter.string(from: recommended.weight as NSNumber) ?? "\(recommended.weight)"
            let goalMessage = String(
                localized: " Today's goal is \(recommended.sets) sets of \(recommended.reps) at \(goalWeight) \(units).",
                comment: "Part of the lookup message that includes today's recommended lift goal. The first argument is the recommended number of sets. The second argument is the recommended number of reps. The third argument is the recommended weight, already formatted for the user's locale (e.g. 17.5). The fourth argument is the units of measurement."
            )
            message.append(goalMessage)
        }

        return message
    }

    private static func formatGroupedLifts(_ grouped: [String: [Lift]], units: String) -> String {
        // Sort groups by the most recent lift in each group
        let sortedGroups = grouped.sorted { group1, group2 in
            let mostRecent1 = group1.value.compactMap { $0.timestamp }.max() ?? .distantPast
            let mostRecent2 = group2.value.compactMap { $0.timestamp }.max() ?? .distantPast
            return mostRecent1 > mostRecent2
        }

        return sortedGroups.map { _, lifts in
            guard let firstLift = lifts.first else { return "" }
            let totalSets = lifts.reduce(0) { $0 + Int($1.sets) }
            let reps = Int(firstLift.reps)
            guard !firstLift.isBodyweight else {
                // Bodyweight: speak sets and reps only, not "at 0 pounds"
                return String(
                    localized: "\(Lift.setsDescription(totalSets)) of \(reps) reps",
                    comment: "One group of identical bodyweight lifts (no weight) in the Siri lookup message, e.g. \"3 sets of 12 reps\". The first argument is the number of sets, already worded (e.g. \"3 sets\"). The second argument is the reps per set."
                )
            }
            let localizedWeight = Lift.localize(weight: firstLift.weight)
            let weightFormatted = NumberFormatter.Heavier.liftWeightFormatter.string(from: localizedWeight as NSNumber) ?? "\(localizedWeight)"
            return String(
                localized: "\(Lift.setsDescription(totalSets)) of \(reps) at \(weightFormatted) \(units)",
                comment: "One group of identical lifts in the Siri lookup message, e.g. \"3 sets of 8 at 17.5 pounds\". The first argument is the number of sets, already worded (e.g. \"3 sets\"). The second argument is the reps per set. The third argument is the weight, already formatted for the user's locale. The fourth argument is the units of measurement."
            )
        }.joined(separator: ", ")
    }
}

