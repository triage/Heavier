//
//  SiriFunctionWarmer.swift
//  Heavier
//

import Foundation
import FirebaseFunctions

/// Warms the cloud functions a Siri "record a lift" waits on, before the user asks Siri.
///
/// A cold start of these functions takes 20–35 s on Cloud Run, longer than Siri waits, and
/// between workouts they scale to zero. So the first Siri record of a workout used to land on a
/// cold instance and end in "Something went wrong".
///
/// Users nearly always open the app first, to see today's plan or an exercise's goal, and only
/// then start recording with Siri. Those screens call `warmIfNeeded()`, which sends a
/// `{"warmup": true}` ping that the functions answer at once (see `API/functions/warmup.py`).
/// The instance that ping starts is still up when Siri calls a minute or two later.
///
/// The Siri intent itself calls `warm(_:)` for the functions it reaches only after the parse
/// and the user's confirmation, so their cold start overlaps the wait instead of adding to it.
@MainActor
final class SiriFunctionWarmer {

    /// A cloud function that a Siri record waits on.
    enum Function: String, CaseIterable {
        /// Parses what the user said. The first call of every Siri record.
        case liftResolveParams = "lift_resolve_params"
        /// Today's goal for the exercise, fetched after the user confirms and before saving.
        case exerciseGoal = "exercise_goal"
    }

    /// Sends one warm-up ping. Failures are ignored: a missed warm-up only means a cold start.
    typealias Ping = @Sendable (_ function: Function) async -> Void

    private enum Constants {
        /// The request field that marks a warm-up ping (`WARMUP_FIELD` on the server).
        static let warmupField = "warmup"
        /// The request field carrying the app's language, as in a real Siri request. The server
        /// uses it to load that language's pooled Siri mishearings during the warm-up.
        static let preferredLanguageField = "preferredLanguage"
        /// Least time between two warm-ups from the screens. Cloud Run keeps an idle instance
        /// for roughly 15 minutes, so pinging more often than this would only add requests,
        /// while pinging less often could let the instance go before the user calls Siri.
        static let minimumWarmupInterval: TimeInterval = 10 * 60
        /// How long a ping may wait for a cold start (20–35 s, with outliers), after which the
        /// instance is up whether or not the reply arrived.
        static let pingTimeout: TimeInterval = 60
    }

    static let shared = SiriFunctionWarmer()

    private let ping: Ping
    private let dateProvider: () -> Date
    /// When the screens last warmed the functions, to throttle repeated views.
    private var lastWarmup: Date?

    init(
        ping: @escaping Ping = SiriFunctionWarmer.firebasePing,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.ping = ping
        self.dateProvider = dateProvider
    }

    /// Warms every function a Siri record waits on, unless that was done in the last
    /// `minimumWarmupInterval`. Call it when the user opens a screen they look at before
    /// training (Today, an exercise).
    ///
    /// - Returns: Whether pings were sent.
    @discardableResult
    func warmIfNeeded() async -> Bool {
        let now = dateProvider()
        if let lastWarmup, now.timeIntervalSince(lastWarmup) < Constants.minimumWarmupInterval {
            return false
        }
        lastWarmup = now
        await warm(Function.allCases)
        return true
    }

    /// Warms the given functions now, without throttling.
    func warm(_ functions: [Function]) async {
        let ping = self.ping
        await withTaskGroup(of: Void.self) { group in
            for function in functions {
                group.addTask { await ping(function) }
            }
        }
    }

    /// The body of a warm-up ping. It carries the same `preferredLanguage` a Siri request
    /// sends, so the server can fill its caches for that language before the user speaks.
    nonisolated static func pingPayload(preferredLanguage: String?) -> [String: Any] {
        var payload: [String: Any] = [Constants.warmupField: true]
        if let preferredLanguage {
            payload[Constants.preferredLanguageField] = preferredLanguage
        }
        return payload
    }

    /// Sends a warm-up ping through Firebase.
    nonisolated static let firebasePing: Ping = { function in
        let callable = Functions.functions().httpsCallable(function.rawValue)
        callable.timeoutInterval = Constants.pingTimeout
        _ = try? await callable.call(pingPayload(preferredLanguage: Locale.preferredLanguages.first))
    }
}
