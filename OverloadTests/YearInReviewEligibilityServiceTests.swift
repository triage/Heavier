//
//  YearInReviewEligibilityServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-11-25.
//

import Testing
@testable import Heavier
import CoreData

struct YearInReviewEligibilityServiceTests {

    // MARK: - Helpers

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func createContext() -> NSManagedObjectContext {
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        let container = NSPersistentContainer(name: "Overload", managedObjectModel: sharedCoreDataTestModel)
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        }
        return container.newBackgroundContext()
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func service(context: NSManagedObjectContext? = nil, now: Date) -> YearInReviewEligibilityService {
        YearInReviewEligibilityService(
            context: context ?? createContext(),
            calendar: calendar,
            dateProvider: { now }
        )
    }

    private func logLifts(on days: [Date], context: NSManagedObjectContext) throws {
        let exercise = Exercise(context: context)
        exercise.id = UUID()
        exercise.name = "Squat"
        for day in days {
            let lift = Lift(context: context)
            lift.id = UUID()
            lift.exercise = exercise
            lift.timestamp = day
            lift.sets = 3
            lift.reps = 5
            lift.weight = 100
        }
        try context.save()
    }

    // MARK: - Season

    @Test func decemberReviewsTheCurrentYear() {
        #expect(service(now: date(2026, 12, 1)).seasonYear() == 2026)
        #expect(service(now: date(2026, 12, 31)).seasonYear() == 2026)
    }

    @Test func januaryStillOffersTheYearJustEnded() {
        #expect(service(now: date(2027, 1, 15)).seasonYear() == 2026)
    }

    @Test func outsideTheSeasonThereIsNothingToOffer() {
        #expect(service(now: date(2026, 11, 30)).seasonYear() == nil)
        #expect(service(now: date(2027, 2, 1)).seasonYear() == nil)
        #expect(service(now: date(2026, 7, 4)).seasonYear() == nil)
    }

    @Test func reviewYearIgnoresTheSeasonForTheTesterOverride() {
        // November: out of season, but an override reviews the year so far.
        #expect(YearInReviewEligibilityService.reviewYear(at: date(2026, 11, 30), calendar: calendar) == 2026)
        #expect(YearInReviewEligibilityService.reviewYear(at: date(2026, 12, 5), calendar: calendar) == 2026)
        // January still means the year just ended.
        #expect(YearInReviewEligibilityService.reviewYear(at: date(2027, 1, 5), calendar: calendar) == 2026)
    }

    // MARK: - Interval

    @Test func intervalRunsToNowDuringTheYear() {
        let now = date(2026, 12, 10)
        let interval = service(now: now).interval(for: 2026)

        #expect(interval?.start == date(2026, 1, 1, hour: 0))
        #expect(interval?.end == now)
        #expect(service(now: now).throughDay(for: 2026) == "2026-12-10")
    }

    @Test func intervalCoversTheWholeOfAFinishedYear() {
        let interval = service(now: date(2027, 1, 20)).interval(for: 2026)

        #expect(interval?.end == date(2027, 1, 1, hour: 0))
        #expect(service(now: date(2027, 1, 20)).throughDay(for: 2026) == "2026-12-31")
    }

    // MARK: - Training days

    @Test func countsDistinctDaysWithinTheYearOnly() throws {
        let context = createContext()
        let inYear = (1...9).map { date(2026, 3, $0) }
        try logLifts(
            on: inYear
                + [date(2026, 3, 1, hour: 18)]  // a second session on a day already counted
                + [date(2025, 12, 31)]          // last year
                + [date(2027, 1, 2)],           // after the review's end
            context: context
        )
        let eligibility = service(context: context, now: date(2027, 1, 10))

        #expect(eligibility.trainingDays(in: 2026) == 9)
        #expect(!eligibility.isEligible(year: 2026))
        #expect(eligibility.eligibleYear() == nil)
    }

    @Test func tenTrainingDaysInSeasonIsEligible() throws {
        let context = createContext()
        try logLifts(on: (1...YearInReviewEligibilityService.Constants.minimumTrainingDays).map { date(2026, 5, $0) },
                     context: context)

        #expect(service(context: context, now: date(2026, 12, 2)).eligibleYear() == 2026)
        // Same history, out of season.
        #expect(service(context: context, now: date(2026, 10, 2)).eligibleYear() == nil)
    }
}
