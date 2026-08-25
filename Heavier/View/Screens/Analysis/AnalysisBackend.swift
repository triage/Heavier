//
//  AnalysisBackend.swift
//  Heavier
//
//  Created by Claude on 2026-08-24.
//

import Foundation
import OSLog
import FirebaseAuth
import FirebaseFirestore
import FirebaseFunctions

// MARK: - Seam
//
// Everything in the analysis flow that leaves the phone lives behind this
// protocol: anonymous sign-in, the submit callable, and the Firestore listener.
// `HistoryAnalysisService` keeps the parts that are worth exercising for real —
// the state machine, the watchdog, the cooldown, local persistence — and this
// is the one piece a fake replaces. See `MockAnalysisBackend`.

/// What the client sends to `history_analysis_submit`.
/// Contract: `docs/history-analysis-api.md`.
struct AnalysisSubmission {
    /// Client-minted so a lost response never orphans a paid run.
    let jobId: String
    /// `base64(gzip(json))`, from `HistoryPayloadBuilder`.
    let history: String
    let language: String
    /// The user's own notes, already truncated to the server's limit.
    let notes: String?
    /// `yyyy-MM-dd`, quoted back to the model as "what's changed since then".
    let lastReportDate: String?
}

/// One observed state of a job document. Only emitted once the document
/// actually exists — an absent document is silence, not an update.
enum AnalysisJobUpdate: Equatable {
    /// Queued or running. Tool names the worker has run, coalesced server-side.
    case running(progress: [String])
    case complete(report: String)
    case failed(message: String)
}

/// Why a submit failed, in the only two flavours the caller acts on.
enum AnalysisBackendError: LocalizedError {
    /// The request was understood and refused. There is no job, and attaching
    /// a listener would wait forever.
    case rejected(message: String)
    /// The call didn't land cleanly, but the job may exist anyway — the server
    /// could have written it and lost the response.
    case unavailable(message: String)

    var errorDescription: String? {
        switch self {
        case .rejected(let message), .unavailable(let message):
            return message
        }
    }

    var isDefinitiveRejection: Bool {
        switch self {
        case .rejected:
            return true
        case .unavailable:
            return false
        }
    }
}

@MainActor
protocol AnalysisBackend: AnyObject {
    /// Submits a job. Returns the id to actually listen on, which may differ
    /// from the one sent: `cached: true` hands back an earlier job for the
    /// same history. Throws `AnalysisBackendError`.
    func submit(_ submission: AnalysisSubmission) async throws -> String

    /// Starts watching a job. Throws only if the watch can't be established at
    /// all; anything that goes wrong afterwards arrives as `.failed`.
    func observe(jobId: String, onUpdate: @escaping @MainActor (AnalysisJobUpdate) -> Void) async throws

    /// Tears down whatever `observe` set up. Safe to call when not observing.
    func stopObserving()
}

// MARK: - Firebase

/// The real thing: anonymous auth, the submit callable, and a Firestore
/// snapshot listener on the job document.
@MainActor
final class FirebaseAnalysisBackend: AnalysisBackend {

    private enum Constants {
        static let submitFunctionName = "history_analysis_submit"
        static let usersCollection = "users"
        static let analysesCollection = "analyses"
        static let statusComplete = "complete"
        static let statusFailed = "failed"
    }

    private static let logger = Logger(
        subsystem: "com.strategicinformationservices.Overload",
        category: "HistoryAnalysis"
    )

    private var listener: ListenerRegistration?

