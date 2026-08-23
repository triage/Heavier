//
//  HistoryAnalysisServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-22.
//

import Testing
@testable import Heavier
import CoreData

@MainActor
struct HistoryAnalysisServiceTests {

    // MARK: - Test Helpers

    private func createContainer() -> NSPersistentContainer {
        let description = NSPersistentStoreDescription()
        description.url = URL(fileURLWithPath: "/dev/null")
        let container = NSPersistentContainer(name: "Overload")
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        }
        return container
    }

    @discardableResult
    private func createReport(context: NSManagedObjectContext, date: Date, report: String = "report") -> AnalysisReport {
        let managed = AnalysisReport(context: context)
        managed.id = UUID()
        managed.date = date
        managed.report = report
        return managed
    }

    // MARK: - Initial state

    @Test func startsIdleWithNoSavedReports() {
        let container = createContainer()
        let service = HistoryAnalysisService(container: container)

        #expect(service.state == .idle)
        #expect(service.records.isEmpty)
        #expect(service.lastReportDate == nil)
        #expect(service.canGenerateNewReport)
    }

    @Test func startsCompleteWhenAReportIsAlreadySaved() throws {
        let container = createContainer()
        let context = container.viewContext
        createReport(context: context, date: Date(), report: "an earlier report")
        try context.save()

        let service = HistoryAnalysisService(container: container)

        #expect(service.state == .complete(report: "an earlier report"))
    }

    @Test func showsTheMostRecentReportWhenSeveralAreSaved() throws {
        let container = createContainer()
        let context = container.viewContext
        createReport(context: context, date: Date().addingTimeInterval(-30 * 24 * 60 * 60), report: "oldest")
        createReport(context: context, date: Date().addingTimeInterval(-15 * 24 * 60 * 60), report: "middle")
        createReport(context: context, date: Date(), report: "newest")
        try context.save()

        let service = HistoryAnalysisService(container: container)

        #expect(service.state == .complete(report: "newest"))
        #expect(service.records.count == 3)
    }

    // MARK: - Regeneration cooldown

    @Test func refusesANewReportWithinTheTwoWeekCooldown() throws {
        let container = createContainer()
        let context = container.viewContext
        createReport(context: context, date: Date().addingTimeInterval(-7 * 24 * 60 * 60))
        try context.save()

        let service = HistoryAnalysisService(container: container)

        #expect(!service.canGenerateNewReport)
        #expect(service.nextEligibleDate != nil)
    }

    @Test func allowsANewReportOnceTwoWeeksHavePassed() throws {
        let container = createContainer()
        let context = container.viewContext
        createReport(context: context, date: Date().addingTimeInterval(-15 * 24 * 60 * 60))
        try context.save()

        let service = HistoryAnalysisService(container: container)

        #expect(service.canGenerateNewReport)
    }

    // MARK: - Push registration
    //
    // The permission dialog and the submit race freely: either can finish
    // first. Whichever finishes second has to be the one that registers, or a
    // user who answers the prompt slowly never gets their notification.

    private final class SpyRegistrar: PushTokenRegistering {
        private(set) var registered: [String] = []
        func registerIfAuthorized(jobId: String) async {
            registered.append(jobId)
        }
    }

    @Test func registersThePushTokenWhenThePromptIsAnsweredBeforeTheJobIsKnown() async {
        let registrar = SpyRegistrar()
        let service = HistoryAnalysisService(container: createContainer(), pushTokenService: registrar)

        await service.enablePushNotification()
        await service.registerPushIfNeeded(jobId: "job-1")

        #expect(registrar.registered == ["job-1"])
    }

    @Test func registersThePushTokenWhenTheJobIsKnownBeforeThePromptIsAnswered() async {
        let registrar = SpyRegistrar()
        let service = HistoryAnalysisService(container: createContainer(), pushTokenService: registrar)

        await service.registerPushIfNeeded(jobId: "job-1")
        await service.enablePushNotification()

        #expect(registrar.registered == ["job-1"])
    }

    @Test func doesNotRegisterAPushTokenTheUserNeverAskedFor() async {
        let registrar = SpyRegistrar()
        let service = HistoryAnalysisService(container: createContainer(), pushTokenService: registrar)

        await service.registerPushIfNeeded(jobId: "job-1")

        #expect(registrar.registered.isEmpty)
    }

    @Test func registersAgainstTheJobIdTheServerNamed() async {
        // A cached submit hands back an earlier job's id. The token has to go
        // to the job that will actually complete, not the one we minted.
        let registrar = SpyRegistrar()
        let service = HistoryAnalysisService(container: createContainer(), pushTokenService: registrar)

        await service.enablePushNotification()
        await service.registerPushIfNeeded(jobId: "minted-id")
        await service.registerPushIfNeeded(jobId: "server-id")

        #expect(registrar.registered == ["minted-id", "server-id"])
    }
}
