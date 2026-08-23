//
//  HistoryAnalysisService.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import Foundation
import CoreData
import UIKit
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import FirebaseFunctions

/// Drives the whole-history analysis: submit a job, then watch it.
///
/// The analysis runs an agent loop for one to three minutes, which no phone can
/// hold a request open for. So the client submits and *observes* — it never
/// waits on a response. The app can be backgrounded, killed, or offline while
/// the worker finishes; the job document is where the result is waiting when it
/// comes back. Contract: `docs/history-analysis-api.md`.
@MainActor
@Observable
final class HistoryAnalysisService {

    enum State {
        case idle
        case submitting
        /// Tool names the worker has run so far. Coalesced by the server, so
        /// treat it as a growing set rather than an ordered log.
        case running(progress: [String])
        case complete(report: String)
        case failed(message: String)
    }

    private enum Constants {
        static let submitFunctionName = "history_analysis_submit"
        static let usersCollection = "users"
        static let analysesCollection = "analyses"

        /// Where the id of a job we are still waiting on lives. Written *before*
        /// the submit call, so a response lost to a backgrounded app still
        /// leaves us knowing where to listen.
        static let inFlightJobIdKey = "historyAnalysis.inFlightJobId"
        /// The last job that finished, so relaunching shows the report again
        /// rather than an empty state the user has already moved past.
        static let lastCompletedJobIdKey = "historyAnalysis.lastCompletedJobId"

        /// The worker can be killed without ever running its own error path, and
        /// there is no server-side watchdog. Past this, a job still claiming to
        /// be running is treated as dead.
        static let stalledJobTimeout: TimeInterval = 10 * 60
        /// A submit that failed may still have created the job, so we attach
        /// anyway. If nothing lands by now, it really didn't.
        static let missingDocumentTimeout: TimeInterval = 30
        /// How often those two deadlines are re-checked.
        static let watchdogInterval: TimeInterval = 15

        /// The server truncates notes at 200 characters; no reason to send more.
        static let maximumNotesLength = 200

        static let statusComplete = "complete"
        static let statusFailed = "failed"
    }

    private(set) var state: State = .idle

    private let container: NSPersistentContainer
    private let payloadBuilder: HistoryPayloadBuilder

    private var listener: ListenerRegistration?
    private var watchdog: Task<Void, Never>?
    private var observedJobId: String?
    private var observationStarted: Date?
    private var documentSeen = false

    init(
        container: NSPersistentContainer = PersistenceController.shared.container,
        payloadBuilder: HistoryPayloadBuilder = HistoryPayloadBuilder()
    ) {
        self.container = container
        self.payloadBuilder = payloadBuilder
    }

    var isBusy: Bool {
        switch state {
        case .submitting, .running:
            return true
        case .idle, .complete, .failed:
            return false
        }
    }

    /// Reconnects to whatever was happening last time the screen was open: a job
    /// still running, or the report from the last one that finished.
    func restore() async {
        guard case .idle = state else {
            return
        }

        if let inFlight = UserDefaults.standard.string(forKey: Constants.inFlightJobIdKey) {
            state = .running(progress: [])
            await observe(jobId: inFlight)
        } else if let completed = UserDefaults.standard.string(forKey: Constants.lastCompletedJobIdKey) {
            await loadFinishedReport(jobId: completed)
        }
    }

    /// Submits the user's history for analysis and starts watching the job.
    func generate() async {
        guard !isBusy else {
            return
        }
        state = .submitting

        // Mint and persist the id before anything can fail. With a server-issued
        // id, a response lost in transit orphans a job that is running and being
        // paid for, and that the client can never find again.
        let jobId = UUID().uuidString.lowercased()
        UserDefaults.standard.set(jobId, forKey: Constants.inFlightJobIdKey)

        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: Constants.submitFunctionName)
        defer {
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
        }

        let history: String
        do {
            history = try await exportHistory()
        } catch {
            fail(message: error.localizedDescription)
            return
        }