    func submit(_ submission: AnalysisSubmission) async throws -> String {
        // Sign in before the call rather than after an UNAUTHENTICATED bounce:
        // the callable rejects an unauthenticated request outright.
        Self.logger.info("submit(): awaiting authenticatedUid()")
        let uid: String
        do {
            uid = try await authenticatedUid()
        } catch {
            throw AnalysisBackendError.unavailable(message: error.localizedDescription)
        }
        Self.logger.info("submit(): authenticated as \(uid, privacy: .public)")

        var params: [String: Any] = [
            "jobId": submission.jobId,
            "history": submission.history,
            "language": submission.language
        ]
        if let notes = submission.notes, !notes.isEmpty {
            params["notes"] = notes
        }
        if let lastReportDate = submission.lastReportDate {
            params["lastReportDate"] = lastReportDate
        }

        Self.logger.info("""
            submit(): calling \(Constants.submitFunctionName, privacy: .public) \
            for job \(submission.jobId, privacy: .public)
            """)
        do {
            let response = try await Functions.functions()
                .httpsCallable(Constants.submitFunctionName)
                .call(params)
            let data = response.data as? [String: Any]
            Self.logger.info("submit(): response — \(String(describing: data), privacy: .public)")
            return data?["jobId"] as? String ?? submission.jobId
        } catch let error as NSError {
            Self.logger.error("""
                submit(): failed — domain=\(error.domain, privacy: .public) code=\(error.code) \
                message=\(error.localizedDescription, privacy: .public)
                """)
            if Self.isDefinitiveRejection(error) {
                throw AnalysisBackendError.rejected(message: error.localizedDescription)
            }
            throw AnalysisBackendError.unavailable(message: error.localizedDescription)
        }
    }

    func observe(jobId: String, onUpdate: @escaping @MainActor (AnalysisJobUpdate) -> Void) async throws {
        stopObserving()

        let uid = try await authenticatedUid()

        // Never poll: the listener tears down on background and re-establishes
        // on foreground, delivering whatever changed meanwhile.
        listener = Firestore.firestore()
            .collection(Constants.usersCollection).document(uid)
            .collection(Constants.analysesCollection).document(jobId)
            .addSnapshotListener { snapshot, error in
                Task { @MainActor in
                    if let error {
                        Self.logger.error("observe(): listener error — \(String(describing: error), privacy: .public)")
                        onUpdate(.failed(message: error.localizedDescription))
                        return
                    }
                    // The worker writes the payload before the job document
                    // exists, so an empty snapshot early on is normal. The
                    // caller's watchdog owns the case where it stays empty.
                    guard let data = snapshot?.data() else {
                        return
                    }
                    onUpdate(Self.update(from: data))
                }
            }
    }

    func stopObserving() {
        listener?.remove()
        listener = nil
    }

    private static func update(from data: [String: Any]) -> AnalysisJobUpdate {
        switch data["status"] as? String {
        case Constants.statusComplete:
            return .complete(report: data["report"] as? String ?? "")
        case Constants.statusFailed:
            let message = data["error"] as? String ?? HistoryAnalysisService.genericFailureMessage
            logger.error("update(from:): job failed server-side — \(message, privacy: .public)")
            return .failed(message: message)
        default:
            return .running(progress: data["progress"] as? [String] ?? [])
        }
    }

    /// The uid owns the job and gates the security rule. Anonymous is enough,
    /// and is per-install: reinstalling loses previous reports, which is the
    /// accepted trade for not asking a lifter to make an account.
    private func authenticatedUid() async throws -> String {
        if let uid = Auth.auth().currentUser?.uid, !uid.isEmpty {
            Self.logger.info("authenticatedUid(): reusing existing session \(uid, privacy: .public)")
            return uid
        }
        Self.logger.info("authenticatedUid(): no cached user, calling signInAnonymously()")
        let uid = try await Auth.auth().signInAnonymously().user.uid
        Self.logger.info("authenticatedUid(): signInAnonymously() returned \(uid, privacy: .public)")
        return uid
    }

    /// Errors the server means: the request was understood and refused, so
    /// there is no job to attach to and nothing to wait for.
    private static func isDefinitiveRejection(_ error: NSError) -> Bool {
        guard error.domain == FunctionsErrorDomain,
              let code = FunctionsErrorCode(rawValue: error.code) else {
            return false
        }
        switch code {
        case .invalidArgument, .failedPrecondition, .outOfRange, .resourceExhausted,
             .unauthenticated, .permissionDenied:
            return true
        default:
            return false
        }
    }
}
