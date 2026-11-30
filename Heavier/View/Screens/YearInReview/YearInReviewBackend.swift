//
//  YearInReviewBackend.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import Foundation
import OSLog
import FirebaseFirestore
import FirebaseFunctions

// MARK: - Seam
//
// Everything that leaves the phone for a Year in Review: the submit callable
// and the Firestore listener on the job. `YearInReviewService` owns the state
// machine and persistence; this is the one piece `MockYearInReviewBackend`
// replaces. Contract: `docs/year-in-review-api.md`.

/// What the client sends to `year_review_submit`.
struct YearInReviewSubmission {
    /// Client-minted so a lost response never orphans a run.
    let jobId: String
    let year: Int
    /// `yyyy-MM-dd`, the last local day the review covers.
    let through: String
    /// `base64(gzip(json))` of this year's lifts, weights in kilograms.
    let history: String
    let language: String
}

/// One observed state of a job document.
enum YearInReviewJobUpdate: Equatable {
    case running
    case complete(YearInReviewReport)
    case failed(message: String)
}

@MainActor
protocol YearInReviewBackend: AnyObject {
    /// Submits a job and returns the id to listen on — which differs from the
    /// one sent when the server hands back a cached review. Throws
    /// `AnalysisBackendError`, whose rejected/unavailable split means the same
    /// thing here as for the analysis.
    func submit(_ submission: YearInReviewSubmission) async throws -> String

    /// Starts watching a job. Throws only if the watch can't be established.
    func observe(jobId: String, onUpdate: @escaping @MainActor (YearInReviewJobUpdate) -> Void) async throws

    /// Safe to call when not observing.
    func stopObserving()
}

// MARK: - Firebase

@MainActor
final class FirebaseYearInReviewBackend: YearInReviewBackend {

    private enum Constants {
        static let submitFunctionName = "year_review_submit"
        static let usersCollection = "users"
        static let yearReviewsCollection = "yearReviews"
        static let statusComplete = "complete"
        static let statusFailed = "failed"
    }

    private static let logger = Logger(
        subsystem: "com.strategicinformationservices.Overload",
        category: "YearInReview"
    )

    private var listener: ListenerRegistration?

    func submit(_ submission: YearInReviewSubmission) async throws -> String {
        do {
            _ = try await AnonymousAuth.uid()
        } catch {
            throw AnalysisBackendError.unavailable(message: error.localizedDescription)
        }

        let params: [String: Any] = [
            "jobId": submission.jobId,
            // As an Int32: the Functions SDK sends a 64-bit Int as a protobuf
            // `Int64Value` wrapper object, which servers before the fix that
            // unwraps it refuse as "year must be an integer". A 32-bit
            // number goes as a plain JSON number, and a year fits easily.
            "year": Int32(submission.year),
            "through": submission.through,
            "history": submission.history,
            "language": submission.language
        ]

        do {
            let response = try await Functions.functions()
                .httpsCallable(Constants.submitFunctionName)
                .call(params)
            let data = response.data as? [String: Any]
            return data?["jobId"] as? String ?? submission.jobId
        } catch let error as NSError {
            Self.logger.error("submit(): failed — \(error.localizedDescription, privacy: .public)")
            if Self.isDefinitiveRejection(error) {
                throw AnalysisBackendError.rejected(message: error.localizedDescription)
            }
            throw AnalysisBackendError.unavailable(message: error.localizedDescription)
        }
    }

    func observe(jobId: String, onUpdate: @escaping @MainActor (YearInReviewJobUpdate) -> Void) async throws {
        stopObserving()
        let uid = try await AnonymousAuth.uid()

        listener = Firestore.firestore()
            .collection(Constants.usersCollection).document(uid)
            .collection(Constants.yearReviewsCollection).document(jobId)
            .addSnapshotListener { snapshot, error in
                Task { @MainActor in
                    if let error {
                        onUpdate(.failed(message: error.localizedDescription))
                        return
                    }
                    // Absent until the submit's write lands; the service's
                    // watchdog owns the case where it never does.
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

    private static func update(from data: [String: Any]) -> YearInReviewJobUpdate {
        switch data["status"] as? String {
        case Constants.statusComplete:
            guard let map = data["review"] as? [String: Any] else {
                return .failed(message: YearInReviewService.genericFailureMessage)
            }
            do {
                return .complete(try YearInReviewReport.decode(firestoreMap: map))
            } catch {
                logger.error("update(from:): undecodable review — \(String(describing: error), privacy: .public)")
                return .failed(message: YearInReviewService.genericFailureMessage)
            }
        case Constants.statusFailed:
            return .failed(message: data["error"] as? String ?? YearInReviewService.genericFailureMessage)
        default:
            return .running
        }
    }

    /// The server understood and refused the request: there is no job to wait on.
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
