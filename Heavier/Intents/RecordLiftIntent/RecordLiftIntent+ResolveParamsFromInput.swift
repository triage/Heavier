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
    /// - Parameter pooledSuppressed: Heard names whose pooled correction the user rejected
    ///   (`SiriExerciseCorrectionService.suppressedPooledNames()`). Always sent, even empty: it also
    ///   tells the server this app handles `pooled_correction`.
    /// - Parameter recentlyViewedExercise: The exercise the user just had open in the app
    ///   (`RecentlyViewedExerciseService`), a hint for a misheard exercise name.
    static func resolveParamsFromInput(
        _ message: String,
        context: NSManagedObjectContext? = nil,
        nameCorrections: [[String: String]] = [],
        pooledSuppressed: [String] = [],
        recentlyViewedExercise: String? = nil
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
            payload["pooled_suppressed"] = pooledSuppressed
            if let recentlyViewedExercise {
                payload["recently_viewed_exercise"] = recentlyViewedExercise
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

