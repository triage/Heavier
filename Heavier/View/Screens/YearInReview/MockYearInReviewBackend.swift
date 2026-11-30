//
//  MockYearInReviewBackend.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import Foundation

/// A fake for everything a Year in Review sends off the phone. The real
/// `YearInReviewService` runs on top of it, so previews and `-mockYearInReview`
/// exercise the shipping state machine with canned data.
@MainActor
final class MockYearInReviewBackend: YearInReviewBackend {

    enum Constants {
        /// How long the fake submit takes.
        static let submitDelay: TimeInterval = 0.6
        /// How long the fake worker takes. Long enough to see the loading
        /// animation, short enough not to wait on.
        static let buildDelay: TimeInterval = 2.5
    }

    enum Scenario {
        case success(YearInReviewReport = .sample)
        /// Submitted, then the job reports a server-side failure.
        case serverFailure(message: String = "Your year in review could not be built. Please try again.")
        /// Refused outright, e.g. too few training days.
        case rejected(message: String = "needs at least 10 training days in the year; this one has 4")
    }

    private let scenario: Scenario
    private let submitDelay: TimeInterval
    private let buildDelay: TimeInterval
    private var delivery: Task<Void, Never>?

    private(set) var submissions = [YearInReviewSubmission]()

    init(
        scenario: Scenario = .success(),
        submitDelay: TimeInterval = Constants.submitDelay,
        buildDelay: TimeInterval = Constants.buildDelay
    ) {
        self.scenario = scenario
        self.submitDelay = submitDelay
        self.buildDelay = buildDelay
    }

    func submit(_ submission: YearInReviewSubmission) async throws -> String {
        submissions.append(submission)
        try? await Task.sleep(for: .seconds(submitDelay))
        if case .rejected(let message) = scenario {
            throw AnalysisBackendError.rejected(message: message)
        }
        return submission.jobId
    }

    func observe(jobId: String, onUpdate: @escaping @MainActor (YearInReviewJobUpdate) -> Void) async throws {
        stopObserving()
        delivery = Task { [scenario, buildDelay] in
            onUpdate(.running)
            try? await Task.sleep(for: .seconds(buildDelay))
            guard !Task.isCancelled else {
                return
            }
            switch scenario {
            case .success(let report):
                onUpdate(.complete(report))
            case .serverFailure(let message):
                onUpdate(.failed(message: message))
            case .rejected:
                break
            }
        }
    }

    func stopObserving() {
        delivery?.cancel()
        delivery = nil
    }
}

extension YearInReviewService {

    /// A service wired entirely to fakes, safe in previews and a simulator
    /// without Firebase. Uses a throwaway `UserDefaults` suite so a mock run
    /// never touches the user's saved review.
    ///
    /// - Parameter saved: a review to start from, as if built earlier.
    static func mock(
        _ scenario: MockYearInReviewBackend.Scenario = .success(),
        saved: YearInReviewReport? = nil,
        year: Int = YearInReviewReport.sample.year
    ) -> YearInReviewService {
        let defaults = UserDefaults(suiteName: "yearInReview.mock.\(UUID().uuidString)") ?? .standard
        if let saved, let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Constants.reportKeyPrefix + String(year))
        }
        return YearInReviewService(
            year: year,
            through: "\(year)-12-31",
            container: MockAnalysisStore.container(seeded: true),
            exporter: MockHistoryExporter(),
            backend: MockYearInReviewBackend(scenario: scenario),
            pushTokenService: MockPushTokenRegistrar(),
            defaults: defaults
        )
    }
}

#if DEBUG
extension YearInReviewService {

    /// Scheme launch argument that presents the Year in Review on launch, off
    /// canned data, whatever the date or history: `-mockYearInReview` followed
    /// by `success` (default), `saved`, `failure`, or `rejected`.
    static let launchArgumentFlag = "-mockYearInReview"

    static func launchArgumentConfigured() -> YearInReviewService? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: launchArgumentFlag) else {
            return nil
        }
        let name = arguments.indices.contains(index + 1) ? arguments[index + 1] : "success"
        switch name {
        case "saved":
            return .mock(saved: .sample)
        case "failure":
            return .mock(.serverFailure())
        case "rejected":
            return .mock(.rejected())
        default:
            return .mock()
        }
    }
}
#endif
