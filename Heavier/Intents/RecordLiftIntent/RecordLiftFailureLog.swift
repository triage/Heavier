//
//  RecordLiftFailureLog.swift
//  Heavier
//
//  Records every reason `RecordLiftIntent` fails to save a lift, or degrades on the way.
//

import Foundation
import AppIntents
import FirebaseCrashlytics

/// Logs each way a Siri "record a lift" run fails, so failures can be counted and triaged.
///
/// Every failure goes to two places:
/// - Firebase Analytics, as a `siri_record_failure` event (counts, funnels, BigQuery export).
/// - Crashlytics, as a non-fatal error grouped by `stage` + `reason`, with the details
///   (underlying error, attempt id, what was heard) attached. This is what the daily
///   triage agent reads.
///
/// `outcome` separates runs that ended without a lift (`failed`) from problems the intent
/// worked around and kept going (`recovered`), e.g. the cloud parser being down.
enum RecordLiftFailureLog {

    /// Where in the intent the failure happened.
    enum Stage: String {
        /// Calling `lift_resolve_params` and decoding its response.
        case parse
        /// Re-prompting after the parser said the input was unclear.
        case reprompt
        /// Matching the heard name to a local `Exercise` (incl. disambiguation / create).
        case resolveExercise = "resolve_exercise"
        /// The second cloud round trip, `exercise_resolve_name_v2`.
        case resolveNameCloud = "resolve_name_cloud"
        /// Registering a newly created exercise name with `exercise_add_name`.
        case addExerciseName = "add_exercise_name"
        /// Asking the user for missing reps, sets or weight.
        case requestValues = "request_values"
        /// Building the confirmation from the collected values.
        case buildConfirmation = "build_confirmation"
        /// Asking the user to confirm the lift.
        case confirm
        /// Fetching the recommended next lift / goal.
        case recommendation
        /// Saving the lift to Core Data.
        case save
        /// Building the `LiftEntity` result for Siri.
        case result
    }

    /// Why it failed. Fixed codes so failures group cleanly; details go in `error`.
    enum Reason: String {
        /// `HeavierApp.functions` was nil (Firebase not configured / no auth).
        case functionsUnavailable = "functions_unavailable"
        /// A cloud function threw (network, timeout, server error).
        case cloudError = "cloud_error"
        /// A cloud function answered with something that wasn't the expected dictionary.
        case badResponseShape = "bad_response_shape"
        /// The response dictionary didn't decode into the expected type.
        case decodeError = "decode_error"
        /// The parser still couldn't understand the input after re-prompting.
        case stillUnclear = "still_unclear"
        /// The user picked a disambiguation option that no longer matched an exercise.
        case disambiguationNoMatch = "disambiguation_no_match"
        /// The user declined to create a new exercise, or declined the confirmation.
        case userDeclined = "user_declined"
        /// No exercise could be resolved at all.
        case noExercise = "no_exercise"
        /// A required value (sets / reps / weight / name) was still missing.
        case missingValue = "missing_value"
        /// The weight couldn't be formatted for the confirmation dialog.
        case formatFailed = "format_failed"
        /// `LiftEntity` couldn't be built from the saved lift.
        case entityBuildFailed = "entity_build_failed"
        /// A Siri prompt threw (usually the user cancelled or Siri timed out).
        case promptThrew = "prompt_threw"
        /// `context.save()` threw.
        case saveFailed = "save_failed"
        /// Any other thrown error; see the `error_*` fields.
        case unexpectedError = "unexpected_error"
    }

    enum Outcome: String {
        /// The run ended without recording a lift.
        case failed
        /// The intent worked around it and continued.
        case recovered
    }

    private enum Constants {
        /// Firebase Analytics event name (max 40 characters).
        static let eventName = "siri_record_failure"
        /// Firebase Analytics drops string parameter values longer than 100 characters.
        static let maxAnalyticsValueLength = 100
        /// Crashlytics error domain; the stage is appended so issues group per stage.
        static let crashlyticsDomainPrefix = "RecordLiftIntent"
    }

