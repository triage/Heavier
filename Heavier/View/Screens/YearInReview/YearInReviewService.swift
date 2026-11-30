//
//  YearInReviewService.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import Foundation
import CoreData
import OSLog
import SwiftUI
import UIKit

/// Drives one year's Year in Review: export that year's lifts, submit a job,
/// watch it, and keep the finished review on the phone.
///
/// Same job design as `HistoryAnalysisService` — submit then observe, never
/// wait on a response — because the server's model call can outlive what a
/// backgrounded app is allowed to hold a request open for. Much simpler,
/// though: a run takes seconds, so there's no progress feed, cooldown, or push.
/// Contract: `docs/year-in-review-api.md`.
@MainActor
@Observable
final class YearInReviewService {

    enum State: Equatable {
        case idle
        case loading
        case complete(YearInReviewReport)
        case failed(message: String)
    }

    enum Constants {
        /// A failed submit may still have created the job, so we attach anyway.
        /// If nothing lands by now, it really didn't.
        static let missingDocumentTimeout: TimeInterval = 30
        /// Typical runs take 10–30 seconds and the worker times out at three
        /// minutes; past this, a job still claiming to run is treated as dead.
        static let stalledJobTimeout: TimeInterval = 4 * 60
        /// How often those deadlines are re-checked.
        static let watchdogInterval: TimeInterval = 5
        /// Phase changes cross-fade rather than cut, whatever triggered them.
        static let transitionAnimation: Animation = .easeInOut(duration: 0.4)

        static let reportKeyPrefix = "yearInReview.report."
        static let inFlightJobIdKeyPrefix = "yearInReview.inFlightJobId."
        static let presentedKeyPrefix = "yearInReview.presented."
    }

    private static let logger = Logger(subsystem: "com.strategicinformationservices.Overload", category: "YearInReview")

    let year: Int
    private(set) var state: State = .idle

    /// `yyyy-MM-dd`, the last day covered.
    private let through: String
    private let container: NSPersistentContainer
    private let exporter: any HistoryExporting
    private let backend: YearInReviewBackend
    private let defaults: UserDefaults
    private let pushTokenService: PushTokenRegistering

    private var watchdog: Task<Void, Never>?
    private var observationStarted: Date?
    private var documentSeen = false

    /// Set once the user has granted notification permission. Until then no
    /// token is fetched and none is sent.
    private var pushRequested = false
    /// The job a token should be registered against, once one is observed.
    /// Permission and the submit run in parallel, so either can arrive first.
    private var pushJobId: String?

    init(
        year: Int,
        through: String,
        container: NSPersistentContainer = PersistenceController.shared.container,
        exporter: any HistoryExporting,
        backend: YearInReviewBackend? = nil,
        pushTokenService: PushTokenRegistering? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.year = year
        self.through = through
        self.container = container
        self.exporter = exporter
        self.backend = backend ?? FirebaseYearInReviewBackend()
        self.pushTokenService = pushTokenService ?? PushTokenService(kind: .yearReview)
        self.defaults = defaults
        // A review already on the phone is shown instantly and offline; it is
        // never re-requested.
        if let saved = Self.savedReport(year: year, defaults: defaults) {
            state = .complete(saved)
        }
    }

    /// The real service for `year`, exporting only that year's lifts, in
    /// kilograms — the unit the server expects.
    static func live(year: Int, eligibility: YearInReviewEligibilityService) -> YearInReviewService? {
        guard let interval = eligibility.interval(for: year),
              let through = eligibility.throughDay(for: year) else {
            return nil
        }
        return YearInReviewService(
            year: year,
            through: through,
            exporter: HistoryPayloadBuilder(units: .metric, dateInterval: interval)
        )
    }

    var report: YearInReviewReport? {
        guard case .complete(let report) = state else {
            return nil
        }
        return report
    }

    // MARK: - Auto-presentation

