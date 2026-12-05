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
    static var description: IntentDescription = IntentDescription(LocalizedStringResource("Look up your last lift and today's goal for an exercise"))

    @Parameter(title: LocalizedStringResource("Exercise"), requestValueDialog: IntentDialog(LocalizedStringResource("What exercise do you want to look up?")))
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

        // Learns from mis-heard exercise names, as `RecordLiftIntent` does: this lookup is an
        // attempt, and only becomes "successful" once it finds an exercise the user lifts.
        let corrections = SiriExerciseCorrectionService(context: context)
        // Send any mishearing checks an earlier run queued but couldn't finish.
        Task { await corrections.sendPendingChecks() }
        let attemptID = UUID()
        corrections.recordAttempt(id: attemptID, heardName: searchTerm)

        // Resolve the exercise name
        let resolved = try await resolveExercise(name: searchTerm, context: context, corrections: corrections)
        corrections.recordMatch(id: attemptID, exercise: resolved)
        guard let exercise = resolved else {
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

        // Found an exercise the user lifts: ask whether earlier failed attempts were Siri
        // mishearing it.
        if let exerciseName = exercise.name,
           corrections.recordSuccess(id: attemptID, exerciseName: exerciseName) != nil {
            Task { await corrections.sendPendingChecks() }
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

    /// Resolve the spoken name to an exercise: exact, LLM-assisted and fuzzy matches first;
    /// then a correction learned from earlier mis-heard Siri attempts (see
    /// `SiriExerciseCorrectionService`) if that found nothing or an exercise with no lifts;
    /// then a disambiguation prompt.
    @MainActor
    private func resolveExercise(
        name: String,
        context: NSManagedObjectContext,
        corrections: SiriExerciseCorrectionService
    ) async throws -> Exercise? {
        let matched = await matchWithoutPrompting(
            name: name,
            context: context,
            nameCorrections: corrections.namePayload(),
            pooledSuppressed: corrections.suppressedPooledNames()
        )

        // Siri often mis-hears an exercise as one the user never lifts. If the heard exercise
        // has no lifts (or doesn't exist) and the user corrected this mis-hearing before when
        // recording, look up the exercise they actually record.
        if (matched?.lifts?.count ?? 0) == 0 {
            if let corrected = corrections.correctedExercise(for: [name, matched?.name]),
               corrected != matched {
                HeavierAnalytics.sendEvent("Siri", properties: [
                    "action": "lookup_apply_name_correction",
                    "heard": corrections.appliedCorrection?.heardName ?? name,
                    "name": corrected.name ?? ""
                ])
                return corrected
            }
        }

        if let matched {
            return matched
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

    /// Every match that doesn't prompt the user: exact, LLM-assisted, then local fuzzy.
    /// `nameCorrections` (the user's learned Siri mishearings) go to the LLM resolver.
    @MainActor
    private func matchWithoutPrompting(
        name: String,
        context: NSManagedObjectContext,
        nameCorrections: [[String: String]],
        pooledSuppressed: [String]
    ) async -> Exercise? {
        // Try exact match first
        if let exactMatch = try? Exercise.CoreData.findExactMatch(name: name, caseSensitive: false, context: context) {
            return exactMatch
        }

        // Get recent exercise names for better voice input recognition
        let recentExercises = Lift.CoreData.recentUniqueExerciseNames(context: context)

        // Try LLM-assisted resolution via cloud function with recent exercises context
        do {
            if let functions = HeavierApp.functions {
                var payload: [String: Any] = [
                    "query": name,
                    "recent_exercises": recentExercises,
                    "preferredLanguage": Locale.preferredLanguages.first ?? "en"
                ]
                if !nameCorrections.isEmpty {
                    payload["name_corrections"] = nameCorrections
                }
                // Always sent: it also tells the server this app handles `pooled_correction`.
                payload["pooled_suppressed"] = pooledSuppressed
                let response = try await functions.httpsCallable("exercise_resolve_name_v2").call(payload)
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
        return try? Exercise.CoreData.fuzzyMatch(name: name, context: context)
    }
}
