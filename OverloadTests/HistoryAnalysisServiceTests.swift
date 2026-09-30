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
        description.type = NSInMemoryStoreType
        let container = NSPersistentContainer(name: "Overload", managedObjectModel: sharedCoreDataTestModel)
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

    /// The bug this guards: eligibility used to be measured against `Date()`
    /// read inside a computed property, which observation can't see. A report
    /// screen opened during the cooldown kept showing the "your next analysis
    /// is available…" footer — with no generate button — long after the date
    /// it named, because nothing ever invalidated the view.
    @Test func becomesEligibleWhenTheClockPassesTheCooldownWithoutARelaunch() throws {
        let container = createContainer()
        let context = container.viewContext
        let reportDate = Date()
        createReport(context: context, date: reportDate)
        try context.save()

        var now = reportDate
        let service = HistoryAnalysisService(container: container, dateProvider: { now })

        #expect(!service.canGenerateNewReport)

        // The same process, a fortnight later — no relaunch, no new report.
        now = reportDate.addingTimeInterval(15 * 24 * 60 * 60)
        #expect(!service.canGenerateNewReport, "eligibility should be measured, not guessed, until it is refreshed")

        service.refreshEligibility()
        #expect(service.canGenerateNewReport)
    }

    @Test func staysIneligibleWhenRefreshedInsideTheCooldown() throws {
        let container = createContainer()
        let context = container.viewContext
        let reportDate = Date()
        createReport(context: context, date: reportDate)
        try context.save()

        var now = reportDate
        let service = HistoryAnalysisService(container: container, dateProvider: { now })

        now = reportDate.addingTimeInterval(13 * 24 * 60 * 60)
        service.refreshEligibility()

        #expect(!service.canGenerateNewReport)
        #expect(
            service.nextEligibleDate
                == Calendar.current.startOfDay(for: reportDate.addingTimeInterval(14 * 24 * 60 * 60))
        )
    }

    /// The footer names a *day*. Gating on the instant two weeks after the
    /// report meant a report generated at six in the evening left the screen
    /// saying "available September 6" all through September 6 — the date had
    /// arrived, the button hadn't.
    @Test func isEligibleFromTheStartOfTheDayTheFooterNames() throws {
        let calendar = Calendar.current
        let container = createContainer()
        let context = container.viewContext

        // Two weeks ago, in the evening.
        let evening = calendar.date(
            bySettingHour: 18, minute: 30, second: 0,
            of: Date().addingTimeInterval(-14 * 24 * 60 * 60)
        )
        let reportDate = try #require(evening)
        createReport(context: context, date: reportDate)
        try context.save()

        // The morning of the day the footer names — before the report's own
        // hour, but on the named day.
        let morning = try #require(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date()))
        let service = HistoryAnalysisService(container: container, dateProvider: { morning })

        #expect(service.canGenerateNewReport)
    }

    /// A report dated in the future — a device with a wrong clock when it was
    /// written, or one restored that way — used to hold the cooldown open
    /// past any wait or relaunch, leaving a footer naming a date that never
    /// arrived and no button beside it.
    @Test func ignoresAReportDatedInTheFuture() throws {
        let container = createContainer()
        let context = container.viewContext
        let now = Date()
        createReport(context: context, date: now.addingTimeInterval(365 * 24 * 60 * 60))
        try context.save()

        let service = HistoryAnalysisService(container: container, dateProvider: { now })

        #expect(service.canGenerateNewReport == false)
        #expect(
            service.nextEligibleDate
                == Calendar.current.startOfDay(for: now.addingTimeInterval(14 * 24 * 60 * 60)),
            "the cooldown should count from now, not from a date a year out"
        )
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
