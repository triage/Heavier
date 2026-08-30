//
//  WorkoutTrendsServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-30.
//

import Testing
@testable import Heavier
import Foundation

/// Covers the cache/state bookkeeping that decides whether the trends pipeline
/// runs, and whether the sheet can get stuck on its loading spinner. The network
/// legs (movement_type_recommendation, workout_trends_stream) aren't exercised here.
@MainActor
struct WorkoutTrendsServiceTests {

    private enum Constants {
        /// Mirrors the key the service builds for a given day
        static let cacheKeyPrefix = "workoutTrends_v3:"
    }

    private func cacheKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(Constants.cacheKeyPrefix)\(formatter.string(from: date))"
    }

    private func clearToday() {
        WorkoutTrendsService.clearCache(for: Date())
    }

    @Test func needsFetchWhenNothingCachedForToday() async throws {
        clearToday()
        defer { clearToday() }

        let service = WorkoutTrendsService()

        #expect(service.state == .idle)
        #expect(service.trends == nil)
        #expect(service.needsFetchForToday)
    }

    @Test func doesNotNeedFetchWhenTodayIsCached() async throws {
        clearToday()
        defer { clearToday() }

        UserDefaults.standard.set("cached trends", forKey: cacheKey(for: Date()))
        let service = WorkoutTrendsService()

        #expect(service.state == .ready)
        #expect(service.trends == "cached trends")
        #expect(!service.needsFetchForToday)
    }

    @Test func yesterdaysCacheDoesNotSatisfyToday() async throws {
        clearToday()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        UserDefaults.standard.set("stale trends", forKey: cacheKey(for: yesterday))
        defer {
            clearToday()
            WorkoutTrendsService.clearCache(for: yesterday)
        }

        let service = WorkoutTrendsService()

        // A process that survives a date rollover must ask again rather than
        // showing yesterday's analysis.
        #expect(service.trends == nil)
        #expect(service.needsFetchForToday)
    }

    @Test func clearCacheResetsStateAndRequiresAnotherFetch() async throws {
        clearToday()
        defer { clearToday() }

        UserDefaults.standard.set("cached trends", forKey: cacheKey(for: Date()))
        let service = WorkoutTrendsService()
        service.errorMessage = "previous failure"

        service.clearCache()

        #expect(service.trends == nil)
        #expect(service.errorMessage == nil)
        #expect(service.state == .idle)
        #expect(service.needsFetchForToday)
    }

    @Test func loadingStateSuppressesAnAdditionalFetch() async throws {
        clearToday()
        defer { clearToday() }

        let service = WorkoutTrendsService()
        service.state = .loading

        // Foregrounding mid-fetch must not kick off a second pipeline.
        #expect(!service.needsFetchForToday)
    }

    @Test func failedStateAsksForAnotherFetch() async throws {
        clearToday()
        defer { clearToday() }

        let service = WorkoutTrendsService()
        service.state = .failed
        service.errorMessage = "Server returned HTTP 500"

        // A failure leaves nothing cached, so the next foreground pass retries
        // instead of leaving the user on a spinner.
        #expect(service.needsFetchForToday)
    }
}
