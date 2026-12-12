//
//  SiriFunctionWarmerTests.swift
//  HeavierTests
//

import Foundation
import Testing
@testable import Heavier

@MainActor
struct SiriFunctionWarmerTests {

    /// Records which functions were pinged.
    private final class PingLog: @unchecked Sendable {
        private let lock = NSLock()
        private var functions: [SiriFunctionWarmer.Function] = []

        func record(_ function: SiriFunctionWarmer.Function) {
            lock.lock(); defer { lock.unlock() }
            functions.append(function)
        }

        var pinged: [SiriFunctionWarmer.Function] {
            lock.lock(); defer { lock.unlock() }
            return functions
        }
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeWarmer(log: PingLog, now: @escaping () -> Date) -> SiriFunctionWarmer {
        SiriFunctionWarmer(ping: { log.record($0) }, dateProvider: now)
    }

    @Test func firstWarmupPingsEverySiriFunction() async {
        let log = PingLog()
        let warmer = makeWarmer(log: log, now: { self.start })

        let sent = await warmer.warmIfNeeded()

        #expect(sent)
        #expect(Set(log.pinged) == Set(SiriFunctionWarmer.Function.allCases))
    }

    @Test func repeatedViewsSoonAfterDoNotPingAgain() async {
        let log = PingLog()
        var now = start
        let warmer = makeWarmer(log: log, now: { now })

        await warmer.warmIfNeeded()
        now = start.addingTimeInterval(60)
        let sent = await warmer.warmIfNeeded()

        #expect(!sent)
        #expect(log.pinged.count == SiriFunctionWarmer.Function.allCases.count)
    }

    @Test func warmsAgainOnceTheInstanceMayHaveGone() async {
        let log = PingLog()
        var now = start
        let warmer = makeWarmer(log: log, now: { now })

        await warmer.warmIfNeeded()
        now = start.addingTimeInterval(15 * 60)
        let sent = await warmer.warmIfNeeded()

        #expect(sent)
        #expect(log.pinged.count == 2 * SiriFunctionWarmer.Function.allCases.count)
    }

    @Test func intentWarmupIsNotThrottled() async {
        let log = PingLog()
        let warmer = makeWarmer(log: log, now: { self.start })

        await warmer.warmIfNeeded()
        await warmer.warm([.exerciseGoal])

        #expect(log.pinged.filter { $0 == .exerciseGoal }.count == 2)
    }

    @Test func pingCarriesTheAppsLanguage() {
        let payload = SiriFunctionWarmer.pingPayload(preferredLanguage: "ja-JP")

        #expect(payload["warmup"] as? Bool == true)
        #expect(payload["preferredLanguage"] as? String == "ja-JP")
    }

    @Test func pingWithoutALanguageIsAPlainWarmup() {
        let payload = SiriFunctionWarmer.pingPayload(preferredLanguage: nil)

        #expect(payload["warmup"] as? Bool == true)
        #expect(payload["preferredLanguage"] == nil)
    }
}
