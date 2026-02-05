//
//  ExerciseLookupIntent.swift
//  Heavier
//
//  Created by Eric Schulte on 1/25/26.
//

import Foundation
import AppIntents
import CoreData

struct ExerciseLookupIntent: AppIntent {

    static var title: LocalizedStringResource = "Lookup an exercise"
    static var description: IntentDescription = IntentDescription(LocalizedStringResource("Look up your last lift and today's goal for an exercise", table: "IntentDialogs", bundle: .forClass(HeavierApp.self)))

    @Parameter(title: "Exercise", requestValueDialog: IntentDialog(LocalizedStringResource("What exercise do you want to look up?", table: "IntentDialogs", bundle: .forClass(HeavierApp.self))))
    var exerciseName: String

    static var parameterSummary: some ParameterSummary {
        Summary("Look up \(\.$exerciseName)")
    }

    static let openAppWhenRun: Bool = false

    var units: String {
        Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = PersistenceController.shared.container.viewContext
        let searchTerm = exerciseName

        HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup", "query": searchTerm])

        // Resolve the exercise name
        guard let exercise = try await resolveExercise(name: searchTerm, context: context) else {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup_complete", "found": false, "reason": "exercise_not_found"])
            return .result(dialog: IntentDialog(stringLiteral: String(localized: "I couldn't find an exercise called \(searchTerm).")))
        }

        // Get lifts from today and the previous day
        let liftsToday = exercise.liftsToday() ?? []
        let (previousDate, liftsOnPreviousDay) = exercise.liftsOnPreviousDay() ?? (nil, [])

        // If no lifts at all, return early
        guard !liftsToday.isEmpty || !liftsOnPreviousDay.isEmpty else {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup_complete", "found": false, "reason": "no_lifts"])
            return .result(dialog: IntentDialog(stringLiteral: String(localized: "You haven't recorded any lifts for \(exercise.name ?? searchTerm) yet.")))
        }

        // Fetch the recommended goal
        var recommended: RecommendedLiftResponse? = nil
        do {
            recommended = try await RecommendedLiftService(exercise: exercise, recommendedLift: nil).fetchRecommendation()
        } catch {
            // Continue without recommendation if it fails
        }

        // Build the response message with grouped lifts
        let message = LiftEntity.buildLookupMessage(
            exerciseName: exercise.name ?? searchTerm,
            liftsToday: liftsToday,
            liftsOnPreviousDay: liftsOnPreviousDay,
            previousDate: previousDate,
            recommended: recommended,
            units: units
        )

        HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup_complete", "found": true, "name": exercise.name ?? ""])
        return .result(dialog: IntentDialog(stringLiteral: message))
    }

    @MainActor
    private func resolveExercise(name: String, context: NSManagedObjectContext) async throws -> Exercise? {
        // Try exact match first
        if let exactMatch = try? Exercise.CoreData.findExactMatch(name: name, caseSensitive: false, context: context) {
            return exactMatch
        }

        // Get recent exercise names for better voice input recognition
        let recentExercises = Lift.CoreData.recentUniqueExerciseNames(context: context)

        // Try LLM-assisted resolution via cloud function with recent exercises context
        do {
            if let functions = HeavierApp.functions {
                let response = try await functions.httpsCallable("exercise_resolve_name_v2").call([
                    "query": name,
                    "recent_exercises": recentExercises,
                    "preferredLanguage": Locale.preferredLanguages.first ?? "en"
                ])
                if let data = response.data as? [String: Any],
                   let matched = data["matched"] as? Bool,
                   matched,
                   let resolvedName = data["name"] as? String,
                   let found = try? Exercise.CoreData.findExactMatch(name: resolvedName, caseSensitive: false, context: context) {
                    return found
                }
            }
        } catch {
            // Continue to local fuzzy match
        }

        // Try local fuzzy match
        if let found = try? Exercise.CoreData.fuzzyMatch(name: name, context: context) {
            return found
        }

        // Search for similar exercises and ask user to disambiguate
        guard let matches = try? context.fetch(Exercise.CoreData.searchFetchRequest(name)) else {
            return nil
        }

        if matches.count > 0 {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup_disambiguate", "name": name])
            let disambiguated = try await $exerciseName.requestDisambiguation(
                among: matches.compactMap { $0.name },
                dialog: IntentDialog(stringLiteral: String(localized: "We found a few exercises matching \(name). Which one?"))
            )
            if let found = try? Exercise.CoreData.findExactMatch(name: disambiguated, caseSensitive: true, context: context) {
                return found
            }
        }

        return nil
    }
}

//@available(iOS 18.0, *)
//struct ExerciseLookupShortcuts: AppShortcutsProvider {
//    static var appShortcuts: [AppShortcut] {
//        AppShortcut(
//            intent: ExerciseLookupIntent(),
//            phrases: [
//                "Lookup in \(.applicationName)",
//                "Look up in \(.applicationName)",
//                "Check \(.applicationName)",
//                "\(.applicationName) lookup",
//                "What should I lift in \(.applicationName)",
//            ],
//            shortTitle: "Lookup exercise",
//            systemImageName: "magnifyingglass"
//        )
//    }
//}
