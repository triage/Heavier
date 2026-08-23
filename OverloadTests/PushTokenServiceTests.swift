//
//  PushTokenServiceTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-23.
//

import Testing
@testable import Heavier

/// The registration is best-effort by design: it runs alongside an analysis the
/// user has already started, and nothing it does may interrupt that. These pin
/// the two halves of that promise — it registers when it can, and it stays
/// quiet when it can't.
@MainActor
struct PushTokenServiceTests {

    private let jobId = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"

    // MARK: - Doubles

    private final class StubAuthorization: PushAuthorizationProviding {
        let authorized: Bool
        init(authorized: Bool) { self.authorized = authorized }
        func isAuthorized() async -> Bool { authorized }
    }

    private final class StubTokenProvider: PushTokenProviding {
        enum Outcome { case token(String), failure }
        let outcome: Outcome
        private(set) var callCount = 0
        init(_ outcome: Outcome) { self.outcome = outcome }

        func pushToken() async throws -> String {
            callCount += 1
            switch outcome {
            case .token(let value): return value
            case .failure: throw PushTokenError.unavailable
            }
        }
    }

    private final class SpySender: PushTokenSending {
        var shouldThrow = false
        private(set) var sent: [(jobId: String, token: String)] = []

        func send(jobId: String, token: String) async throws {
            sent.append((jobId, token))
            if shouldThrow { throw PushTokenError.unavailable }
        }
    }

    private func makeService(
        authorized: Bool,
        token: StubTokenProvider.Outcome = .token("fcm-token"),
        sender: SpySender? = nil
    ) -> (PushTokenService, StubTokenProvider, SpySender) {
        // Built here rather than as a default argument: default arguments are
        // evaluated at the call site's isolation, and these are main-actor types.
        let sender = sender ?? SpySender()
        let provider = StubTokenProvider(token)
        let service = PushTokenService(
            authorization: StubAuthorization(authorized: authorized),
            tokenProvider: provider,
            sender: sender
        )
        return (service, provider, sender)
    }

    // MARK: - Tests

    @Test func registersTheTokenAgainstTheJob() async {
        let (service, _, sender) = makeService(authorized: true, token: .token("fcm-token"))

        await service.registerIfAuthorized(jobId: jobId)

        #expect(sender.sent.count == 1)
        #expect(sender.sent.first?.jobId == jobId)
        #expect(sender.sent.first?.token == "fcm-token")
    }

    @Test func sendsNothingWhenNotificationsAreNotAuthorized() async {
        let (service, provider, sender) = makeService(authorized: false)

        await service.registerIfAuthorized(jobId: jobId)

        #expect(sender.sent.isEmpty)
        // Asking for a token would register the device with APNs as a side
        // effect, which is not something an unauthorized app should do.
        #expect(provider.callCount == 0)
    }

    @Test func sendsNothingWhenNoTokenIsAvailable() async {
        let (service, _, sender) = makeService(authorized: true, token: .failure)

        await service.registerIfAuthorized(jobId: jobId)

        #expect(sender.sent.isEmpty)
    }

    @Test func swallowsAFailureToReachTheBackend() async {
        let sender = SpySender()
        sender.shouldThrow = true
        let (service, _, _) = makeService(authorized: true, sender: sender)

        // The analysis is already running. A push that cannot be arranged is a
        // missing convenience, not an error the user should ever see.
        await service.registerIfAuthorized(jobId: jobId)

        #expect(sender.sent.count == 1)
    }
}
