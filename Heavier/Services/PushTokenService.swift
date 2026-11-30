//
//  PushTokenService.swift
//  Heavier
//
//  Created by Claude on 2026-08-23.
//

import Foundation
import OSLog
import UIKit
import UserNotifications
import FirebaseFunctions
import FirebaseMessaging

/// Why a push token could not be obtained. There is only one caller and it
/// treats every failure the same way, so there is only one case.
enum PushTokenError: Error {
    case unavailable
}

/// Which kind of job a token is registered against. Raw values are the
/// `kind` codes `push_token_register` accepts.
enum PushJobKind: String {
    case analysis
    case yearReview
}

/// Registers this device to be told when a job finishes.
@MainActor
protocol PushTokenRegistering: AnyObject {
    func registerIfAuthorized(jobId: String) async
}

// MARK: - Seams
//
// Three narrow protocols rather than one, because each has a different reason
// to be faked: authorization is a user decision, the token is a network round
// trip through APNs, and the send is a callable.

@MainActor
protocol PushAuthorizationProviding {
    func isAuthorized() async -> Bool
}

@MainActor
protocol PushTokenProviding {
    func pushToken() async throws -> String
}

@MainActor
protocol PushTokenSending {
    func send(jobId: String, token: String) async throws
}

// MARK: - Service

/// Attaches this device's push token to a running analysis job, so the server
/// can tell the user when the report is ready.
///
/// Registration is deliberately best-effort from end to end. It runs alongside
/// an analysis the user has already started and paid for; if the token cannot
/// be fetched or the call fails, the in-app progress view is still there and
/// nothing about the run changes. So no failure here is surfaced or retried.
@MainActor
final class PushTokenService: PushTokenRegistering {

    private enum Constants {
        static let functionName = "push_token_register"
    }

    private static let logger = Logger(
        subsystem: "com.strategicinformationservices.Overload",
        category: "PushToken"
    )

    private let authorization: PushAuthorizationProviding
    private let tokenProvider: PushTokenProviding
    private let sender: PushTokenSending

    /// Defaults are built in the body rather than as default arguments: a
    /// default argument is evaluated at the call site's isolation, and these
    /// are main-actor types.
    /// - Parameter kind: the kind of job the default sender registers
    ///   against. Ignored when `sender` is supplied.
    init(
        kind: PushJobKind = .analysis,
        authorization: PushAuthorizationProviding? = nil,
        tokenProvider: PushTokenProviding? = nil,
        sender: PushTokenSending? = nil
    ) {
        self.authorization = authorization ?? SystemPushAuthorization()
        self.tokenProvider = tokenProvider ?? FirebaseMessagingTokenProvider()
        self.sender = sender ?? CallablePushTokenSender(kind: kind)
    }

    func registerIfAuthorized(jobId: String) async {
        // Checked before anything else: asking for a token registers the device
        // with APNs as a side effect, which an unauthorized app has no business
        // doing.
        guard await authorization.isAuthorized() else {
            Self.logger.info("registerIfAuthorized(): not authorized, skipping")
            return
        }

        let token: String
        do {
            token = try await tokenProvider.pushToken()
        } catch {
            Self.logger.warning("registerIfAuthorized(): no token — \(String(describing: error), privacy: .public)")
            return
        }

        do {
            try await sender.send(jobId: jobId, token: token)
            Self.logger.info("registerIfAuthorized(): registered for job \(jobId, privacy: .public)")
        } catch {
            Self.logger.warning("registerIfAuthorized(): registration failed — \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - Concrete seams

/// The user's answer to the system permission dialog.
@MainActor
struct SystemPushAuthorization: PushAuthorizationProviding {
    func isAuthorized() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
    }
}

/// The FCM registration token for this install.
@MainActor
struct FirebaseMessagingTokenProvider: PushTokenProviding {
    func pushToken() async throws -> String {
        // Idempotent, and required before FCM can hand out a token: the APNs
        // token it wraps only arrives through the app delegate.
        UIApplication.shared.registerForRemoteNotifications()
        guard let token = try await Messaging.messaging().token() as String?, !token.isEmpty else {
            throw PushTokenError.unavailable
        }
        return token
    }
}

/// The `push_token_register` callable.
@MainActor
struct CallablePushTokenSender: PushTokenSending {
    var kind: PushJobKind = .analysis

    func send(jobId: String, token: String) async throws {
        _ = try await Functions.functions()
            .httpsCallable("push_token_register")
            .call(["jobId": jobId, "token": token, "kind": kind.rawValue])
    }
}
