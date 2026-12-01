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
    /// - Parameter attemptID: The Siri run this parse belongs to, for failure logging.
    ///
    /// Returns nil (and logs why with `RecordLiftFailureLog`) when the cloud parse fails;
    /// the intent then falls back to treating the message as an exercise name.
    static func resolveParamsFromInput(
        _ message: String,
        context: NSManagedObjectContext? = nil,
        nameCorrections: [[String: String]] = [],
        pooledSuppressed: [String] = [],
        attemptID: UUID? = nil
    ) async -> ParamsResolved? {
        guard let functions = await HeavierApp.functions else {
            RecordLiftFailureLog.log(stage: .parse, reason: .functionsUnavailable, outcome: .recovered, attemptID: attemptID)
            return nil
        }
        let exerciseDict: [String: Any]
        do {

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

            let preferredLanguage = Locale.preferredLanguages.first ?? "en"
            payload["preferredLanguage"] = preferredLanguage

            let response = try await functions.httpsCallable("lift_resolve_params").call(payload)
            guard let dict = response.data as? [String: Any] else {
                RecordLiftFailureLog.log(
                    stage: .parse,
                    reason: .badResponseShape,
                    outcome: .recovered,
                    attemptID: attemptID,
                    detail: String(describing: type(of: response.data))
                )
                return nil
            }
            exerciseDict = dict
        } catch {
            RecordLiftFailureLog.log(stage: .parse, reason: .cloudError, outcome: .recovered, error: error, attemptID: attemptID)
            return nil
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: exerciseDict, options: [])
            return try JSONDecoder().decode(ParamsResolved.self, from: data)
        } catch {
            RecordLiftFailureLog.log(stage: .parse, reason: .decodeError, outcome: .recovered, error: error, attemptID: attemptID)
            return nil
        }
    }
}

