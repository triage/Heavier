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

        /// Tool names to show, for the states that have any. Lets the view
        /// treat submitting and running as one screen.
        var progress: [String] {
            guard case .running(let progress) = self else {
                return []
            }
            return progress
        }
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
        static let transitionAnimation: Animation = .easeInOut(duration: 0.45)
    }

    /// Mirror of `Constants.inFlightJobIdKey`, reachable from the mock
    /// assembly in another file.
    static let inFlightJobIdKey = Constants.inFlightJobIdKey

    private static let logger = Logger(subsystem: "com.strategicinformationservices.Overload", category: "HistoryAnalysis")

    private(set) var state: State = .idle

    private let container: NSPersistentContainer
    private let payloadBuilder: any HistoryExporting
    private let pushTokenService: PushTokenRegistering
    /// Everything that leaves the phone. Swap it for `MockAnalysisBackend` to
    /// drive the whole flow without a network or a paid run.
    private let backend: AnalysisBackend

    /// Oldest first. Only the latest is ever shown, but every report is kept.
    private(set) var records: [ReportRecord]

    /// The clock. Injectable so the cooldown can be tested without waiting
    /// two weeks.
    private let dateProvider: () -> Date

    /// Whose days the cooldown is counted in. Injectable for the same reason
    /// as the clock.
    private let calendar: Calendar

    /// The instant the cooldown is measured against.
    ///
    /// Stored rather than read straight from the clock inside
    /// `canGenerateNewReport`, because a computed property that reads
    /// `Date()` is invisible to observation: SwiftUI has nothing to
    /// invalidate on, so a report screen first rendered during the cooldown
    /// keeps showing "your next analysis is available <date>" — with no
    /// button — for as long as the process lives, which on iOS is days after
    /// the date it names has passed. Moving it forward is what re-renders the
    /// footer.
    private(set) var eligibilityReferenceDate: Date

    /// Wakes at `nextEligibleDate` to move the reference date forward, so a
    /// screen left open across the boundary grows its button rather than
    /// waiting for the user to leave and come back.
    private var cooldownTimer: Task<Void, Never>?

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
        payloadBuilder: any HistoryExporting = HistoryPayloadBuilder(),
        pushTokenService: PushTokenRegistering? = nil,
        backend: AnalysisBackend? = nil,
        dateProvider: @escaping () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.container = container
        self.payloadBuilder = payloadBuilder
        self.pushTokenService = pushTokenService ?? PushTokenService()
        self.backend = backend ?? FirebaseAnalysisBackend()
        self.dateProvider = dateProvider
        self.calendar = calendar
        self.eligibilityReferenceDate = dateProvider()
        self.records = Self.loadRecords(context: container.viewContext)
        // A report already on disk means there is something to show the instant
        // the view appears — no reason to start at `.idle` and flash an empty
        // state the async `restore()` will immediately replace.
        if let latest = records.last {
            state = .complete(report: latest.report)
        }
    }

    /// The context the screen's lifetime totals should be read from. Matters
    /// for a mock service, whose store is a seeded in-memory one — a preview
    /// has to put this into the environment or the totals fetch has no model
    /// to resolve against and traps.
    var viewContext: NSManagedObjectContext {
        container.viewContext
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
        guard let nextEligibleDate else {
            return true
        }
        return eligibilityReferenceDate >= nextEligibleDate
    }

    /// The date the cooldown counts from: the latest report's, but never one
    /// in the future. A row dated ahead of the clock — written while the
    /// device's time was wrong, or arrived that way in a restore — would
    /// otherwise hold the cooldown open until the clock caught up with it,
    /// which for a badly wrong date is never: the screen shows a wait that no
    /// amount of waiting, or relaunching, ends.
    private var cooldownStartDate: Date? {
        guard let lastReportDate else {
            return nil
        }
        return min(lastReportDate, eligibilityReferenceDate)
    }

    /// When `canGenerateNewReport` is false, the date it turns true.
    ///
    /// Rounded down to the start of its day, because this is the date the
    /// footer *names* — and it names a day, not an instant. Left as a bare
    /// two weeks from the report, a report generated at six in the evening
    /// leaves the screen saying "available September 6" all through
    /// September 6, with no button, until six o'clock comes round again. The
    /// promise the screen makes is the one the gate has to keep, so the whole
    /// named day is eligible.
    var nextEligibleDate: Date? {
        guard let cooldownStartDate else {
            return nil
        }
        return calendar.startOfDay(for: cooldownStartDate.addingTimeInterval(Constants.regenerationCooldown))
    }

    /// Re-measures the cooldown against the clock, and arms a timer for the
    /// moment it ends. Call it whenever the screen comes back into view: an
    /// app that was backgrounded for a fortnight resumes with the reference
    /// date it was launched with.
    func refreshEligibility() {
        eligibilityReferenceDate = dateProvider()
        scheduleCooldownRefresh()
    }

    private func scheduleCooldownRefresh() {
        cooldownTimer?.cancel()
        cooldownTimer = nil

        guard let nextEligibleDate else {
            return
        }
        let remaining = nextEligibleDate.timeIntervalSince(dateProvider())
        guard remaining > 0 else {
            return
        }
        cooldownTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard let self, !Task.isCancelled else {
                return
            }
            self.eligibilityReferenceDate = self.dateProvider()
        }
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
    ///
    /// - Parameter ignoringCooldown: Set by the footer's "Generate anyway"
    ///   path, where the user has been told the report is early and asked for
    ///   it regardless. The cooldown is there to stop the app spending money
    ///   saying the same thing twice, not to overrule someone who has read the
    ///   date and decided otherwise.
    func generate(ignoringCooldown: Bool = false) async {
        // The tap itself is the freshest possible reading: re-measure before
        // the guard rather than turning away a user whose cooldown ended
        // while the screen sat open.
        refreshEligibility()
        guard !isBusy, canGenerateNewReport || ignoringCooldown else {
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
        } catch let error as AnalysisBackendError where error.isDefinitiveRejection {
            Self.logger.error("generate(): submit rejected — \(error.localizedDescription, privacy: .public)")
            fail(message: error.localizedDescription)
        } catch {
            // The call failed, but the job may exist — the server could have
            // written it and lost the response. Attach and let the watchdog
            // decide; it costs nothing and saves a run we already paid for.
            Self.logger.warning("""
                generate(): submit call failed non-definitively, attaching anyway — \
                \(error.localizedDescription, privacy: .public)
                """)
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
        let notes = Settings.shared.userNotes
        let submission = AnalysisSubmission(
            jobId: jobId,
            history: history,
            language: Locale.preferredLanguages.first ?? "en",
            notes: notes.isEmpty ? nil : String(notes.prefix(Constants.maximumNotesLength)),
            // The server only ever quotes this back to the model, so a plain
            // calendar day is enough context for "what's changed since then".
            lastReportDate: lastReportDate.map(Self.dayFormatter.string(from:))
        )
        return try await backend.submit(submission)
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

    // MARK: - Observing

    private func observe(jobId: String) async {
        stopObserving()

        observedJobId = jobId
        await registerPushIfNeeded(jobId: jobId)
        observationStarted = Date()
        documentSeen = false

        do {
            try await backend.observe(jobId: jobId) { [weak self] update in
                self?.handle(update)
            }
        } catch {
            fail(message: String(
                localized: "Couldn't reach your analysis. Check your connection and try again.",
                comment: "Analysis - error - no auth for listener"
            ))
            return
        }

        startWatchdog()
    }

    private func handle(_ update: AnalysisJobUpdate) {
        documentSeen = true

        switch update {
        case .complete(let report):
            finish(report: report)
        case .failed(let message):
            fail(message: message)
        case .running(let progress):
            // Still queued/running: same phase, no transition, so no animation.
            state = .running(progress: progress)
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

    static var genericFailureMessage: String {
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
        backend.stopObserving()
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
        // A fresh report restarts the cooldown, so the timer has a new date
        // to wake for.
        scheduleCooldownRefresh()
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
