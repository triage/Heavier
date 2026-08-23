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
}
