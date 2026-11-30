//
//  YearInReviewServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-11-25.
//

import Testing
@testable import Heavier
import Foundation

@MainActor
struct YearInReviewServiceTests {

    // MARK: - Helpers

    private enum Constants {
        /// Long enough for the mock's near-zero delays to play out.
        static let settleTimeout: TimeInterval = 2
        static let pollInterval: Duration = .milliseconds(20)
    }

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "YearInReviewServiceTests.\(UUID().uuidString)")!
    }

    private func makeService(
        _ scenario: MockYearInReviewBackend.Scenario,
        defaults: UserDefaults? = nil,
        // Optional and built in the body: a default argument is evaluated
        // outside the main actor, where this main-actor type can't be made.
        pushRegistrar: MockPushTokenRegistrar? = nil
    ) -> (YearInReviewService, MockYearInReviewBackend) {
        let backend = MockYearInReviewBackend(scenario: scenario, submitDelay: 0, buildDelay: 0.01)
        let service = YearInReviewService(
            year: 2026,
            through: "2026-12-10",
            container: MockAnalysisStore.container(seeded: false),
            exporter: MockHistoryExporter(),
            backend: backend,
            pushTokenService: pushRegistrar ?? MockPushTokenRegistrar(),
            defaults: defaults ?? freshDefaults()
        )
        return (service, backend)
    }

    /// Waits for the service to leave `.loading`.
    private func settle(_ service: YearInReviewService) async {
        let deadline = Date().addingTimeInterval(Constants.settleTimeout)
        while service.state == .loading, Date() < deadline {
            try? await Task.sleep(for: Constants.pollInterval)
        }
    }

    // MARK: - Flow

    @Test func buildsAndSavesTheReview() async {
        let defaults = freshDefaults()
        let (service, backend) = makeService(.success(.sample), defaults: defaults)

        await service.start()
        await settle(service)

        #expect(service.state == .complete(.sample))
        #expect(backend.submissions.count == 1)
        #expect(backend.submissions.first?.year == 2026)
        #expect(backend.submissions.first?.through == "2026-12-10")

        // A new service for the same year starts from the saved review.
        let (reopened, reopenedBackend) = makeService(.success(.sampleWithoutModel), defaults: defaults)
        #expect(reopened.state == .complete(.sample))
        await reopened.start()
        #expect(reopenedBackend.submissions.isEmpty)
    }

    @Test func serverFailureEndsInFailedState() async {
        let (service, _) = makeService(.serverFailure(message: "boom"))

        await service.start()
        await settle(service)

        #expect(service.state == .failed(message: "boom"))
    }

    @Test func rejectionFailsWithoutWaiting() async {
        let (service, _) = makeService(.rejected(message: "too few days"))

        await service.start()

        #expect(service.state == .failed(message: "too few days"))
    }

    @Test func retryAfterFailureMintsANewJob() async {
        let (service, backend) = makeService(.serverFailure())

        await service.start()
        await settle(service)
        await service.retry()
        await settle(service)

        #expect(backend.submissions.count == 2)
        #expect(backend.submissions[0].jobId != backend.submissions[1].jobId)
    }

    // MARK: - Push

    @Test func registersForThePushOnceAllowed() async {
        let registrar = MockPushTokenRegistrar()
        let (service, backend) = makeService(.success(.sample), pushRegistrar: registrar)

        // Permission answered before the job exists: registration waits for it.
        await service.enablePushNotification()
        #expect(registrar.registeredJobIds.isEmpty)

        await service.start()
        await settle(service)

        #expect(registrar.registeredJobIds == backend.submissions.map(\.jobId))
    }

    @Test func noPushRegistrationWithoutPermission() async {
        let registrar = MockPushTokenRegistrar()
        let (service, _) = makeService(.success(.sample), pushRegistrar: registrar)

        await service.start()
        await settle(service)

        #expect(registrar.registeredJobIds.isEmpty)
    }

    @Test func resetForgetsTheSavedReviewAndThePresentation() async {
        let defaults = freshDefaults()
        let (service, _) = makeService(.success(.sample), defaults: defaults)
        await service.start()
        await settle(service)
        YearInReviewService.markPresented(year: 2026, defaults: defaults)

        YearInReviewService.resetSavedState(year: 2026, defaults: defaults)

        let (reopened, _) = makeService(.success(.sample), defaults: defaults)
        #expect(reopened.state == .idle)
        #expect(!YearInReviewService.hasBeenPresented(year: 2026, defaults: defaults))
    }

    @Test func autoPresentationIsRememberedPerYear() {
        let defaults = freshDefaults()

        #expect(!YearInReviewService.hasBeenPresented(year: 2026, defaults: defaults))
        YearInReviewService.markPresented(year: 2026, defaults: defaults)
        #expect(YearInReviewService.hasBeenPresented(year: 2026, defaults: defaults))
        #expect(!YearInReviewService.hasBeenPresented(year: 2027, defaults: defaults))
    }
}

// MARK: - Report decoding

struct YearInReviewReportTests {

