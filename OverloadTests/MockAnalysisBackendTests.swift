//
//  MockAnalysisBackendTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-24.
//

import Testing
@testable import Heavier
import CoreData
import Foundation

/// Covers the fake used to drive the analysis screen in previews and the
/// simulator. Two things are worth pinning down: the seeded store is a real
/// one (a preview whose context can't resolve an entity traps rather than
/// fails), and each scenario lands the service in the state it claims to.
@MainActor
struct MockAnalysisBackendTests {

    private enum Constants {
        /// Long enough for the fake's zero-delay run to finish, short enough
        /// that a hung test fails rather than hangs.
        static let timeout: TimeInterval = 5.0
        /// How often the state is re-read while waiting.
        static let pollInterval: TimeInterval = 0.02
    }

    /// Fast fakes: the on-screen delays exist to be watched, not waited on.
    private func service(
        _ scenario: MockAnalysisBackend.Scenario,
        seedHistory: Bool = true
    ) -> HistoryAnalysisService {
        HistoryAnalysisService(
            container: MockAnalysisStore.container(seeded: seedHistory),
            payloadBuilder: MockHistoryExporter(),
            pushTokenService: MockPushTokenRegistrar(),
            backend: MockAnalysisBackend(scenario: scenario, submitDelay: 0.0, stepDelay: 0.0)
        )
    }

    /// Waits for the service to leave `.submitting`/`.running`.
    private func awaitTerminalState(_ service: HistoryAnalysisService) async -> HistoryAnalysisService.State {
        let deadline = Date().addingTimeInterval(Constants.timeout)
        while service.isBusy, Date() < deadline {
            try? await Task.sleep(for: .seconds(Constants.pollInterval))
        }
        return service.state
    }

    // MARK: - The seeded store

    @Test func seededStoreProducesStatsWithoutTrapping() {
        let container = MockAnalysisStore.container(seeded: true)

        let stats = AnalysisStatsService(context: container.viewContext).stats()

        #expect(stats.liftCount > 0)
        #expect(stats.uniqueExercises > 0)
        // The whole point of seeding: the analysis screen is reachable.
        #expect(stats.isEligibleForAnalysis)
    }

    @Test func unseededStoreIsNotEligible() {
        let container = MockAnalysisStore.container(seeded: false)

        let stats = AnalysisStatsService(context: container.viewContext).stats()

        #expect(stats == .empty)
        #expect(!stats.isEligibleForAnalysis)
    }

    // MARK: - Scenarios

    @Test func successRunsToACompletedReport() async {
        let service = service(.success())

        await service.generate()
        let state = await awaitTerminalState(service)

        #expect(state == .complete(report: MockAnalysisBackend.sampleReport))
        // Completing persists the report, so the screen has it on next launch.
        #expect(service.records.count == 1)
        #expect(!service.canGenerateNewReport)
    }

    /// The footer's "Generate anyway" path: the user has read the date, been
    /// warned, and asked for the report regardless.
    @Test func generatingAnywayRunsInsideTheCooldown() async {
        let service = service(.success())

        await service.generate()
        _ = await awaitTerminalState(service)
        #expect(!service.canGenerateNewReport)

        // Without the override this is a no-op, and the second report never
        // lands.
        await service.generate()
        _ = await awaitTerminalState(service)
        #expect(service.records.count == 1)

        await service.generate(ignoringCooldown: true)
        let state = await awaitTerminalState(service)

        #expect(state == .complete(report: MockAnalysisBackend.sampleReport))
        #expect(service.records.count == 2)
    }

    @Test func serverFailureLandsInTheFailedState() async {
        let service = service(.serverFailure(message: "ran out of time"))

        await service.generate()
        let state = await awaitTerminalState(service)

        #expect(state == .failed(message: "ran out of time"))
        #expect(service.records.isEmpty)
    }

    @Test func aRejectedSubmitFailsWithoutWaitingForAJob() async {
        let service = service(.rejected(message: "no history"))

        await service.generate()

        // Definitive: no listener, no watchdog, no wait.
        #expect(service.state == .failed(message: "no history"))
    }

    @Test func aCachedJobIsFollowedToItsReport() async {
        let backend = MockAnalysisBackend(scenario: .cached(), submitDelay: 0.0, stepDelay: 0.0)
        let service = HistoryAnalysisService(
            container: MockAnalysisStore.container(),
            payloadBuilder: MockHistoryExporter(),
            pushTokenService: MockPushTokenRegistrar(),
            backend: backend
        )

        await service.generate()
        let state = await awaitTerminalState(service)

        #expect(state == .complete(report: MockAnalysisBackend.sampleReport))
        // The service must have switched to the id the server named.
        #expect(backend.lastIssuedJobId?.hasPrefix("cached-") == true)
    }

    @Test func anExportFailureIsReportedBeforeAnythingIsSubmitted() async {
        let service = HistoryAnalysisService(
            container: MockAnalysisStore.container(),
            payloadBuilder: MockHistoryExporter(error: HistoryPayloadError.noHistory),
            pushTokenService: MockPushTokenRegistrar(),
            backend: MockAnalysisBackend(scenario: .success(), submitDelay: 0.0, stepDelay: 0.0)
        )

        await service.generate()

        #expect(service.state == .failed(message: HistoryPayloadError.noHistory.localizedDescription))
    }

    // MARK: - Assembly

    @Test func mockFactoryStartsOnAnExistingReportWhenGivenOne() {
        let service = HistoryAnalysisService.mock(
            .success(),
            existingReports: [
                HistoryAnalysisService.ReportRecord(date: Date(), report: "an earlier report")
            ]
        )

        #expect(service.state == .complete(report: "an earlier report"))
        // Inside the cooldown, so the screen shows the wait rather than the
        // generate button.
        #expect(!service.canGenerateNewReport)
    }

    @Test func mockFactoryExposesTheContextThePreviewNeeds() {
        let service = HistoryAnalysisService.mock()

        let stats = AnalysisStatsService(context: service.viewContext).stats()

        #expect(stats.isEligibleForAnalysis)
    }
}
