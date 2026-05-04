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

private enum Constants {
    /// Maximum number of database exercise matches to send as possible_matches context
    static let possibleMatchesLimit = 10
}

extension RecordLiftIntent {

    static func resolveParamsFromInput(_ message: String, context: NSManagedObjectContext? = nil) async -> ParamsResolved? {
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

                // Add exercises from the database that match words in the voice input
                let matchingExercises = (try? context.fetch(Exercise.CoreData.searchFetchRequest(message)))
                    .map { $0.compactMap { $0.name } } ?? []
                let possibleMatches = Array(matchingExercises.prefix(Constants.possibleMatchesLimit))
                if !possibleMatches.isEmpty {
                    payload["possible_matches"] = possibleMatches
                }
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