    /// The `review` map as the worker writes it — see docs/year-in-review-api.md.
    private func reviewMap(schemaVersion: Int = 1, muscleGroup: String = "legs") -> [String: Any] {
        [
            "schemaVersion": schemaVersion,
            "year": 2026,
            "through": "2026-11-25",
            "units": "kg",
            "trainingDays": 142,
            "firstDay": "2026-01-03",
            "lastDay": "2026-11-24",
            "averageDaysPerWeek": 3,
            "exerciseCount": 37,
            "totalSets": 2410,
            "totalReps": 19876,
            "totalVolume": 512340.5,
            "favoriteExercises": [["exerciseId": "ex-1", "name": "Sentadilla", "days": 61, "sets": 310]],
            "mostImproved": [[
                "exerciseId": "ex-2", "name": "Deadlift",
                "startEstimatedOneRepMax": 140.0, "endEstimatedOneRepMax": 175.0, "fractionGained": 0.25
            ]],
            "busiestMonth": ["month": 3, "days": 18],
            "longestWeekStreak": 14,
            "muscleGroups": [["muscleGroup": muscleGroup, "sets": 820, "fraction": 0.34]],
            "persona": NSNull()
        ]
    }

    @Test func decodesTheWorkersShape() throws {
        let report = try YearInReviewReport.decode(firestoreMap: reviewMap())

        #expect(report.trainingDays == 142)
        // An integral double arrives from Firestore as an integer; it still decodes.
        #expect(report.averageDaysPerWeek == 3)
        #expect(report.favoriteExercises.first?.name == "Sentadilla")
        #expect(report.mostImproved.first?.fractionGained == 0.25)
        #expect(report.muscleGroups?.first?.muscleGroup == .legs)
        #expect(report.persona == nil)
    }

    @Test func unknownMuscleGroupFallsBackToOther() throws {
        let report = try YearInReviewReport.decode(firestoreMap: reviewMap(muscleGroup: "neck"))
        #expect(report.muscleGroups?.first?.muscleGroup == .other)
    }

    @Test func refusesAnUnknownSchemaVersion() {
        #expect(throws: (any Error).self) {
            try YearInReviewReport.decode(firestoreMap: reviewMap(schemaVersion: 2))
        }
    }
}

// MARK: - Pages

struct YearInReviewPageTests {

    @Test func beforeTheReviewOnlyTitleAndBuildingPages() {
        #expect(YearInReviewPage.pages(for: nil) == [.titleCard, .trainingDays])
    }

    @Test func aFullReviewShowsEveryPageInOrder() {
        #expect(YearInReviewPage.pages(for: .sample) == YearInReviewPage.allCases)
    }

    @Test func pagesWithoutDataAreSkipped() {
        let pages = YearInReviewPage.pages(for: .sampleWithoutModel)

        #expect(!pages.contains(.muscleGroups))
        #expect(!pages.contains(.persona))
        #expect(!pages.contains(.mostImproved))
        #expect(pages.first == .titleCard)
        #expect(pages.last == .finale)
    }
}

// MARK: - Formatting

struct YearInReviewFormatterTests {

    private let english = Locale(identifier: "en_US")
    private let german = Locale(identifier: "de_DE")

    @Test func weightsConvertToTheUsersUnit() {
        let pounds = YearInReviewFormatter(units: .imperial, locale: english)
        let kilograms = YearInReviewFormatter(units: .metric, locale: english)

        #expect(kilograms.weight(kilograms: 100) == "100")
        #expect(pounds.convert(kilograms: 100) > 220)
        #expect(pounds.convert(kilograms: 100) < 221)
    }

    @Test func numbersFollowTheLocale() {
        #expect(YearInReviewFormatter(units: .metric, locale: english).integer(487_250) == "487,250")
        #expect(YearInReviewFormatter(units: .metric, locale: german).integer(487_250) == "487.250")
        #expect(YearInReviewFormatter(units: .metric, locale: german).oneDecimal(3.1) == "3,1")
    }

    @Test func gainsAreSignedPercentages() {
        let formatter = YearInReviewFormatter(units: .metric, locale: english)
        #expect(formatter.signedPercent(0.304) == "+30%")
        #expect(formatter.percent(0.34) == "34%")
    }

    @Test func monthNamesAreLocalized() {
        #expect(YearInReviewFormatter(units: .metric, locale: english).monthName(3) == "March")
        #expect(YearInReviewFormatter(units: .metric, locale: german).monthName(3) == "März")
        #expect(YearInReviewFormatter(units: .metric, locale: english).monthName(13) == "")
    }
}

// MARK: - Opening requests

@MainActor
struct YearInReviewRequestTests {

    @Test func pushTapSkipsTheTitleCardButTheBannerDoesNot() {
        let coordinator = NotificationCoordinator.shared
        defer { coordinator.pendingYearInReview = nil }

        coordinator.handleYearReviewCompleteNotification(year: 2026)
        #expect(coordinator.pendingYearInReview == YearInReviewRequest(year: 2026, opensOnContent: true))

        coordinator.requestYearInReview(year: 2026)
        #expect(coordinator.pendingYearInReview == YearInReviewRequest(year: 2026, opensOnContent: false))
    }
}
