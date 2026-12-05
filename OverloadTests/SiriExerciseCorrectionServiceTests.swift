//
//  SiriExerciseCorrectionServiceTests.swift
//  HeavierTests
//

import Testing
import Foundation
import CoreData
@testable import Heavier

struct SiriExerciseCorrectionServiceTests {
    private enum Constants {
        /// Start of the simulated retry streak.
        static let start = Date(timeIntervalSince1970: 1_700_000_000)
        /// A gap between two Siri attempts in the same retry streak.
        static let shortGap: TimeInterval = 30
        /// A gap long enough that an earlier abandoned attempt is unrelated.
        static let longGap: TimeInterval = 60 * 60
        /// More attempts than one check may carry.
        static let tooManyAttempts = 8
        /// The most attempts one check carries.
        static let maxAttemptsPerCheck = 5
        /// Time between the last failed Siri attempt and the user saving the lift by hand.
        static let manualEntryGap: TimeInterval = 90
        /// How far back a backfilled lift is dated: yesterday's workout.
        static let backfillAge: TimeInterval = 24 * 60 * 60
        /// Time spent on an exercise screen: longer than the attempt window, so a test can
        /// show the streak is measured from when the screen opened, not when it closed.
        static let viewDwell: TimeInterval = 10 * 60
    }

    /// Mutable clock so a test can move "now" between calls.
    private final class Clock {
        var now = Constants.start
    }

    /// Records the checks sent to the cloud and answers with canned verdicts.
    private final class FakeChecker {
        var sent: [SiriExerciseCorrectionService.Check] = []
        var verdicts: (SiriExerciseCorrectionService.Check) throws -> [Bool] = { check in
            check.attempts.map { _ in true }
        }

        func check(_ check: SiriExerciseCorrectionService.Check) async throws -> [Bool] {
            sent.append(check)
            return try verdicts(check)
        }
    }

    private struct Offline: Error {}

    private func makeDefaults() -> UserDefaults {
        let suite = "SiriExerciseCorrectionServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func createContext() -> NSManagedObjectContext {
        TestCoreDataStack().persistentContainer.newBackgroundContext()
    }

    private func makeService(
        context: NSManagedObjectContext,
        defaults: UserDefaults? = nil,
        clock: Clock = Clock(),
        checker: FakeChecker = FakeChecker()
    ) -> SiriExerciseCorrectionService {
        SiriExerciseCorrectionService(
            context: context,
            defaults: defaults ?? makeDefaults(),
            dateProvider: { clock.now },
            checker: { try await checker.check($0) }
        )
    }

    @discardableResult
    private func createExercise(_ name: String, liftCount: Int, context: NSManagedObjectContext) -> Exercise {
        context.performAndWait {
            let exercise = Exercise(context: context)
            exercise.name = name
            exercise.id = UUID()
            for _ in 0..<liftCount {
                let lift = Lift(context: context)
                lift.id = UUID()
                lift.timestamp = Constants.start
                lift.exercise = exercise
            }
            return exercise
        }
    }

    private func corrections(_ context: NSManagedObjectContext) -> [String: String] {
        context.performAndWait {
            let all = (try? context.fetch(ExerciseNameCorrection.fetchRequest())) ?? []
            return Dictionary(uniqueKeysWithValues: all.compactMap { correction in
                correction.heardName.map { ($0, correction.exercise?.name ?? "") }
            })
        }
    }

    // MARK: - Checks

