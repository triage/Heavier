//
//  ExerciseLookupIntent.swift
//  Heavier
//
//  Created by Eric Schulte on 1/25/26.
//

import Foundation
import AppIntents
import CoreData

@available(iOS 18.0, *)
@AssistantIntent(schema: .journal.search)
struct ExerciseLookupIntent: AppIntent {

    static var title: LocalizedStringResource = "Lookup exercise"
    static var description: IntentDescription = "Look up your last lift and today's goal for an exercise"

    @Parameter(title: "Exercise", description: "The exercise to look up", requestValueDialog: IntentDialog("What exercise do you want to look up?"))
    var criteria: StringSearchCriteria

    static var parameterSummary: some ParameterSummary {
        Summary("Look up \(\.$criteria)")
    }

    static let openAppWhenRun: Bool = false

    var units: String {
        Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LiftEntity?> & ProvidesDialog {
        let context = PersistenceController.shared.container.viewContext
        let searchTerm = String(criteria.term)

        HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup", "query": searchTerm])

        // Resolve the exercise name
        guard let exercise = try await resolveExercise(name: searchTerm, context: context) else {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup_complete", "found": false, "reason": "exercise_not_found"])
            let entity = LiftEntity(failedQuery: searchTerm)
            return .result(value: entity, dialog: IntentDialog(entity.displayRepresentation.title))
        }

        // Get the last lift for this exercise
        guard let lastLift = exercise.lastLift else {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup_complete", "found": false, "reason": "no_lifts"])
            let entity = LiftEntity(failedQuery: exercise.name ?? searchTerm)
            return .result(value: entity, dialog: IntentDialog(entity.displayRepresentation.title))
        }

        // Fetch the recommended goal
        var recommended: RecommendedLiftResponse? = nil
        do {
            recommended = try await RecommendedLiftService(exercise: exercise, recommendedLift: nil).fetchRecommendation()
        } catch {
            // Continue without recommendation if it fails
        }

        // Create the lookup entity with last lift and goal
        if let entity = LiftEntity(
            exercise: exercise,
            lastLift: lastLift,
            recommended: recommended,
            context: .lookup
        ) {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "lookup_complete", "found": true, "name": exercise.name ?? ""])
            return .result(value: entity, dialog: IntentDialog(entity.displayRepresentation.title))
        } else {
            throw AppIntentError.Unrecoverable.unknown
        }
    }

    @MainActor
    private func resolveExercise(name: String, context: NSManagedObjectContext) async throws -> Exercise? {
        // Try exact match first
        if let exactMatch = try? Exercise.CoreData.findExactMatch(name: name, caseSensitive: false, context: context) {
            return exactMatch
        }

        // Try fuzzy match via cloud function
        do {
            if let functions = await HeavierApp.functions {
                let response = try await functions.httpsCallable("exercise_resolve_name").call(["query": name])
                if let resolvedName = response.data as? String,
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
            let disambiguated = try await $criteria.requestDisambiguation(
                among: matches.map { StringSearchCriteria(term: $0.name!) },
                dialog: IntentDialog("We found a few exercises matching \(name). Which one?")
            )
            if let found = try? Exercise.CoreData.findExactMatch(name: String(disambiguated.term), caseSensitive: true, context: context) {
                return found
            }
        }

        return nil
    }
}

@available(iOS 18.0, *)
struct ExerciseLookupShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ExerciseLookupIntent(),
            phrases: [
                "Lookup in \(.applicationName)",
                "Look up in \(.applicationName)",
                "Check \(.applicationName)",
                "\(.applicationName) lookup",
                "What should I lift in \(.applicationName)",
            ],
            shortTitle: "Lookup exercise",
            systemImageName: "magnifyingglass"
        )
    }
}
