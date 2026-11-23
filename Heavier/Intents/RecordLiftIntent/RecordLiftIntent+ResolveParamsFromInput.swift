//
//  RecordLiftIntent+ResolveParamsFromInput.swift
//  Heavier
//
//  Created by Eric Schulte on 11/28/24.
//

import Foundation
import AppIntents
import FirebaseCore
import FirebaseFunctions
import CoreData

extension RecordLiftIntent {

    /// - Parameter nameCorrections: The user's learned Siri mishearings
    ///   (`SiriExerciseCorrectionService.namePayload()`), so the parser can map them.
    /// - Parameter exerciseView: Name of the exercise the user has open in the app
    ///   (`ExerciseViewTracker`), a hint for mis-heard names and input that names no exercise.
    static func resolveParamsFromInput(
        _ message: String,
        context: NSManagedObjectContext? = nil,
        nameCorrections: [[String: String]] = [],
        exerciseView: String? = nil
    ) async -> ParamsResolved? {
        do {
            guard let functions = await HeavierApp.functions else {
                return nil
            }

            // Build request payload
            var payload: [String: Any] = ["query": message]

            // Add recent exercise names if context is available
            if let context = context {
                let recentExercises = Lift.CoreData.recentUniqueExerciseNames(context: context, limit: 40)
                if !recentExercises.isEmpty {
                    payload["recent_exercises"] = recentExercises
                }
            }
            if !nameCorrections.isEmpty {
                payload["name_corrections"] = nameCorrections
            }

            if let exerciseView {
                payload["exerciseView"] = exerciseView
            }

            let preferredLanguage = Locale.preferredLanguages.first ?? "en"
            payload["preferredLanguage"] = preferredLanguage

            let response = try await functions.httpsCallable("lift_resolve_params").call(payload)
            guard let exerciseDict = response.data as? [String: Any] else {
                return nil
            }
            let data = try JSONSerialization.data(withJSONObject: exerciseDict, options: [])
            let resolved = try JSONDecoder().decode(ParamsResolved.self, from: data)
            return resolved
        } catch {
            /* noop */
        }
        return nil
    }
}