    @Test func successQueuesCheckOfEarlierAttempts() throws {
        let context = createContext()
        let legCurl = createExercise("Leg Curl", liftCount: 3, context: context)
        let clock = Clock()
        let service = makeService(context: context, clock: clock)

        let first = UUID()
        service.recordAttempt(id: first, heardName: " drag  curl ")
        clock.now += Constants.shortGap
        let second = UUID()
        service.recordAttempt(id: second, heardName: "Leg Press")
        service.recordMatch(id: second, exercise: createExercise("Leg Press", liftCount: 7, context: context))
        clock.now += Constants.shortGap
        let success = UUID()
        service.recordAttempt(id: success, heardName: "leg curl")
        service.recordMatch(id: success, exercise: legCurl)

        let check = try #require(service.recordSuccess(id: success, exerciseName: "Leg Curl"))

        typealias CheckedAttempt = SiriExerciseCorrectionService.Check.CheckedAttempt
        #expect(check.exerciseName == "Leg Curl")
        #expect(check.attempts == [
            CheckedAttempt(heardName: "drag curl", liftCount: 0, secondsBefore: 2 * Constants.shortGap),
            CheckedAttempt(heardName: "Leg Press", liftCount: 7, secondsBefore: Constants.shortGap),
        ])
        #expect(service.pendingChecks() == [check])
        #expect(service.recentAttempts().isEmpty)
    }

    @Test func attemptsWithTheRecordedNameAreNotChecked() {
        let service = makeService(context: createContext())
        service.recordAttempt(id: UUID(), heardName: "LEG CURL")

        #expect(service.recordSuccess(id: UUID(), exerciseName: "Leg Curl") == nil)
        #expect(service.pendingChecks().isEmpty)
    }

    @Test func staleAttemptsAreNotChecked() {
        let clock = Clock()
        let service = makeService(context: createContext(), clock: clock)
        service.recordAttempt(id: UUID(), heardName: "drag curl")
        clock.now += Constants.longGap

        #expect(service.recordSuccess(id: UUID(), exerciseName: "Leg Curl") == nil)
    }

    @Test func checkCarriesOnlyTheMostRecentAttempts() {
        let clock = Clock()
        let service = makeService(context: createContext(), clock: clock)
        for i in 0..<Constants.tooManyAttempts {
            service.recordAttempt(id: UUID(), heardName: "attempt \(i)")
            clock.now += 1
        }

        let check = service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        #expect(check?.attempts.count == Constants.maxAttemptsPerCheck)
        #expect(check?.attempts.last?.heardName == "attempt \(Constants.tooManyAttempts - 1)")
    }

    // MARK: - Opened in the app after failed Siri attempts

    @Test func viewedExerciseIsCheckedWhenItsScreenCloses() throws {
        let clock = Clock()
        let service = makeService(context: createContext(), clock: clock)
        service.recordAttempt(id: UUID(), heardName: "drag curl")
        clock.now += Constants.shortGap
        service.recordAttempt(id: UUID(), heardName: "drag curls")
        clock.now += Constants.manualEntryGap

        service.exerciseViewStarted(exerciseName: "Leg Curl")
        #expect(service.pendingChecks().isEmpty)
        clock.now += Constants.viewDwell
        let check = try #require(service.exerciseViewEnded())

        typealias CheckedAttempt = SiriExerciseCorrectionService.Check.CheckedAttempt
        #expect(check.recordedVia == .appViewed)
        #expect(check.exerciseName == "Leg Curl")
        #expect(check.attempts == [
            CheckedAttempt(heardName: "drag curl", liftCount: 0, secondsBefore: Constants.shortGap + Constants.manualEntryGap),
            CheckedAttempt(heardName: "drag curls", liftCount: 0, secondsBefore: Constants.manualEntryGap),
        ])
        #expect(service.pendingChecks() == [check])
        #expect(service.recentAttempts().isEmpty)
        #expect(service.viewedExercise() == nil)
    }

    @Test func viewWithoutFailedAttemptsChecksNothing() {
        let service = makeService(context: createContext())

        service.exerciseViewStarted(exerciseName: "Leg Curl")

        #expect(service.viewedExercise() == nil)
        #expect(service.exerciseViewEnded() == nil)
        #expect(service.pendingChecks().isEmpty)
    }

    @Test func liftRecordedFromTheViewedScreenClaimsTheStreak() throws {
        let clock = Clock()
        let service = makeService(context: createContext(), clock: clock)
        service.recordAttempt(id: UUID(), heardName: "Bein Bäuger")
        clock.now += Constants.shortGap
        service.exerciseViewStarted(exerciseName: "Beinbeuger")
        // Longer than the attempt window: the streak still counts from when the screen opened.
        clock.now += Constants.viewDwell

        let check = try #require(service.recordManualLift(exerciseName: "Beinbeuger", liftDate: clock.now))

        #expect(check.recordedVia == .app)
        #expect(check.attempts.map(\.secondsBefore) == [Constants.shortGap])
        #expect(service.exerciseViewEnded() == nil)
        #expect(service.pendingChecks() == [check])
    }

    @Test func liftForAnotherExerciseSupersedesTheView() throws {
        let service = makeService(context: createContext())
        service.recordAttempt(id: UUID(), heardName: "レッグカーブ")
        service.exerciseViewStarted(exerciseName: "レッグプレス")

        let check = try #require(service.recordManualLift(exerciseName: "レッグカール", liftDate: Constants.start))

        #expect(check.exerciseName == "レッグカール")
        #expect(service.viewedExercise() == nil)
        #expect(service.exerciseViewEnded() == nil)
        #expect(service.pendingChecks() == [check])
    }

    @Test func onlyTheFirstExerciseViewedAfterAStreakIsChecked() {
        let service = makeService(context: createContext())
        service.recordAttempt(id: UUID(), heardName: "drag curl")

        service.exerciseViewStarted(exerciseName: "Leg Curl")
        #expect(service.exerciseViewEnded() != nil)
        service.exerciseViewStarted(exerciseName: "Leg Press")

        #expect(service.viewedExercise() == nil)
        #expect(service.exerciseViewEnded() == nil)
        #expect(service.pendingChecks().map(\.exerciseName) == ["Leg Curl"])
    }

    @Test func siriRunWhileAScreenIsOpenDecidesItAndKeepsTheNewAttempt() async {
        let context = createContext()
        createExercise("Leg Curl", liftCount: 3, context: context)
        let clock = Clock()
        let checker = FakeChecker()
        let service = makeService(context: context, clock: clock, checker: checker)
        service.recordAttempt(id: UUID(), heardName: "drag curl")
        clock.now += Constants.shortGap
        service.exerciseViewStarted(exerciseName: "Leg Curl")
        // The user leaves the app on that screen and asks Siri again later.
        clock.now += Constants.shortGap
        service.recordAttempt(id: UUID(), heardName: "станова тяга")

        await service.sendPendingChecks()

        #expect(checker.sent.map(\.recordedVia) == [.appViewed])
        #expect(checker.sent.first?.attempts.map(\.heardName) == ["drag curl"])
        #expect(corrections(context) == ["drag curl": "Leg Curl"])
        #expect(service.recentAttempts().map(\.heardName) == ["станова тяга"])
        #expect(service.viewedExercise() == nil)
    }

    // MARK: - Recorded by hand after failed Siri attempts

    @Test func manualLiftAfterFailedSiriAttemptsQueuesAppCheck() throws {
        let clock = Clock()
        let service = makeService(context: createContext(), clock: clock)
        service.recordAttempt(id: UUID(), heardName: "drag curl")
        clock.now += Constants.shortGap
        service.recordAttempt(id: UUID(), heardName: "drag curls")
        clock.now += Constants.manualEntryGap

        let check = try #require(service.recordManualLift(exerciseName: "Leg Curl", liftDate: clock.now))

        typealias CheckedAttempt = SiriExerciseCorrectionService.Check.CheckedAttempt
        #expect(check.recordedVia == .app)
        #expect(check.exerciseName == "Leg Curl")
        #expect(check.attempts == [
            CheckedAttempt(heardName: "drag curl", liftCount: 0, secondsBefore: Constants.shortGap + Constants.manualEntryGap),
            CheckedAttempt(heardName: "drag curls", liftCount: 0, secondsBefore: Constants.manualEntryGap),
        ])
        #expect(service.pendingChecks() == [check])
        #expect(service.recentAttempts().isEmpty)
    }

    @Test func onlyTheFirstManualLiftAfterAStreakIsChecked() {
        let service = makeService(context: createContext())
        service.recordAttempt(id: UUID(), heardName: "Bein Bäuger")

        #expect(service.recordManualLift(exerciseName: "Beinbeuger", liftDate: Constants.start) != nil)
        #expect(service.recordManualLift(exerciseName: "Beinbeuger", liftDate: Constants.start) == nil)
        #expect(service.pendingChecks().count == 1)
    }

    @Test func manualLiftWithoutFailedAttemptsQueuesNothing() {
        let service = makeService(context: createContext())

        #expect(service.recordManualLift(exerciseName: "Leg Curl", liftDate: Constants.start) == nil)
        #expect(service.pendingChecks().isEmpty)
    }

    @Test func backfilledManualLiftLeavesAttemptsAlone() {
        let clock = Clock()
        let service = makeService(context: createContext(), clock: clock)
        service.recordAttempt(id: UUID(), heardName: "レッグカーブ")
        clock.now += Constants.shortGap

        let yesterday = clock.now.addingTimeInterval(-Constants.backfillAge)
        #expect(service.recordManualLift(exerciseName: "レッグカール", liftDate: yesterday) == nil)
        #expect(service.pendingChecks().isEmpty)
        #expect(service.recentAttempts().map(\.heardName) == ["レッグカーブ"])
    }

    @Test func manualLiftMishearingsAreStored() async {
        let context = createContext()
        createExercise("Leg Curl", liftCount: 3, context: context)
        let checker = FakeChecker()
        let service = makeService(context: context, checker: checker)
        service.recordAttempt(id: UUID(), heardName: "drag curl")
        service.recordManualLift(exerciseName: "Leg Curl", liftDate: Constants.start)

        await service.sendPendingChecks()

        #expect(checker.sent.map(\.recordedVia) == [.app])
        #expect(corrections(context) == ["drag curl": "Leg Curl"])
    }

    @Test func siriSuccessIsRecordedViaSiri() throws {
        let service = makeService(context: createContext())
        service.recordAttempt(id: UUID(), heardName: "drag curl")

        let check = try #require(service.recordSuccess(id: UUID(), exerciseName: "Leg Curl"))

        #expect(check.recordedVia == .siri)
    }

    @Test func checkQueuedBeforeRecordedViaDecodesAsSiri() throws {
        let defaults = makeDefaults()
        let legacy = """
        [{"id":"\(UUID().uuidString)","exerciseName":"Leg Curl","date":\(Constants.start.timeIntervalSinceReferenceDate),
          "attempts":[{"heardName":"drag curl","liftCount":0,"secondsBefore":\(Constants.shortGap)}]}]
        """
        defaults.set(Data(legacy.utf8), forKey: "SiriExerciseCorrection.pendingChecks")

        let checks = makeService(context: createContext(), defaults: defaults).pendingChecks()

        #expect(checks.map(\.recordedVia) == [.siri])
    }

    @Test func confirmedMishearingsAreStored() async {
        let context = createContext()
        createExercise("Leg Curl", liftCount: 3, context: context)
        let checker = FakeChecker()
        checker.verdicts = { _ in [true, false] }
        let service = makeService(context: context, checker: checker)
        service.recordAttempt(id: UUID(), heardName: "drag curl")
        service.recordAttempt(id: UUID(), heardName: "bicep curl")
        service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        await service.sendPendingChecks()

        #expect(checker.sent.count == 1)
        #expect(corrections(context) == ["drag curl": "Leg Curl"])
        #expect(service.pendingChecks().isEmpty)
    }

    @Test func failedCheckStaysQueuedAndIsRetried() async {
        let context = createContext()
        createExercise("Beinbeuger", liftCount: 2, context: context)
        let defaults = makeDefaults()
        let checker = FakeChecker()
        checker.verdicts = { _ in throw Offline() }
        let service = makeService(context: context, defaults: defaults, checker: checker)
        service.recordAttempt(id: UUID(), heardName: "Bein Bäuger")
        service.recordSuccess(id: UUID(), exerciseName: "Beinbeuger")

        await service.sendPendingChecks()
        #expect(service.pendingChecks().count == 1)
        #expect(corrections(context).isEmpty)

        // A later Siri run, with a new service instance, retries it.
        let online = FakeChecker()
        await makeService(context: context, defaults: defaults, checker: online).sendPendingChecks()

        #expect(online.sent.count == 1)
        #expect(corrections(context) == ["Bein Bäuger": "Beinbeuger"])
    }

    @Test func mismatchedVerdictsLearnNothing() async {
        let context = createContext()
        createExercise("Leg Curl", liftCount: 3, context: context)
        let checker = FakeChecker()
        checker.verdicts = { _ in [true, true, true] }
        let service = makeService(context: context, checker: checker)
        service.recordAttempt(id: UUID(), heardName: "drag curl")
        service.recordSuccess(id: UUID(), exerciseName: "Leg Curl")

        await service.sendPendingChecks()

        #expect(corrections(context).isEmpty)
        #expect(service.pendingChecks().isEmpty)
    }

    @Test func relearningAMishearingRepointsIt() async {
        let context = createContext()
        createExercise("Leg Curl", liftCount: 3, context: context)
        createExercise("Hamstring Curl", liftCount: 1, context: context)
        let service = makeService(context: context)

        await service.saveCorrections(heardNames: ["drag curl"], exerciseName: "Leg Curl")
        await service.saveCorrections(heardNames: ["Drag Curl"], exerciseName: "Hamstring Curl")

        #expect(corrections(context) == ["Drag Curl": "Hamstring Curl"])
    }

    // MARK: - Using corrections

    @Test func correctedExerciseReturnsLearnedExercise() async {
        let context = createContext()
        let legCurl = createExercise("Leg Curl", liftCount: 3, context: context)
        let service = makeService(context: context)
        await service.saveCorrections(heardNames: ["drag curl"], exerciseName: "Leg Curl")

        let corrected = service.correctedExercise(for: [nil, "Drag Curl"])

        #expect(corrected == legCurl)
        #expect(service.appliedCorrection == SiriExerciseCorrectionService.AppliedCorrection(
            heardName: "Drag Curl",
            exerciseName: "Leg Curl"
        ))
        #expect(service.correctedExercise(for: ["something else"]) == nil)
        #expect(service.appliedCorrection == nil)
    }

    @Test func removedCorrectionIsNoLongerApplied() async {
        let context = createContext()
        createExercise("Leg Curl", liftCount: 3, context: context)
        let service = makeService(context: context)
        await service.saveCorrections(heardNames: ["drag curl"], exerciseName: "Leg Curl")

        service.removeCorrection(heardName: "DRAG CURL")

        #expect(service.correctedExercise(for: ["drag curl"]) == nil)
    }

    @Test func namePayloadListsCorrectionsInAnyLanguage() async {
        let context = createContext()
        createExercise("レッグカール", liftCount: 3, context: context)
        createExercise("Становая тяга", liftCount: 1, context: context)
        let clock = Clock()
        let service = makeService(context: context, clock: clock)
        await service.saveCorrections(heardNames: ["レッグカーブ"], exerciseName: "レッグカール")
        clock.now += Constants.shortGap
        await service.saveCorrections(heardNames: ["становая тяжка"], exerciseName: "Становая тяга")

        #expect(service.namePayload() == [
            ["heard": "становая тяжка", "exercise": "Становая тяга"],
            ["heard": "レッグカーブ", "exercise": "レッグカール"],
        ])
    }

    @Test func deletingTheExerciseDeletesItsCorrections() async {
        let context = createContext()
        let legCurl = createExercise("Leg Curl", liftCount: 3, context: context)
        let service = makeService(context: context)
        await service.saveCorrections(heardNames: ["drag curl"], exerciseName: "Leg Curl")

        context.performAndWait {
            context.delete(legCurl)
            try? context.save()
        }

        #expect(corrections(context).isEmpty)
        #expect(service.namePayload().isEmpty)
    }

    // MARK: - Pooling opt-in

    private var sampleCheck: SiriExerciseCorrectionService.Check {
        .init(
            id: UUID(),
            exerciseName: "Leg Curl",
            attempts: [.init(heardName: "drag curl", liftCount: 0, secondsBefore: Constants.shortGap)],
            date: Constants.start
        )
    }

    @Test func checkPayloadIncludesPoolAndLanguage() {
        let payload = SiriExerciseCorrectionService.checkPayload(sampleCheck, pool: true, preferredLanguage: "de-DE")
        #expect(payload["pool"] as? Bool == true)
        #expect(payload["preferredLanguage"] as? String == "de-DE")
        #expect(payload["exercise_name"] as? String == "Leg Curl")
        let attempts = payload["attempts"] as? [[String: Any]]
        #expect(attempts?.first?["heard_name"] as? String == "drag curl")
        #expect(payload["recorded_via"] as? String == "siri")
    }

    @Test func checkPayloadSaysWhenRecordedInTheApp() {
        let check = SiriExerciseCorrectionService.Check(
            id: UUID(),
            exerciseName: "Leg Curl",
            attempts: [.init(heardName: "drag curl", liftCount: 0, secondsBefore: Constants.manualEntryGap)],
            date: Constants.start,
            recordedVia: .app
        )
        let payload = SiriExerciseCorrectionService.checkPayload(check, pool: false, preferredLanguage: "en")
        #expect(payload["recorded_via"] as? String == "app")
    }

    @Test func checkPayloadSaysWhenOnlyViewedInTheApp() {
        let check = SiriExerciseCorrectionService.Check(
            id: UUID(),
            exerciseName: "Leg Curl",
            attempts: [.init(heardName: "drag curl", liftCount: 0, secondsBefore: Constants.manualEntryGap)],
            date: Constants.start,
            recordedVia: .appViewed
        )
        let payload = SiriExerciseCorrectionService.checkPayload(check, pool: false, preferredLanguage: "en")
        #expect(payload["recorded_via"] as? String == "app_viewed")
    }

    @Test func checkPayloadPoolOff() {
        let payload = SiriExerciseCorrectionService.checkPayload(sampleCheck, pool: false, preferredLanguage: "en")
        #expect(payload["pool"] as? Bool == false)
    }

    // MARK: - Pooled corrections

    @Test func suppressedPooledNamesPersistAndDedupe() {
        let defaults = makeDefaults()
        let service = makeService(context: createContext(), defaults: defaults)
        service.suppressPooled(heardName: "Tricep Tip")
        service.suppressPooled(heardName: "  tricep   tip ")
        let reloaded = makeService(context: createContext(), defaults: defaults)
        #expect(reloaded.suppressedPooledNames() == ["tricep tip"])
    }

    @Test func suppressedPooledNamesKeepNewestUpToCap() {
        let service = makeService(context: createContext())
        let cap = SiriExerciseCorrectionService.maxSuppressedPooled
        for index in 0...cap {
            service.suppressPooled(heardName: "heard \(index)")
        }
        let names = service.suppressedPooledNames()
        #expect(names.count == cap)
        #expect(!names.contains("heard 0"))
        #expect(names.contains("heard \(cap)"))
    }

    @Test func notePooledRecordsOnlyPooledSource() {
        let service = makeService(context: createContext())
        let pooled = SiriExerciseCorrectionService.PooledCorrection(heard: "weighted tricep tip", exercise: "Weighted Tricep Dip")
        service.notePooled(source: "user_correction", pooled)
        #expect(service.appliedPooledCorrection == nil)
        service.notePooled(source: SiriExerciseCorrectionService.pooledCorrectionSource, pooled)
        #expect(service.appliedPooledCorrection == pooled)
    }

    @Test func paramsResolvedDecodesPooledCorrection() throws {
        let json = #"{"name":"Weighted Tricep Dip","nameSource":"pooled_correction","pooledCorrection":{"heard":"weighted tricep tip","exercise":"Weighted Tricep Dip"}}"#
        let resolved = try JSONDecoder().decode(RecordLiftIntent.ParamsResolved.self, from: Data(json.utf8))
        #expect(resolved.pooledCorrection == .init(heard: "weighted tricep tip", exercise: "Weighted Tricep Dip"))
    }

    @Test func paramsResolvedWithoutPooledCorrectionStillDecodes() throws {
        let json = #"{"name":"Bench Press","nameSource":"exact_recent"}"#
        let resolved = try JSONDecoder().decode(RecordLiftIntent.ParamsResolved.self, from: Data(json.utf8))
        #expect(resolved.pooledCorrection == nil)
    }

    @Test func pooledCorrectionOnlyWhenItProducedTheConfirmedExercise() {
        let service = makeService(context: createContext())
        let pooled = SiriExerciseCorrectionService.PooledCorrection(heard: "weighted tricep tip", exercise: "Weighted Tricep Dip")
        service.notePooled(source: SiriExerciseCorrectionService.pooledCorrectionSource, pooled)
        #expect(service.pooledCorrection(confirming: "weighted  tricep DIP") == pooled)
        // The user ended up with a different exercise (picked at disambiguation, say).
        #expect(service.pooledCorrection(confirming: "Bench Press") == nil)
        #expect(service.pooledCorrection(confirming: nil) == nil)
    }

    @Test func personalCorrectionWinsOverNotedPooledCorrection() {
        // The pooled exercise has no lifts, so a personal correction swapped in another exercise.
        let context = createContext()
        let service = makeService(context: context)
        createExercise("Weighted Tricep Dip", liftCount: 0, context: context)
        createExercise("Tricep Pushdown", liftCount: 4, context: context)
        let pooled = SiriExerciseCorrectionService.PooledCorrection(heard: "weighted tricep tip", exercise: "Weighted Tricep Dip")
        service.notePooled(source: SiriExerciseCorrectionService.pooledCorrectionSource, pooled)
        context.performAndWait {
            let correction = ExerciseNameCorrection(context: context)
            correction.id = UUID()
            correction.heardName = "Weighted Tricep Dip"
            correction.exercise = try? Exercise.CoreData.findExactMatch(name: "Tricep Pushdown", caseSensitive: false, context: context)
            correction.createdAt = Constants.start
            try? context.save()
        }
        let swapped = service.correctedExercise(for: ["Weighted Tricep Dip"])
        #expect(swapped?.name == "Tricep Pushdown")
        #expect(service.pooledCorrection(confirming: "Weighted Tricep Dip") == nil)
        #expect(service.pooledCorrection(confirming: "Tricep Pushdown") == nil)
    }
}