        do {
            let effectiveJobId = try await submit(jobId: jobId, history: history)
            if effectiveJobId != jobId {
                // `cached: true` hands back an earlier job for the same history.
                // Listen to the one the server named, not the one we sent.
                UserDefaults.standard.set(effectiveJobId, forKey: Constants.inFlightJobIdKey)
            }
            state = .running(progress: [])
            await observe(jobId: effectiveJobId)
        } catch let error as NSError where isDefinitiveRejection(error) {
            fail(message: error.localizedDescription)
        } catch {
            // The call failed, but the job may exist — the server could have
            // written it and lost the response. Attach and let the watchdog
            // decide; it costs nothing and saves a run we already paid for.
            state = .running(progress: [])
            await observe(jobId: jobId)
        }
    }

    /// Starts over after a failure.
    ///
    /// A retry must mint a *new* job id: re-submitting a failed job's id returns
    /// that same failed job forever, because the server treats a matching id as
    /// the job it already created.
    func retry() async {
        stopObserving()
        UserDefaults.standard.removeObject(forKey: Constants.inFlightJobIdKey)
        state = .idle
        await generate()
    }

    /// Discards the report on screen and returns to the empty state.
    func dismissReport() {
        stopObserving()
        UserDefaults.standard.removeObject(forKey: Constants.lastCompletedJobIdKey)
        state = .idle
    }

    // MARK: - Submitting

    private func submit(jobId: String, history: String) async throws -> String {
        // Sign in before the call rather than after an UNAUTHENTICATED bounce:
        // the callable rejects an unauthenticated request outright.
        _ = try await authenticatedUid()

        var params: [String: Any] = [
            "jobId": jobId,
            "history": history,
            "language": Locale.preferredLanguages.first ?? "en"
        ]
        let notes = Settings.shared.userNotes
        if !notes.isEmpty {
            params["notes"] = String(notes.prefix(Constants.maximumNotesLength))
        }

        let response = try await Functions.functions()
            .httpsCallable(Constants.submitFunctionName)
            .call(params)

        let data = response.data as? [String: Any]
        return data?["jobId"] as? String ?? jobId
    }

    /// The uid owns the job and gates the security rule. Anonymous is enough,
    /// and is per-install: reinstalling loses previous reports, which is the
    /// accepted trade for not asking a lifter to make an account.
    private func authenticatedUid() async throws -> String {
        if let uid = Auth.auth().currentUser?.uid, !uid.isEmpty {
            return uid
        }
        return try await Auth.auth().signInAnonymously().user.uid
    }

    private func exportHistory() async throws -> String {
        let builder = payloadBuilder
        return try await withCheckedThrowingContinuation { continuation in
            container.performBackgroundTask { context in
                do {
                    continuation.resume(returning: try builder.encodedPayload(context: context))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Errors the server means: the request was understood and refused, so
    /// there is no job to attach to and nothing to wait for.
    private func isDefinitiveRejection(_ error: NSError) -> Bool {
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

    // MARK: - Observing

    private func observe(jobId: String) async {
        stopObserving()

        guard let uid = try? await authenticatedUid() else {
            fail(message: String(
                localized: "Couldn't reach your analysis. Check your connection and try again.",
                comment: "Analysis - error - no auth for listener"
            ))
            return
        }

        observedJobId = jobId
        observationStarted = Date()
        documentSeen = false

        // Never poll: the listener tears down on background and re-establishes
        // on foreground, delivering whatever changed meanwhile.
        listener = Firestore.firestore()
            .collection(Constants.usersCollection).document(uid)
            .collection(Constants.analysesCollection).document(jobId)
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor [weak self] in
                    self?.handle(snapshot: snapshot, error: error)
                }
            }

        startWatchdog()
    }

    private func handle(snapshot: DocumentSnapshot?, error: Error?) {
        if let error {
            fail(message: error.localizedDescription)
            return
        }
        guard let data = snapshot?.data() else {
            // The worker writes the payload before the job document exists, so
            // an empty snapshot early on is normal. The watchdog owns the case
            // where it stays empty.
            return
        }
        documentSeen = true

        switch data["status"] as? String {
        case Constants.statusComplete:
            let report = data["report"] as? String ?? ""
            finish(report: report)
        case Constants.statusFailed:
            fail(message: data["error"] as? String ?? Self.genericFailureMessage)
        default:
            state = .running(progress: data["progress"] as? [String] ?? [])
        }
    }

    /// Restores a finished report without attaching a listener. Firestore's
    /// local cache usually answers this offline and instantly.
    private func loadFinishedReport(jobId: String) async {
        guard let uid = try? await authenticatedUid() else {
            return
        }
        let document = Firestore.firestore()
            .collection(Constants.usersCollection).document(uid)
            .collection(Constants.analysesCollection).document(jobId)

        guard let snapshot = try? await document.getDocument(),
              let report = snapshot.data()?["report"] as? String,
              !report.isEmpty else {
            // The document has aged out of its 30-day TTL, or belongs to a uid
            // this install no longer has. Nothing to show; the empty state is
            // the honest answer.
            UserDefaults.standard.removeObject(forKey: Constants.lastCompletedJobIdKey)
            return
        }
        state = .complete(report: report)
    }

    /// The client owns liveness: a worker killed by an eviction or an OOM never
    /// runs its own error path, and nothing server-side will notice.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Constants.watchdogInterval))
                guard let self, !Task.isCancelled else {
                    return
                }
                let stillRunning = self.checkForStall()
                if !stillRunning {
                    return
                }
            }
        }
    }

    /// Returns whether the job is still worth waiting on.
    private func checkForStall() -> Bool {
        guard case .running = state else {
            return false
        }
        let elapsed = Date().timeIntervalSince(observationStarted ?? Date())

        if !documentSeen, elapsed > Constants.missingDocumentTimeout {
            fail(message: String(
                localized: "Your analysis didn't start. Try again.",
                comment: "Analysis - error - job never appeared"
            ))
            return false
        }
        if documentSeen, elapsed > Constants.stalledJobTimeout {
            fail(message: String(
                localized: "Your analysis took too long and was stopped. Try again.",
                comment: "Analysis - error - job stalled"
            ))
            return false
        }
        return true
    }

    // MARK: - Terminal states

    private static var genericFailureMessage: String {
        String(
            localized: "Your analysis couldn't be completed. Try again.",
            comment: "Analysis - error - generic failure"
        )
    }

    private func finish(report: String) {
        stopObserving()
        UserDefaults.standard.removeObject(forKey: Constants.inFlightJobIdKey)
        if let jobId = observedJobId {
            UserDefaults.standard.set(jobId, forKey: Constants.lastCompletedJobIdKey)
        }
        state = .complete(report: report)
    }

    private func fail(message: String) {
        stopObserving()
        // Clearing the in-flight id is what stops the next launch re-attaching
        // to a job that has already ended.
        UserDefaults.standard.removeObject(forKey: Constants.inFlightJobIdKey)
        state = .failed(message: message)
    }

    private func stopObserving() {
        listener?.remove()
        listener = nil
        watchdog?.cancel()
        watchdog = nil
        observedJobId = nil
        observationStarted = nil
        documentSeen = false
    }
}