    /// Whether the review has already been opened automatically for `year`.
    /// It is presented on launch once per year; after that only on request.
    static func hasBeenPresented(year: Int, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: Constants.presentedKeyPrefix + String(year))
    }

    static func markPresented(year: Int, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: Constants.presentedKeyPrefix + String(year))
    }

    /// Forgets everything kept on the phone for `year`: the saved review, a
    /// job in flight, and the auto-presentation. For testers, so a review built
    /// early doesn't stand in for the real one in December.
    static func resetSavedState(year: Int, defaults: UserDefaults = .standard) {
        for prefix in [Constants.reportKeyPrefix, Constants.inFlightJobIdKeyPrefix, Constants.presentedKeyPrefix] {
            defaults.removeObject(forKey: prefix + String(year))
        }
    }

    // MARK: - Running

    /// Reattaches to a job still running from an earlier launch.
    func restore() async {
        guard report == nil, let inFlight = defaults.string(forKey: inFlightJobIdKey) else {
            return
        }
        Self.logger.info("restore(): reattaching to \(inFlight, privacy: .public)")
        transition(to: .loading)
        await observe(jobId: inFlight)
    }

    /// Builds the review. The user consented by leaving the consent screen;
    /// this is only called from there. A finished review is never rebuilt.
    func start() async {
        switch state {
        case .loading, .complete:
            return
        case .idle, .failed:
            break
        }
        transition(to: .loading)

        // Minted and persisted before anything can fail, so a lost response
        // still leaves us knowing where to listen.
        let jobId = UUID().uuidString.lowercased()
        defaults.set(jobId, forKey: inFlightJobIdKey)

        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "year_review_submit")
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

        let submission = YearInReviewSubmission(
            jobId: jobId,
            year: year,
            through: through,
            history: history,
            language: Locale.preferredLanguages.first ?? "en"
        )
        do {
            let effectiveJobId = try await backend.submit(submission)
            if effectiveJobId != jobId {
                // A cached review of the same data: listen to the job it names.
                defaults.set(effectiveJobId, forKey: inFlightJobIdKey)
            }
            await observe(jobId: effectiveJobId)
        } catch let error as AnalysisBackendError where error.isDefinitiveRejection {
            fail(message: error.localizedDescription)
        } catch {
            // The job may exist even though the call failed; the watchdog decides.
            Self.logger.warning("start(): submit failed non-definitively, attaching anyway")
            await observe(jobId: jobId)
        }
    }

    /// Starts over with a new job id. Re-submitting a failed job's id would
    /// just hand back that failed job.
    func retry() async {
        stopObserving()
        defaults.removeObject(forKey: inFlightJobIdKey)
        transition(to: .idle)
        await start()
    }

    func stopObserving() {
        watchdog?.cancel()
        watchdog = nil
        backend.stopObserving()
    }

    // MARK: - Internals

    private var inFlightJobIdKey: String {
        Constants.inFlightJobIdKeyPrefix + String(year)
    }

    private func exportHistory() async throws -> String {
        let exporter = exporter
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            container.performBackgroundTask { context in
                do {
                    continuation.resume(returning: try exporter.encodedPayload(context: context))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func observe(jobId: String) async {
        stopObserving()
        await registerPushIfNeeded(jobId: jobId)
        observationStarted = Date()
        documentSeen = false

        do {
            try await backend.observe(jobId: jobId) { [weak self] update in
                self?.handle(update)
            }
        } catch {
            fail(message: String(
                localized: "Couldn't reach your Year in Review. Check your connection and try again.",
                comment: "Year in Review - error - listener could not start"
            ))
            return
        }
        startWatchdog()
    }

    private func handle(_ update: YearInReviewJobUpdate) {
        documentSeen = true
        switch update {
        case .running:
            break
        case .complete(let report):
            finish(report: report)
        case .failed(let message):
            fail(message: message)
        }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Constants.watchdogInterval))
                guard let self, !Task.isCancelled, self.checkForStall() else {
                    return
                }
            }
        }
    }

    /// Whether the job is still worth waiting on.
    private func checkForStall() -> Bool {
        guard state == .loading else {
            return false
        }
        let elapsed = Date().timeIntervalSince(observationStarted ?? Date())
        if !documentSeen, elapsed > Constants.missingDocumentTimeout {
            fail(message: Self.genericFailureMessage)
            return false
        }
        if elapsed > Constants.stalledJobTimeout {
            fail(message: Self.genericFailureMessage)
            return false
        }
        return true
    }

    // MARK: - Push

    /// The user granted notification permission: register for the running
    /// job's push, if a job is already being observed.
    func enablePushNotification() async {
        pushRequested = true
        guard let pushJobId, state == .loading else {
            return
        }
        await pushTokenService.registerIfAuthorized(jobId: pushJobId)
    }

    /// A job is now being observed: register for its push if permission is
    /// already granted. Called with the effective id, so a cached submit
    /// registers against the job that will actually complete.
    private func registerPushIfNeeded(jobId: String) async {
        pushJobId = jobId
        guard pushRequested else {
            return
        }
        await pushTokenService.registerIfAuthorized(jobId: jobId)
    }

    private func finish(report: YearInReviewReport) {
        stopObserving()
        defaults.removeObject(forKey: inFlightJobIdKey)
        if let data = try? JSONEncoder().encode(report) {
            defaults.set(data, forKey: Constants.reportKeyPrefix + String(year))
        }
        transition(to: .complete(report))
    }

    private func fail(message: String) {
        stopObserving()
        defaults.removeObject(forKey: inFlightJobIdKey)
        transition(to: .failed(message: message))
    }

    private func transition(to newState: State) {
        withAnimation(Constants.transitionAnimation) {
            state = newState
        }
    }

    private static func savedReport(year: Int, defaults: UserDefaults) -> YearInReviewReport? {
        guard let data = defaults.data(forKey: Constants.reportKeyPrefix + String(year)) else {
            return nil
        }
        return try? JSONDecoder().decode(YearInReviewReport.self, from: data)
    }

    static var genericFailureMessage: String {
        String(
            localized: "Your Year in Review couldn't be built. Try again.",
            comment: "Year in Review - error - generic failure"
        )
    }
}
