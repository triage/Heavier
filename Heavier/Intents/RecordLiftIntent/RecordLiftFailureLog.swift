//
//  RecordLiftFailureLog.swift
//  Heavier
//
//  Records why `RecordLiftIntent` fails, focused on Siri's "Something went wrong".
//

import Foundation
import AppIntents
import FirebaseCrashlytics

/// Logs the ways a Siri "record a lift" run fails.
///
/// The focus is Siri's "Something went wrong": an error thrown out of the intent, or the
/// run being killed partway through (a Siri timeout or a crash), which no `catch` sees.
/// Those go to **Crashlytics** as non-fatals, one issue per stage + reason, with the
/// underlying error, attempt id, elapsed time and what was heard attached.
///
/// Everything (including the less important cases: a prompt throwing because the user
/// cancelled, a run abandoned while Siri waited on the user, and problems the intent worked
/// around) also goes to **Analytics** as `siri_record_failure`, for counts.
///
/// Not logged at all: the user declining, re-prompts for reps/sets/weight, and the parser
/// not understanding the input. Those are normal conversation, not failures.
enum RecordLiftFailureLog {

    /// Where in the intent the failure happened.
    enum Stage: String, Codable {
        /// Calling `lift_resolve_params` and decoding its response.
        case parse
        /// Waiting on the user after the parser said the input was unclear.
        case reprompt
        /// Matching the heard name to a local `Exercise` (local and cloud lookups).
        case resolveExercise = "resolve_exercise"
        /// Waiting on the user to pick among matches or confirm creating an exercise.
        case exercisePrompt = "exercise_prompt"
        /// The second cloud round trip, `exercise_resolve_name_v2`.
        case resolveNameCloud = "resolve_name_cloud"
        /// Registering a newly created exercise name with `exercise_add_name`.
        case addExerciseName = "add_exercise_name"
        /// Waiting on the user for missing reps, sets or weight.
        case requestValues = "request_values"
        /// Building the confirmation from the collected values.
        case buildConfirmation = "build_confirmation"
        /// Waiting on the user to confirm the lift.
        case confirm
        /// Fetching the recommended next lift / goal.
        case recommendation
        /// Saving the lift to Core Data.
        case save
        /// Building the `LiftEntity` result for Siri.
        case result

        /// Whether the intent is waiting on the user's reply in this stage. An error or an
        /// interruption here is almost always the user cancelling or walking away, not
        /// "Something went wrong".
        var isWaitingOnUser: Bool {
            switch self {
            case .reprompt, .exercisePrompt, .requestValues, .confirm:
                return true
            default:
                return false
            }
        }
    }

    /// Why it failed. Fixed codes so failures group cleanly; details go in the error fields.
    enum Reason: String {
        /// `HeavierApp.functions` was nil (Firebase not configured / no auth).
        case functionsUnavailable = "functions_unavailable"
        /// A cloud function threw (network, timeout, server error).
        case cloudError = "cloud_error"
        /// A cloud function answered with something that wasn't the expected dictionary.
        case badResponseShape = "bad_response_shape"
        /// The response dictionary didn't decode into the expected type.
        case decodeError = "decode_error"
        /// No exercise could be resolved at all.
        case noExercise = "no_exercise"
        /// A required value (sets / reps / weight / name) was still missing.
        case missingValue = "missing_value"
        /// The weight couldn't be formatted for the confirmation dialog.
        case formatFailed = "format_failed"
        /// `LiftEntity` couldn't be built from the saved lift.
        case entityBuildFailed = "entity_build_failed"
        /// A Siri prompt threw. Usually the user cancelling; see the error fields.
        case promptThrew = "prompt_threw"
        /// `context.save()` threw.
        case saveFailed = "save_failed"
        /// Any other thrown error; see the error fields.
        case unexpectedError = "unexpected_error"
        /// The run started but never reached an end the code saw: Siri timed it out or
        /// the process was killed. Logged on the next run.
        case interrupted

        /// Stable Crashlytics error code. Crashlytics groups non-fatals by domain + code,
        /// so once shipped these must never be renumbered.
        var crashlyticsCode: Int {
            switch self {
            case .functionsUnavailable: return 1
            case .cloudError: return 2
            case .badResponseShape: return 3
            case .decodeError: return 4
            case .noExercise: return 5
            case .missingValue: return 6
            case .formatFailed: return 7
            case .entityBuildFailed: return 8
            case .promptThrew: return 9
            case .saveFailed: return 10
            case .unexpectedError: return 11
            case .interrupted: return 12
            }
        }
    }

    enum Outcome: String {
        /// The run ended without recording a lift (or without answering Siri).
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
        /// Converts `TimeInterval` seconds to whole milliseconds for logging.
        static let millisecondsPerSecond: Double = 1000
    }

    /// Whole milliseconds in `interval`, for logging durations.
    static func milliseconds(_ interval: TimeInterval) -> Int {
        Int(interval * Constants.millisecondsPerSecond)
    }

    /// Whether a failure is a "Something went wrong" candidate, reported to Crashlytics.
    static func reportsToCrashlytics(stage: Stage, outcome: Outcome) -> Bool {
        outcome == .failed && !stage.isWaitingOnUser
    }

    /// Logs one failure.
    ///
    /// - Parameters:
    ///   - stage: Where it happened.
    ///   - reason: Why, as a fixed code.
    ///   - outcome: Whether the run ended here or carried on.
    ///   - error: The underlying error, if one was thrown.
    ///   - attemptID: The run's id, to tie several entries from one run together.
    ///   - elapsed: Seconds from the start of the run, to spot Siri timeouts.
    ///   - detail: Extra low-volume context (e.g. which value was missing).
    ///   - heard: What Siri transcribed, to reproduce the failure.
    static func log(
        stage: Stage,
        reason: Reason,
        outcome: Outcome = .failed,
        error: Error? = nil,
        attemptID: UUID? = nil,
        elapsed: TimeInterval? = nil,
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
        if let elapsed {
            fields["elapsed_ms"] = String(milliseconds(elapsed))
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

        guard reportsToCrashlytics(stage: stage, outcome: outcome) else {
            return
        }
        // One Crashlytics issue per stage + reason: the domain carries the stage and the
        // code is stable per reason. The fields (including what Siri heard) are attached
        // to this event as custom keys, which is where the triage agent reads them.
        var errorInfo: [String: Any] = [NSLocalizedDescriptionKey: "\(stage.rawValue): \(reason.rawValue)"]
        if let error {
            errorInfo[NSUnderlyingErrorKey] = error as NSError
        }
        let reported = NSError(
            domain: "\(Constants.crashlyticsDomainPrefix).\(stage.rawValue)",
            code: reason.crashlyticsCode,
            userInfo: errorInfo
        )
        Crashlytics.crashlytics().record(error: reported, userInfo: fields)
    }

    /// Classifies an error thrown out of a step of `perform()` and logs it. The user
    /// declining (`RecordLiftIntentError.willNotCreate`) and task cancellation aren't
    /// failures and aren't logged.
    static func logThrown(
        _ error: Error,
        stage: Stage,
        outcome: Outcome = .failed,
        attemptID: UUID,
        elapsed: TimeInterval? = nil,
        heard: String?
    ) {
        if error as? RecordLiftIntentError == .willNotCreate || error is CancellationError {
            return
        }
        let reason: Reason
        if stage.isWaitingOnUser {
            reason = .promptThrew
        } else if stage == .save {
            reason = .saveFailed
        } else {
            reason = .unexpectedError
        }
        log(stage: stage, reason: reason, outcome: outcome, error: error, attemptID: attemptID, elapsed: elapsed, heard: heard)
    }
}
