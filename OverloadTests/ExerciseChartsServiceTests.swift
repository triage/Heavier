//
//  ExerciseChartsServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-19.
//

import Testing
import Foundation
@testable import Heavier

struct ExerciseChartsServiceTests {

    // MARK: - Test Helpers

    private struct StubLift: AnyLift {
        var sets: Int16
        var reps: Int16
        var weight: Float
        var timestamp: Date?
    }

    /// Fixed calendar so day-bucketing is deterministic regardless of the host machine.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ day: Int) -> Date {
        DateComponents(
            calendar: calendar,
            timeZone: TimeZone(secondsFromGMT: 0),
            year: 2026,
            month: 1,
            day: day,
            hour: 12
        ).date!
    }

    private func service() -> ExerciseChartsService {
        ExerciseChartsService(calendar: calendar)
    }

    // MARK: - Grouping

    @Test func emptyLiftsProduceNoSessions() {
        #expect(service().sessions(for: []).isEmpty)
    }

    @Test func liftsOnTheSameDayCollapseIntoOneSession() {
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 5, weight: 100, timestamp: date(1)),
            StubLift(sets: 1, reps: 5, weight: 110, timestamp: date(1))
        ]

        #expect(service().sessions(for: lifts).count == 1)
    }

    @Test func sessionsAreSortedOldestFirst() {
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 5, weight: 100, timestamp: date(3)),
            StubLift(sets: 1, reps: 5, weight: 100, timestamp: date(1)),
            StubLift(sets: 1, reps: 5, weight: 100, timestamp: date(2))
        ]

        let dates = service().sessions(for: lifts).map(\.date)
        #expect(dates.count == 3)
        #expect(dates == dates.sorted())
    }

    @Test func liftsWithoutTimestampsAreIgnored() {
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 5, weight: 100, timestamp: nil)
        ]

        #expect(service().sessions(for: lifts).isEmpty)
    }

    // MARK: - Volume

    @Test func volumeMultipliesSetsRepsAndWeight() {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 5, weight: 100, timestamp: date(1))
        ]

        #expect(service().sessions(for: lifts).first?.volume == 1500)
    }

    @Test func volumeSumsEveryLiftInTheSession() {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 5, weight: 100, timestamp: date(1)),
            StubLift(sets: 1, reps: 10, weight: 50, timestamp: date(1))
        ]

        #expect(service().sessions(for: lifts).first?.volume == 2000)
    }

    // MARK: - Estimated 1RM

    @Test func singleRepEstimatedOneRepMaxIsTheWeightItself() {
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 1, weight: 200, timestamp: date(1))
        ]

        #expect(service().sessions(for: lifts).first?.estimatedOneRepMax == 200)
    }

    @Test func estimatedOneRepMaxUsesEpleyFormula() throws {
        // Epley: 100 * (1 + 5/30) == 116.666…
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 5, weight: 100, timestamp: date(1))
        ]

        let estimate = try #require(service().sessions(for: lifts).first?.estimatedOneRepMax)
        #expect(abs(estimate - 116.6667) < 0.01)
    }

    @Test func estimatedOneRepMaxTakesTheHighestAcrossTheSession() throws {
        // A heavy triple beats a light set of ten: 180*(1+3/30)=198 vs 100*(1+10/30)=133.3
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 10, weight: 100, timestamp: date(1)),
            StubLift(sets: 1, reps: 3, weight: 180, timestamp: date(1))
        ]

        let estimate = try #require(service().sessions(for: lifts).first?.estimatedOneRepMax)
        #expect(abs(estimate - 198) < 0.01)
    }

    @Test func highRepSetsAreClampedSoEstimatesStayCredible() throws {
        // 20 reps unclamped would read 100*(1+20/30)=166.7; clamped at 12 it reads 140.
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 20, weight: 100, timestamp: date(1))
        ]

        let estimate = try #require(service().sessions(for: lifts).first?.estimatedOneRepMax)
        #expect(abs(estimate - 140) < 0.01)
    }

    // MARK: - Top set

    @Test func topSetWeightIsTheHeaviestWeightLifted() {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 10, weight: 100, timestamp: date(1)),
            StubLift(sets: 1, reps: 2, weight: 160, timestamp: date(1))
        ]

        #expect(service().sessions(for: lifts).first?.topSetWeight == 160)
    }

    // MARK: - Relative intensity

    @Test func relativeIntensityComparesTopSetToBestEstimateSoFar() throws {
        // Day 1 sets the benchmark at 200. Day 2's top set of 150 is 75% of it.
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 1, weight: 200, timestamp: date(1)),
            StubLift(sets: 1, reps: 1, weight: 150, timestamp: date(2))
        ]

        let sessions = service().sessions(for: lifts)
        let intensity = try #require(sessions.last?.relativeIntensity)
        #expect(abs(intensity - 75) < 0.01)
    }

    @Test func relativeIntensityIgnoresLaterSessionsWhenSettingTheBenchmark() throws {
        // The day-1 benchmark must not be inflated by the heavier day-2 session.
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 1, weight: 100, timestamp: date(1)),
            StubLift(sets: 1, reps: 1, weight: 300, timestamp: date(2))
        ]

        let sessions = service().sessions(for: lifts)
        let intensity = try #require(sessions.first?.relativeIntensity)
        #expect(abs(intensity - 100) < 0.01)
    }

    @Test func bodyweightSessionAfterWeightedHistoryHasNoRelativeIntensity() throws {
        // Nothing was loaded, so reporting 0% intensity would misrepresent the session.
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 1, weight: 200, timestamp: date(1)),
            StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(2))
        ]

        let session = try #require(service().sessions(for: lifts).last)
        #expect(session.relativeIntensity == nil)
    }

    @Test func bodyweightSessionsHaveNoRelativeIntensity() throws {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(1))
        ]

        let session = try #require(service().sessions(for: lifts).first)
        #expect(session.relativeIntensity == nil)
    }

    // MARK: - Rep metrics

    @Test func totalRepsMultipliesSetsByRepsAcrossTheSession() throws {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(1)),
            StubLift(sets: 1, reps: 8, weight: 0, timestamp: date(1))
        ]

        let session = try #require(service().sessions(for: lifts).first)
        #expect(session.totalReps == 38)
    }

    @Test func bodyweightSessionsStillReportRepVolume() throws {
        // The point of the rep charts: unloaded work has a number that moves.
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(1))
        ]

        let session = try #require(service().sessions(for: lifts).first)
        #expect(session.volume == 0)
        #expect(session.totalReps == 30)
    }

    @Test func bestSetRepsIsTheLongestSingleSet() throws {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 8, weight: 0, timestamp: date(1)),
            StubLift(sets: 1, reps: 14, weight: 0, timestamp: date(1))
        ]

        let session = try #require(service().sessions(for: lifts).first)
        #expect(session.bestSetReps == 14)
    }

    @Test func averageRepsPerSetWeightsBySetCount() throws {
        // 3×8 plus 1×14 is 38 reps over 4 sets: 9.5, not the 11 a naive mean gives.
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 8, weight: 0, timestamp: date(1)),
            StubLift(sets: 1, reps: 14, weight: 0, timestamp: date(1))
        ]

        let session = try #require(service().sessions(for: lifts).first)
        #expect(abs(session.averageRepsPerSet - 9.5) < 0.01)
    }

    @Test func averageRepsPerSetIsZeroWhenNoSetsWereRecorded() throws {
        let lifts: [AnyLift] = [
            StubLift(sets: 0, reps: 0, weight: 0, timestamp: date(1))
        ]

        let session = try #require(service().sessions(for: lifts).first)
        #expect(session.averageRepsPerSet == 0)
    }

    // MARK: - Rep intensity

    @Test func repIntensityComparesBestSetToBestSetSoFar() throws {
        // Day 1 sets the benchmark at 20 reps. Day 2's best of 15 is 75% of it.
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 20, weight: 0, timestamp: date(1)),
            StubLift(sets: 1, reps: 15, weight: 0, timestamp: date(2))
        ]

        let sessions = service().sessions(for: lifts)
        let intensity = try #require(sessions.last?.repIntensity)
        #expect(abs(intensity - 75) < 0.01)
    }

    @Test func repIntensityReadsFullOnEveryRepPersonalRecord() throws {
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 10, weight: 0, timestamp: date(1)),
            StubLift(sets: 1, reps: 12, weight: 0, timestamp: date(2))
        ]

        let sessions = service().sessions(for: lifts)
        let intensity = try #require(sessions.last?.repIntensity)
        #expect(abs(intensity - 100) < 0.01)
    }

    @Test func repIntensityIgnoresLaterSessionsWhenSettingTheBenchmark() throws {
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 10, weight: 0, timestamp: date(1)),
            StubLift(sets: 1, reps: 30, weight: 0, timestamp: date(2))
        ]

        let sessions = service().sessions(for: lifts)
        let intensity = try #require(sessions.first?.repIntensity)
        #expect(abs(intensity - 100) < 0.01)
    }

    @Test func sessionsWithoutRepsHaveNoRepIntensity() throws {
        let lifts: [AnyLift] = [
            StubLift(sets: 1, reps: 0, weight: 0, timestamp: date(1))
        ]

        let session = try #require(service().sessions(for: lifts).first)
        #expect(session.repIntensity == nil)
    }

    // MARK: - Chart style

    @Test func unloadedHistoryIsChartedByReps() {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(1)),
            StubLift(sets: 3, reps: 11, weight: 0, timestamp: date(2))
        ]

        #expect(service().style(for: lifts) == .bodyweight)
    }

    @Test func loadedHistoryIsChartedByWeight() {
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 5, weight: 100, timestamp: date(1)),
            StubLift(sets: 3, reps: 5, weight: 105, timestamp: date(2))
        ]

        #expect(service().style(for: lifts) == .loaded)
    }

    @Test func aFewWeightedSessionsDoNotFlipAMostlyUnloadedHistory() {
        // Adding a belt to the last of ten sessions of pull-ups should not put the
        // other nine back on an axis where they read as zero.
        var lifts: [AnyLift] = (1...9).map { day in
            StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(day))
        }
        lifts.append(StubLift(sets: 3, reps: 6, weight: 10, timestamp: date(10)))

        #expect(service().style(for: lifts) == .bodyweight)
    }

    @Test func aMostlyWeightedHistoryStaysOnWeightCharts() {
        var lifts: [AnyLift] = (1...9).map { day in
            StubLift(sets: 3, reps: 6, weight: 10, timestamp: date(day))
        }
        lifts.append(StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(10)))

        #expect(service().style(for: lifts) == .loaded)
    }

    @Test func anEvenSplitStaysOnWeightCharts() {
        // A tie means the load is a real part of the history, so keep the weight axes.
        let lifts: [AnyLift] = [
            StubLift(sets: 3, reps: 10, weight: 0, timestamp: date(1)),
            StubLift(sets: 3, reps: 6, weight: 10, timestamp: date(2))
        ]

        #expect(service().style(for: lifts) == .loaded)
    }

    @Test func anEmptyHistoryDefaultsToWeightCharts() {
        #expect(service().style(for: []) == .loaded)
    }
}