    /// Logs one failure.
    ///
    /// - Parameters:
    ///   - stage: Where it happened.
    ///   - reason: Why, as a fixed code.
    ///   - outcome: Whether the run ended here or carried on.
    ///   - error: The underlying error, if one was thrown.
    ///   - attemptID: The run's id, to tie several entries from one run together.
    ///   - detail: Extra low-volume context (e.g. which value was missing).
    ///   - heard: What Siri transcribed, to reproduce parsing failures.
    static func log(
        stage: Stage,
        reason: Reason,
        outcome: Outcome = .failed,
        error: Error? = nil,
        attemptID: UUID? = nil,
        detail: String? = nil,
        heard: String? = nil
    ) {
        var fields: [String: String] = [
            "stage": stage.rawValue,
            "reason": reason.rawValue,
            "outcome": outcome.rawValue,
        ]
        if let error {
            let nsError = error as NSError
            fields["error_type"] = String(describing: type(of: error))
            fields["error_domain"] = nsError.domain
            fields["error_code"] = String(nsError.code)
            fields["error_description"] = String(describing: error)
        }
        if let attemptID {
            fields["attempt_id"] = attemptID.uuidString
        }
        if let detail {
            fields["detail"] = detail
        }
        if let heard {
            fields["heard"] = heard
        }

        HeavierAnalytics.sendEvent(
            Constants.eventName,
            properties: fields.mapValues { String($0.prefix(Constants.maxAnalyticsValueLength)) }
        )

        // One Crashlytics issue per stage + reason: the domain carries the stage, the code
        // is stable per reason, and the details ride along in userInfo.
        var userInfo: [String: Any] = fields
        userInfo[NSLocalizedDescriptionKey] = "\(stage.rawValue): \(reason.rawValue)"
        if let error {
            userInfo[NSUnderlyingErrorKey] = error as NSError
        }
        let reported = NSError(
            domain: "\(Constants.crashlyticsDomainPrefix).\(stage.rawValue)",
            code: reason.crashlyticsCode,
            userInfo: userInfo
        )
        Crashlytics.crashlytics().record(error: reported)
    }

    /// Classifies an error thrown out of a step of `perform()` and logs it.
    static func logThrown(
        _ error: Error,
        stage: Stage,
        outcome: Outcome = .failed,
        attemptID: UUID,
        heard: String?
    ) {
        let reason: Reason
        if let intentError = error as? RecordLiftIntentError, intentError == .willNotCreate {
            reason = .userDeclined
        } else if stage == .requestValues || stage == .confirm || stage == .reprompt {
            reason = .promptThrew
        } else if stage == .save {
            reason = .saveFailed
        } else {
            reason = .unexpectedError
        }
        log(stage: stage, reason: reason, outcome: outcome, error: error, attemptID: attemptID, heard: heard)
    }
}

private extension RecordLiftFailureLog.Reason {
    /// Stable Crashlytics error code per reason. Crashlytics groups non-fatals by
    /// domain + code, so these must never be renumbered.
    var crashlyticsCode: Int {
        switch self {
        case .functionsUnavailable: return 1
        case .cloudError: return 2
        case .badResponseShape: return 3
        case .decodeError: return 4
        case .stillUnclear: return 5
        case .disambiguationNoMatch: return 7
        case .userDeclined: return 8
        case .noExercise: return 9
        case .missingValue: return 10
        case .formatFailed: return 11
        case .entityBuildFailed: return 12
        case .promptThrew: return 13
        case .saveFailed: return 14
        case .unexpectedError: return 15
        }
    }
}

/// Tracks which stage `RecordLiftIntent.perform()` is in, so an error thrown out of it
/// can be attributed to the step that threw.
@MainActor
final class RecordLiftStageTracker {
    var stage: RecordLiftFailureLog.Stage = .parse
    /// Set when the failure that ends the run was already logged with a more specific
    /// reason, so the catch-all in `perform()` doesn't log it a second time.
    var failureLogged = false

    /// Logs a run-ending failure at the current stage and marks it logged.
    func fail(_ reason: RecordLiftFailureLog.Reason, attemptID: UUID, detail: String? = nil, heard: String? = nil) {
        RecordLiftFailureLog.log(stage: stage, reason: reason, attemptID: attemptID, detail: detail, heard: heard)
        failureLogged = true
    }
}
