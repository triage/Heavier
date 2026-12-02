//
//  RecordLiftIntent+ResolveExercise.swift
//  Heavier
//
//  Created by Eric Schulte on 11/28/24.
//

import Foundation
import AppIntents
import CoreData
import FirebaseCore
import FirebaseFunctions

extension RecordLiftIntent {
    /// `nameSource` the cloud reports when it applied one of the user's learned Siri
    /// corrections (`SiriExerciseCorrectionService`).
    static let userCorrectionSource = "user_correction"

    private enum Constants {
        /// Cloud sources we trust without re-checking against `name_original`.
        static let highConfidenceSources: Set<String> = [
            "exact_recent", "exact_vocab", "llm_recent", RecordLiftIntent.userCorrectionSource,
            SiriExerciseCorrectionService.pooledCorrectionSource
        ]
        /// Max local candidates sent to the cloud on the second round-trip.
        static let candidateShortlistLimit = 20
    }

    /// Resolve a cloud-returned exercise name to a local `Exercise`.
    ///
    /// Resolution order:
    ///   1. Exact match on the cloud's `name` (only if `nameSource` is high-confidence).
    ///   2. Exact match on `name_original` (the raw voice extraction).
    ///   3. Token-aware local fuzzy match on `name_original` against the full Exercise table.
    ///   4. Second cloud round-trip: send a token-filtered local shortlist to
    ///      `exercise_resolve_name_v2` so the LLM can map e.g. "bench press" to
    ///      the user's existing "Barbell Bench Press".
    ///   - If steps 1–4 found nothing, or found an exercise with no lifts, a correction
    ///     learned from earlier mis-heard Siri attempts (`corrections`) replaces it.
    ///   5. Disambiguation against `searchFetchRequest` results.
    ///   6. Create-new prompt using `name_original` (NOT the possibly-wrong cloud remap).
    ///
    /// `fuzzyMatchName` is preserved for backwards compatibility with the legacy
    /// fallback call in `perform()` — when true and no high-confidence cloud result
    /// is available, step 4 is exercised.
    ///
    /// `tracker`, when given, is moved to `exercisePrompt` while Siri waits on the user, so
    /// a cancel or an abandoned prompt isn't reported as "Something went wrong".
    static func resolveExercise(
        name _name: String,
        nameOriginal: String? = nil,
        nameSource: String? = nil,
        fuzzyMatchName: Bool,
        context: NSManagedObjectContext,
        resolve: IntentParameter<AttributedString>,
        corrections: SiriExerciseCorrectionService? = nil,
        tracker: RecordLiftStageTracker? = nil
    ) async throws -> Exercise? {
        let cloudName = _name
        let originalName = nameOriginal ?? _name

        let matched = await matchWithoutPrompting(
            cloudName: cloudName,
            originalName: originalName,
            nameSource: nameSource,
            fuzzyMatchName: fuzzyMatchName,
            context: context,
            nameCorrections: corrections?.namePayload() ?? [],
            corrections: corrections
        )

        // Siri often mis-hears an exercise as one the user never lifts. If the heard exercise
        // has no lifts (or doesn't exist) and the user corrected this exact mis-hearing before,
        // use the exercise they ended up recording instead.
        if (matched?.lifts?.count ?? 0) == 0,
           let corrections,
           let corrected = corrections.correctedExercise(
            for: [cloudName, originalName, matched?.name]
           ),
           corrected != matched {
            HeavierAnalytics.sendEvent("Siri", properties: [
                "action": "apply name correction",
                "heard": corrections.appliedCorrection?.heardName ?? originalName,
                "name": corrected.name ?? ""
            ])
            return corrected
        }

        if let matched {
            return matched
        }

        // 5. Disambiguate among partial matches.
        // A thrown error is logged by the caller (RecordLiftFailureLog), tagged resolve_exercise.
        guard let matches = try? context.fetch(Exercise.CoreData.searchFetchRequest(originalName)) else {
            throw AppIntentError.Unrecoverable.entityNotFound
        }

        if matches.count > 0 {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "disambiguate", "name": originalName])
            await tracker?.enter(.exercisePrompt)
            let disambiguated = try await resolve.requestDisambiguation(among: matches.map {
                AttributedString($0.name!)
            }, dialog: IntentDialog(stringLiteral: String(localized: "We found a few results for \(originalName). Which one do you want to use?")))
            if let found = try? Exercise.CoreData.findExactMatch(name: String(disambiguated.characters), caseSensitive: true, context: context) {
                return found
            }
            return nil
        }

        // 6. Offer to create a new exercise under the user's actual words.
        await tracker?.enter(.exercisePrompt)
        let shouldCreate = try await resolve.requestConfirmation(
            for: AttributedString(originalName),
            dialog: IntentDialog(stringLiteral: String(localized: "Create a new exercise for \(originalName)?"))
        )
        HeavierAnalytics.sendEvent("Siri", properties: ["action": "create exercise - confirm", "name": originalName, "created": shouldCreate])
        if shouldCreate {
            let exercise = Exercise(context: context)
            exercise.name = originalName.capitalized
            exercise.id = UUID()
            Task {
                guard let functions = await HeavierApp.functions else {
                    RecordLiftFailureLog.log(stage: .addExerciseName, reason: .functionsUnavailable, outcome: .recovered)
                    return
                }
                do {
                    let _ = try await functions.httpsCallable("exercise_add_name").call(["query": exercise.name!])
                } catch {
                    RecordLiftFailureLog.log(stage: .addExerciseName, reason: .cloudError, outcome: .recovered, error: error)
                }
            }
            return exercise
        } else {
            throw RecordLiftIntentError.willNotCreate
        }
    }

    /// Steps 1–4 of `resolveExercise`: every match that doesn't prompt the user.
    private static func matchWithoutPrompting(
        cloudName: String,
        originalName: String,
        nameSource: String?,
        fuzzyMatchName: Bool,
        context: NSManagedObjectContext,
        nameCorrections: [[String: String]],
        corrections: SiriExerciseCorrectionService?
    ) async -> Exercise? {
        // 1. Exact match on cloud-resolved name when we trust the source.
        if let source = nameSource, Constants.highConfidenceSources.contains(source) {
            if let found = try? Exercise.CoreData.findExactMatch(name: cloudName, caseSensitive: false, context: context) {
                return found
            }
        }

        // 2. Exact match on the raw voice extraction.
        if let found = try? Exercise.CoreData.findExactMatch(name: originalName, caseSensitive: false, context: context) {
            return found
        }
        // Also try the cloud name as an exact match — handles legacy callers
        // that don't pass nameOriginal/nameSource.
        if originalName != cloudName,
           let found = try? Exercise.CoreData.findExactMatch(name: cloudName, caseSensitive: false, context: context) {
            return found
        }

        // 3. Token-aware local fuzzy match on the raw voice extraction.
        if let found = try? Exercise.CoreData.fuzzyMatch(name: originalName, context: context) {
            return found
        }

        // 4. Second round-trip with a token-filtered local shortlist.
        if fuzzyMatchName {
            return await secondRoundTripMatch(
                query: originalName,
                context: context,
                nameCorrections: nameCorrections,
                corrections: corrections
            )
        }
        return nil
    }

    /// Token-filter the full local Exercise list, send up to `candidateShortlistLimit`
    /// names to `exercise_resolve_name_v2`, and accept the response only if it maps to
    /// an existing local Exercise and clears the discriminating-token gate.
    private static func secondRoundTripMatch(
        query: String,
        context: NSManagedObjectContext,
        nameCorrections: [[String: String]],
        corrections: SiriExerciseCorrectionService?
    ) async -> Exercise? {
        let candidates = Exercise.CoreData.tokenFilteredCandidateNames(
            query: query,
            context: context,
            limit: Constants.candidateShortlistLimit
        )
        // A learned correction can resolve a query that shares no words with any local name.
        guard !candidates.isEmpty || !nameCorrections.isEmpty else { return nil }

        guard let functions = await HeavierApp.functions else {
            RecordLiftFailureLog.log(stage: .resolveNameCloud, reason: .functionsUnavailable, outcome: .recovered)
            return nil
        }
        do {
            var payload: [String: Any] = [
                "query": query,
                "recent_exercises": candidates
            ]
            payload["preferredLanguage"] = Locale.preferredLanguages.first ?? "en"
            if !nameCorrections.isEmpty {
                payload["name_corrections"] = nameCorrections
            }
            // Always sent: it also tells the server this app handles `pooled_correction`.
            payload["pooled_suppressed"] = corrections?.suppressedPooledNames() ?? []
            let response = try await functions.httpsCallable("exercise_resolve_name_v2").call(payload)
            guard let dict = response.data as? [String: Any],
                  (dict["matched"] as? Bool) == true,
                  let resolvedName = dict["name"] as? String else {
                return nil
            }
            // A mishearing shares few words with the exercise it meant ("drag curl" for
            // "Leg Curl"), so a learned correction's exercise skips the token gate.
            let correctionTargets = Set(nameCorrections.compactMap { $0["exercise"]?.lowercased() })
            let source = dict["source"] as? String
            let isCorrection = source == RecordLiftIntent.userCorrectionSource
                || source == SiriExerciseCorrectionService.pooledCorrectionSource
                || correctionTargets.contains(resolvedName.lowercased())
            guard isCorrection || ExerciseNameTokens.hasTokenCoverage(query: query, candidate: resolvedName) else {
                return nil
            }
            let found = try? Exercise.CoreData.findExactMatch(name: resolvedName, caseSensitive: false, context: context)
            if found != nil, source == SiriExerciseCorrectionService.pooledCorrectionSource,
               let pooled = dict["pooledCorrection"] as? [String: Any],
               let heard = pooled["heard"] as? String,
               let exercise = pooled["exercise"] as? String {
                corrections?.notePooled(source: source, .init(heard: heard, exercise: exercise))
            }
            return found
        } catch {
            RecordLiftFailureLog.log(stage: .resolveNameCloud, reason: .cloudError, outcome: .recovered, error: error)
            return nil
        }
    }
}
