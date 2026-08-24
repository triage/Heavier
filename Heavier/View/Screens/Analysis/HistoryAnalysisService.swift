//
//  HistoryAnalysisService.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import Foundation
import CoreData
import UIKit
import OSLog
import SwiftUI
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

    enum State: Equatable {
        case idle
        case submitting
        /// Tool names the worker has run so far. Coalesced by the server, so
        /// treat it as a growing set rather than an ordered log.
        case running(progress: [String])
        case complete(report: String)
        case failed(message: String)
    }

    /// One finished report, kept locally so the report is available offline and
    /// instantly on launch — no Firestore round trip to show the user something
    /// they've already been sent. A value-type mirror of the `AnalysisReport`
    /// managed object, so callers never touch a managed object off its context.
    struct ReportRecord: Equatable {
        let date: Date
        let report: String
    }

    private enum Constants {
        static let submitFunctionName = "history_analysis_submit"
        static let usersCollection = "users"
        static let analysesCollection = "analyses"

        /// Where the id of a job we are still waiting on lives. Written *before*
        /// the submit call, so a response lost to a backgrounded app still
        /// leaves us knowing where to listen.
        static let inFlightJobIdKey = "historyAnalysis.inFlightJobId"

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

        /// A report describes trends over months; there is nothing new worth
        /// paying to say again until enough time has passed to show movement.
        static let regenerationCooldown: TimeInterval = 14 * 24 * 60 * 60

        static let statusComplete = "complete"
        static let statusFailed = "failed"

        /// Every phase change — idle↔submitting↔running↔complete/failed — slides
        /// rather than cuts, regardless of what triggered it (a tap, a Firestore
        /// snapshot, a background retry). Applied via `withAnimation` at the
        /// mutation site rather than a view-level `.animation(value:)`, which is
        /// unreliable for state that changes from outside a direct user gesture
        /// (async `Task`s, Firestore listener callbacks).
        static let transitionAnimation: Animation = .easeInOut(duration: 0.25)
    }

    private static let logger = Logger(subsystem: "com.strategicinformationservices.Overload", category: "HistoryAnalysis")

    private(set) var state: State = .idle

    private let container: NSPersistentContainer
    private let payloadBuilder: HistoryPayloadBuilder
    private let pushTokenService: PushTokenRegistering

    /// Oldest first. Only the latest is ever shown, but every report is kept.
    private(set) var records: [ReportRecord]

    private var listener: ListenerRegistration?
    private var watchdog: Task<Void, Never>?
    private var observedJobId: String?
    private var observationStarted: Date?
    private var documentSeen = false

    /// Set once the user has been asked for, and granted, notification
    /// permission. Until then no token is fetched and none is sent.
    private var pushRequested = false
    /// The job a token should be registered against. Set when observation
    /// starts, which may be before or after the permission dialog is answered.
    private var pushJobId: String?

    init(
        container: NSPersistentContainer = PersistenceController.shared.container,
        payloadBuilder: HistoryPayloadBuilder = HistoryPayloadBuilder(),
        pushTokenService: PushTokenRegistering? = nil
    ) {
        self.container = container
        self.payloadBuilder = payloadBuilder
        self.pushTokenService = pushTokenService ?? PushTokenService()
        self.records = Self.loadRecords(context: container.viewContext)
        // A report already on disk means there is something to show the instant
        // the view appears — no reason to start at `.idle` and flash an empty
        // state the async `restore()` will immediately replace.
        if let latest = records.last {
            state = .complete(report: latest.report)
        }
    }

    var isBusy: Bool {
        switch state {
        case .submitting, .running:
            return true
        case .idle, .complete, .failed:
            return false
        }
    }

    /// The most recent report's date, if any — sent to the server so the model
    /// can focus on what changed, and shown to gate the next generate button.
    var lastReportDate: Date? {
        records.last?.date
    }

    /// Once true, a new report may be requested. `records` starts empty, so a
    /// first-time user is eligible from the start.
    var canGenerateNewReport: Bool {
        guard let lastReportDate else {
            return true
        }
        return Date() >= lastReportDate.addingTimeInterval(Constants.regenerationCooldown)
    }

    /// When `canGenerateNewReport` is false, the date it turns true.
    var nextEligibleDate: Date? {
        lastReportDate?.addingTimeInterval(Constants.regenerationCooldown)
    }

    /// Reconnects to a job still running last time the screen was open. A
    /// finished report needs no reconnection — `init` already restored it.
    func restore() async {
        guard let inFlight = UserDefaults.standard.string(forKey: Constants.inFlightJobIdKey) else {
            return
        }
        Self.logger.info("restore(): reattaching to in-flight job \(inFlight, privacy: .public)")
        withAnimation(Constants.transitionAnimation) {
            state = .running(progress: [])
        }
        await observe(jobId: inFlight)
    }

    /// Submits the user's history for analysis and starts watching the job.
    func generate() async {
        guard !isBusy, canGenerateNewReport else {
            Self.logger.warning(
                "generate(): ignored — isBusy=\(self.isBusy) canGenerateNewReport=\(self.canGenerateNewReport)"
            )
            return
        }
        withAnimation(Constants.transitionAnimation) {
            state = .submitting
        }

        // Mint and persist the id before anything can fail. With a server-issued
        // id, a response lost in transit orphans a job that is running and being
        // paid for, and that the client can never find again.
        let jobId = UUID().uuidString.lowercased()
        UserDefaults.standard.set(jobId, forKey: Constants.inFlightJobIdKey)
        Self.logger.info("generate(): starting, jobId=\(jobId, privacy: .public)")

        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: Constants.submitFunctionName)
        defer {
            Self.logger.info("generate(): defer — ending background task \(backgroundTask.rawValue)")
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
        }

        let history: String
        do {
            history = try await exportHistory()
        } catch {
            Self.logger.error("generate(): exportHistory failed — \(String(describing: error), privacy: .public)")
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
            withAnimation(Constants.transitionAnimation) {
                state = .running(progress: [])
            }
            await observe(jobId: effectiveJobId)
        } catch let error as NSError where isDefinitiveRejection(error) {
            Self.logger.error("""
                generate(): submit rejected — domain=\(error.domain, privacy: .public) \
                code=\(error.code) message=\(error.localizedDescription, privacy: .public) \
                userInfo=\(error.userInfo, privacy: .public)
                """)
            fail(message: error.localizedDescription)
        } catch(let error) {
            // The call failed, but the job may exist — the server could have
            // written it and lost the response. Attach and let the watchdog
            // decide; it costs nothing and saves a run we already paid for.
//            let nsError = error as NSError
//            Self.logger.warning("""
//                generate(): submit call failed non-definitively, attaching anyway — \
//                domain=\(nsError.domain, privacy: .public) code=\(nsError.code) \
//                message=\(error.localizedDescription, privacy: .public)
//                """)
            withAnimation(Constants.transitionAnimation) {
                state = .running(progress: [])
            }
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
        withAnimation(Constants.transitionAnimation) {
            state = .idle
        }
        await generate()
    }

    // MARK: - Submitting

    private func submit(jobId: String, history: String) async throws -> String {
        // Sign in before the call rather than after an UNAUTHENTICATED bounce:
        // the callable rejects an unauthenticated request outright.
        Self.logger.info("submit(): awaiting authenticatedUid()")
        let uid = try await authenticatedUid()
        Self.logger.info("submit(): authenticated as \(uid, privacy: .public)")

        var params: [String: Any] = [
            "jobId": jobId,
            "history": history,
            "language": Locale.preferredLanguages.first ?? "en"
        ]
        let notes = Settings.shared.userNotes
        if !notes.isEmpty {
            params["notes"] = String(notes.prefix(Constants.maximumNotesLength))
        }
        if let lastReportDate {
            // The server only ever quotes this back to the model, so a plain
            // calendar day is enough context for "what's changed since then".
            params["lastReportDate"] = Self.dayFormatter.string(from: lastReportDate)
        }

        Self.logger.info("submit(): calling \(Constants.submitFunctionName, privacy: .public) for job \(jobId, privacy: .public)")
        let response = try await Functions.functions()
            .httpsCallable(Constants.submitFunctionName)
            .call(params)

        let data = response.data as? [String: Any]
        Self.logger.info("submit(): response — \(String(describing: data), privacy: .public)")
        return data?["jobId"] as? String ?? jobId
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

    private func exportHistory() async throws -> String {
        Self.logger.info("exportHistory(): building payload")
        let builder = payloadBuilder
        let payload = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            container.performBackgroundTask { context in
                do {
                    continuation.resume(returning: try builder.encodedPayload(context: context))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        Self.logger.info("exportHistory(): built payload, \(payload.count) base64 chars")
        return payload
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
        await registerPushIfNeeded(jobId: jobId)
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
            Self.logger.error("handle(snapshot:): listener error — \(String(describing: error), privacy: .public)")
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
            let serverMessage = data["error"] as? String ?? Self.genericFailureMessage
            Self.logger.error("handle(snapshot:): job failed server-side — \(serverMessage, privacy: .public)")
            fail(message: serverMessage)
        default:
            // Still queued/running: same phase, no transition, so no animation.
            state = .running(progress: data["progress"] as? [String] ?? [])
        }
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
        persist(ReportRecord(date: Date(), report: report))
        withAnimation(Constants.transitionAnimation) {
            state = .complete(report: report)
        }
    }

    private func fail(message: String) {
        Self.logger.error("fail(): \(message, privacy: .public)")
        stopObserving()
        // Clearing the in-flight id is what stops the next launch re-attaching
        // to a job that has already ended.
        UserDefaults.standard.removeObject(forKey: Constants.inFlightJobIdKey)
        withAnimation(Constants.transitionAnimation) {
            state = .failed(message: message)
        }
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

    // MARK: - Local persistence
    //
    // Reports live in Core Data (`AnalysisReport`, `Overload 10.xcdatamodel`)
    // rather than UserDefaults: a report is user data worth backing up and
    // inspecting like the rest of their history, not a preference.

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func loadRecords(context: NSManagedObjectContext) -> [ReportRecord] {
        let request: NSFetchRequest<AnalysisReport> = AnalysisReport.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(keyPath: \AnalysisReport.date, ascending: true)]
        guard let managedReports = try? context.fetch(request) else {
            return []
        }
        return managedReports.compactMap { managed in
            guard let date = managed.date, let report = managed.report else {
                return nil
            }
            return ReportRecord(date: date, report: report)
        }
    }

    private func persist(_ record: ReportRecord) {
        records.append(record)
        let context = container.viewContext
        let managed = AnalysisReport(context: context)
        managed.id = UUID()
        managed.date = record.date
        managed.report = record.report
        try? context.save()
    }
}

// MARK: - Push registration
//
// The permission dialog and the submit run in parallel and either can finish
// first, so both entry points below do the same thing: record what they know,
// and register once both halves are known. Whichever arrives second sends.
extension HistoryAnalysisService {

    /// The user has granted permission. Register if a job is already running.
    func enablePushNotification() async {
        pushRequested = true
        guard let pushJobId else {
            return
        }
        await pushTokenService.registerIfAuthorized(jobId: pushJobId)
    }

    /// A job is now being observed. Register if permission is already granted.
    ///
    /// Called with the *effective* job id — a cached submit hands back an
    /// earlier job's id, and the token has to reach the job that will actually
    /// complete.
    func registerPushIfNeeded(jobId: String) async {
        pushJobId = jobId
        guard pushRequested else {
            return
        }
        await pushTokenService.registerIfAuthorized(jobId: jobId)
    }
}
