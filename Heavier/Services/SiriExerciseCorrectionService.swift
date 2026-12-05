//
//  SiriExerciseCorrectionService.swift
//  Heavier
//

import Foundation
import CoreData

/// Learns which exercise the user meant when Siri mis-hears an exercise name.
///
/// Siri regularly transcribes an exercise wrong ("leg curl" heard as "drag curl"), and the
/// user retries until it comes out right. This service:
///
/// 1. Records each `RecordLiftIntent` run as an *attempt*: the name Siri heard and the lift
///    count of the exercise it matched. A run that never records a lift stays an unsuccessful
///    attempt.
/// 2. When a run records a lift, queues a *check*: the recorded exercise plus up to
///    `Constants.maxAttemptsPerCheck` unsuccessful attempts from the previous
///    `Constants.attemptWindow`. The check is sent to the `exercise_name_correction_check`
///    cloud function, which judges (with Jev) which attempts were mishearings.
///    A lift recorded by hand in the app right after failed Siri attempts (the user gave up
///    on Siri and logged it themselves, `recordManualLift`) queues the same check, marked
///    `RecordedVia.app`. Opening an exercise in the app without recording one
///    (`exerciseViewStarted` / `exerciseViewEnded`) queues it marked `RecordedVia.appViewed`.
///    `ExerciseLookupIntent` runs count as attempts too, and a lookup that finds an exercise
///    the user lifts ends the streak like a recording.
/// 3. Stores each mishearing as an `ExerciseNameCorrection` in Core Data.
/// 4. Supplies the stored corrections to the Siri name resolvers (`namePayload`), and swaps
///    in the learned exercise when Siri hears a known mishearing that has no lifts
///    (`correctedExercise`).
///
/// Checks are queued in `UserDefaults` before they're sent, so one that can't finish before
/// Siri's process is suspended is retried by `sendPendingChecks` on a later run.
///
/// Names are compared case-insensitively, with no language-specific word matching, so this
/// works for exercise names in any language or script.
final class SiriExerciseCorrectionService {
    private enum Constants {
        /// UserDefaults key holding unsuccessful attempts not yet sent in a check.
        static let attemptsKey = "SiriExerciseCorrection.attempts.v2"
        /// UserDefaults key holding checks queued for the cloud function.
        static let pendingChecksKey = "SiriExerciseCorrection.pendingChecks"
        /// UserDefaults key from the first, purely on-device version of this feature.
        /// Its corrections were learned without a mishearing check, so they're discarded.
        static let legacyCorrectionsKey = "SiriExerciseCorrection.corrections"
        /// UserDefaults key from the first version's attempt store.
        static let legacyAttemptsKey = "SiriExerciseCorrection.attempts"
        /// How far back an unsuccessful attempt counts as part of the same retry streak.
        /// Retries after a mishearing happen within a minute or two; older attempts are
        /// likely unrelated.
        static let attemptWindow: TimeInterval = 5 * 60
        /// Most unsuccessful attempts sent with one check (the server's limit too).
        static let maxAttemptsPerCheck = 5
        /// How long a queued check is kept for retry before it's dropped.
        static let pendingCheckLifetime: TimeInterval = 24 * 60 * 60
        /// Most queued checks kept. A user offline for a long session still only
        /// queues a handful of successful retries.
        static let maxPendingChecks = 20
        /// Most corrections sent with a Siri request (the server's limit too). The most
        /// recently learned are sent.
        static let maxCorrectionsSent = 50
        /// UserDefaults key holding heard names whose pooled correction the user rejected.
        static let pooledSuppressedKey = "SiriExerciseCorrection.pooledSuppressed"
        /// UserDefaults key holding the exercise opened in the app while unsuccessful attempts
        /// were fresh, until the view ends or a lift supersedes it.
        static let viewedExerciseKey = "SiriExerciseCorrection.viewedExercise"
    }

    /// Most heard names kept as rejected pooled corrections, newest kept (the server's limit too).
    static let maxSuppressedPooled = 50
    /// Cloud `nameSource` / `source` when a correction other users taught (and the owner approved)
    /// resolved the name.
    static let pooledCorrectionSource = "pooled_correction"

    /// A pooled correction as the cloud resolvers return it (`pooledCorrection`).
    struct PooledCorrection: Codable, Equatable {
        let heard: String
        let exercise: String
    }

    /// The pooled correction applied on this run, if any, so a confirm can save it as the user's own
    /// and a reject can stop it being offered again.
    private(set) var appliedPooledCorrection: PooledCorrection?

    /// One Siri run that hasn't (yet) recorded a lift.
    struct Attempt: Codable, Equatable {
        let id: UUID
        let heardName: String
        /// Lifts recorded for the exercise this run matched; 0 when it matched nothing.
        var liftCount: Int
        let date: Date
    }

    /// How the lift that ended a run of unsuccessful Siri attempts was recorded. The raw values
    /// are the cloud's `recorded_via` codes.
    enum RecordedVia: String, Codable {
        /// A later Siri run recorded it.
        case siri
        /// The user recorded it by hand in the app.
        case app
        /// The user opened the exercise in the app without recording a lift. The weakest
        /// evidence: they may only have been looking around.
        case appViewed = "app_viewed"
    }

    /// An exercise the user opened in the app while unsuccessful attempts were fresh. Kept
    /// until the view ends, so a lift recorded from that screen can claim the streak instead.
    struct ViewedExercise: Codable, Equatable {
        let exerciseName: String
        /// When the view opened: the streak is measured back from here.
        let date: Date
    }

    /// A successful recording waiting to be checked against its unsuccessful attempts.
    struct Check: Codable, Equatable {
        struct CheckedAttempt: Codable, Equatable {
            let heardName: String
            let liftCount: Int
            let secondsBefore: TimeInterval
        }

        let id: UUID
        let exerciseName: String
        let attempts: [CheckedAttempt]
        let date: Date
        /// Optional so checks queued by an earlier version (always Siri) still decode.
        private let via: RecordedVia?

        /// How the lift was recorded.
        var recordedVia: RecordedVia { via ?? .siri }

        init(
            id: UUID,
            exerciseName: String,
            attempts: [CheckedAttempt],
            date: Date,
            recordedVia: RecordedVia = .siri
        ) {
            self.id = id
            self.exerciseName = exerciseName
            self.attempts = attempts
            self.date = date
            self.via = recordedVia
        }
    }

    /// A correction applied by `correctedExercise`.
    struct AppliedCorrection: Equatable {
        /// The misheard name (as heard) that was corrected.
        let heardName: String
        /// The exercise name the correction resolved to.
        let exerciseName: String
    }

    /// Sends a check to the cloud and returns, per attempt and in order, whether it was a
    /// mishearing.
    typealias Checker = (Check) async throws -> [Bool]

    private let context: NSManagedObjectContext
    private let defaults: UserDefaults
    private let dateProvider: () -> Date
    private let checker: Checker

    /// Set when `correctedExercise` swaps in a learned exercise, so the caller can
    /// forget the correction if the user rejects it.
    private(set) var appliedCorrection: AppliedCorrection?

    init(
        context: NSManagedObjectContext,
        defaults: UserDefaults = .standard,
        dateProvider: @escaping () -> Date = { Date() },
        checker: @escaping Checker = SiriExerciseCorrectionService.cloudChecker
    ) {
        self.context = context
        self.defaults = defaults
        self.dateProvider = dateProvider
        self.checker = checker
        defaults.removeObject(forKey: Constants.legacyCorrectionsKey)
        defaults.removeObject(forKey: Constants.legacyAttemptsKey)
    }

    // MARK: - Attempts

    /// Record the name Siri heard during the run identified by `attemptID`. Call before any
    /// prompt, so a run the user abandons still counts as unsuccessful.
    func recordAttempt(id attemptID: UUID, heardName: String?) {
        guard let heardName = heardName.map(Self.clean), !heardName.isEmpty else { return }
        var attempts = recentAttempts()
        guard !attempts.contains(where: { $0.id == attemptID }) else { return }
        attempts.append(Attempt(id: attemptID, heardName: heardName, liftCount: 0, date: dateProvider()))
        save(attempts, forKey: Constants.attemptsKey)
    }

    /// Record which exercise the run identified by `attemptID` matched.
    func recordMatch(id attemptID: UUID, exercise: Exercise?) {
        var attempts = recentAttempts()
        guard let index = attempts.firstIndex(where: { $0.id == attemptID }) else { return }
        attempts[index].liftCount = exercise.map(Self.liftCount) ?? 0
        save(attempts, forKey: Constants.attemptsKey)
    }

    /// The run identified by `attemptID` recorded a lift for `exerciseName`. Queues a check of
    /// the user's other recent attempts and clears them.
    ///
    /// Returns the queued check, or nil when there was nothing to check.
    @discardableResult
    func recordSuccess(id attemptID: UUID, exerciseName: String, recordedVia: RecordedVia = .siri) -> Check? {
        let others = recentAttempts().filter { $0.id != attemptID }
        defaults.removeObject(forKey: Constants.attemptsKey)
        // A lift (or a successful lookup) is stronger evidence than a view still open.
        defaults.removeObject(forKey: Constants.viewedExerciseKey)
        return queueCheck(exerciseName: exerciseName, attempts: others, asOf: dateProvider(), recordedVia: recordedVia)
    }

    /// Queue a check of `attempts` (unsuccessful ones before `asOf`) against `exerciseName`.
    /// Attempts that heard the exercise's own name are left out. Returns nil when none remain.
    private func queueCheck(exerciseName: String, attempts: [Attempt], asOf: Date, recordedVia: RecordedVia) -> Check? {
        let successKey = Self.key(exerciseName)
        let checked = attempts
            .filter { Self.key($0.heardName) != successKey }
            .suffix(Constants.maxAttemptsPerCheck)
        guard !checked.isEmpty, !successKey.isEmpty else { return nil }
        let check = Check(
            id: UUID(),
            exerciseName: exerciseName,
            attempts: checked.map {
                Check.CheckedAttempt(
                    heardName: $0.heardName,
                    liftCount: $0.liftCount,
                    secondsBefore: asOf.timeIntervalSince($0.date)
                )
            },
            // Queued now, so it gets the full retry lifetime.
            date: dateProvider(),
            recordedVia: recordedVia
        )
        save(pendingChecks() + [check], forKey: Constants.pendingChecksKey)
        return check
    }

    /// The user recorded a lift for `exerciseName`, dated `liftDate`, by hand in the app.
    ///
    /// Siri failing a few times and the user then logging the lift themselves (fail, fail,
    /// record by hand) is the same retry streak as a Siri retry that worked: the exercise they
    /// logged is most likely what Siri kept mishearing. So this queues the same check as
    /// `recordSuccess`, marked `RecordedVia.app` so the cloud knows the user may also have
    /// switched exercise. Unsuccessful attempts are cleared either way, so only the first
    /// lift after a streak is checked.
    ///
    /// A lift dated away from now (backfilled history) isn't a retry and changes nothing.
    ///
    /// Returns the queued check, or nil when there was nothing to check.
    @discardableResult
    func recordManualLift(exerciseName: String, liftDate: Date) -> Check? {
        guard abs(dateProvider().timeIntervalSince(liftDate)) <= Constants.attemptWindow else {
            return nil
        }
        // Recorded from the screen the user opened after the failures: that view's streak,
        // now with the stronger evidence, even if the user took a while to log it.
        if let viewed = viewedExercise(), Self.key(viewed.exerciseName) == Self.key(exerciseName) {
            return queueViewedCheck(recordedVia: .app)
        }
        return recordSuccess(id: UUID(), exerciseName: exerciseName, recordedVia: .app)
    }

    // MARK: - Viewing an exercise in the app

    /// The user opened `exerciseName` in the app.
    ///
    /// After unsuccessful Siri attempts (fail, fail, then open the app and look the exercise
    /// up by hand), the exercise they open is most likely what Siri kept mishearing. It's
    /// held as a candidate rather than checked at once, so a lift recorded from this screen
    /// (`recordManualLift`) can claim the streak with stronger evidence. The first exercise
    /// opened after the failures is the one checked; any older candidate is queued first.
    func exerciseViewStarted(exerciseName: String) {
        queueViewedCheck(recordedVia: .appViewed)
        guard !recentAttempts().isEmpty, !Self.key(exerciseName).isEmpty else { return }
        save(ViewedExercise(exerciseName: exerciseName, date: dateProvider()), forKey: Constants.viewedExerciseKey)
    }

    /// The user left the exercise screen. If it was opened after unsuccessful attempts and no
    /// lift claimed them, queues the check marked `RecordedVia.appViewed`.
    ///
    /// Returns the queued check, or nil when there was nothing to check.
    @discardableResult
    func exerciseViewEnded() -> Check? {
        queueViewedCheck(recordedVia: .appViewed)
    }

    /// The exercise opened after unsuccessful attempts, waiting for its view to end.
    func viewedExercise() -> ViewedExercise? {
        load(ViewedExercise.self, forKey: Constants.viewedExerciseKey)
    }

    /// Turn the held viewed exercise, if any, into a check of the attempts made in the
    /// `attemptWindow` before it was opened. Those attempts are cleared; later ones (a new
    /// streak) are kept.
    @discardableResult
    private func queueViewedCheck(recordedVia: RecordedVia) -> Check? {
        guard let viewed = viewedExercise() else { return nil }
        defaults.removeObject(forKey: Constants.viewedExerciseKey)
        let stored = load([Attempt].self, forKey: Constants.attemptsKey) ?? []
        let cutoff = viewed.date.addingTimeInterval(-Constants.attemptWindow)
        let streak = stored.filter { $0.date <= viewed.date && $0.date >= cutoff }
        save(stored.filter { $0.date > viewed.date }, forKey: Constants.attemptsKey)
        return queueCheck(exerciseName: viewed.exerciseName, attempts: streak, asOf: viewed.date, recordedVia: recordedVia)
    }

    // MARK: - Checks

    /// Send every queued check, storing the corrections the cloud judges to be mishearings.
    /// A check that fails stays queued for the next call.
    func sendPendingChecks() async {
        // A Siri run (or the app being killed) can arrive while an exercise screen was still
        // open: the user moved on, so its streak is decided as viewed.
        queueViewedCheck(recordedVia: .appViewed)
        for check in pendingChecks() {
            do {
                let verdicts = try await checker(check)
                guard verdicts.count == check.attempts.count else {
                    // Can't tell which answer is which attempt's: learn nothing.
                    removePendingCheck(id: check.id)
                    continue
                }
                let heardNames = zip(check.attempts, verdicts)
                    .filter { $0.1 }
                    .map { $0.0.heardName }
                await saveCorrections(heardNames: heardNames, exerciseName: check.exerciseName)
                removePendingCheck(id: check.id)
            } catch {
                // Offline or the function failed: keep it for the next run.
            }
        }
    }

    /// Checks waiting to be sent, oldest first, without expired ones.
    func pendingChecks() -> [Check] {
        let cutoff = dateProvider().addingTimeInterval(-Constants.pendingCheckLifetime)
        let checks = load([Check].self, forKey: Constants.pendingChecksKey) ?? []
        return Array(checks.filter { $0.date >= cutoff }.suffix(Constants.maxPendingChecks))
    }

    private func removePendingCheck(id: UUID) {
        save(pendingChecks().filter { $0.id != id }, forKey: Constants.pendingChecksKey)
    }

    /// Store `heardNames` as mishearings of the exercise named `exerciseName`.
    func saveCorrections(heardNames: [String], exerciseName: String) async {
        let now = dateProvider()
        await context.perform { [context] in
            guard !heardNames.isEmpty,
                  let exercise = try? Exercise.CoreData.findExactMatch(
                    name: exerciseName,
                    caseSensitive: false,
                    context: context
                  ) else {
                return
            }
            for heardName in heardNames.map(Self.clean) where Self.key(heardName) != Self.key(exercise.name ?? "") {
                let correction = Self.fetchCorrection(heardName: heardName, context: context)
                    ?? ExerciseNameCorrection(context: context)
                if correction.id == nil {
                    correction.id = UUID()
                }
                correction.heardName = heardName
                correction.exercise = exercise
                correction.createdAt = now
            }
            try? context.save()
        }
    }

    // MARK: - Using corrections

    /// The user's corrections as sent to the cloud name resolvers
    /// (`name_corrections`: `[{heard, exercise}]`), most recently learned first.
    func namePayload() -> [[String: String]] {
        context.performAndWait {
            let request = ExerciseNameCorrection.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(keyPath: \ExerciseNameCorrection.createdAt, ascending: false)]
            request.fetchLimit = Constants.maxCorrectionsSent
            let corrections = (try? context.fetch(request)) ?? []
            return corrections.compactMap { correction in
                guard let heard = correction.heardName, let exercise = correction.exercise?.name else {
                    return nil
                }
                return ["heard": heard, "exercise": exercise]
            }
        }
    }

    /// The exercise to use instead of a heard name with no lifts.
    ///
    /// Checks each candidate name, in order, for a stored correction. Callers should only ask
    /// when the heard exercise has no recorded lifts or doesn't exist, so an exercise the user
    /// really logs is never replaced.
    func correctedExercise(for names: [String?]) -> Exercise? {
        appliedCorrection = nil
        return context.performAndWait {
            for name in names.compactMap({ $0 }) {
                guard let correction = Self.fetchCorrection(heardName: Self.clean(name), context: context),
                      let exercise = correction.exercise,
                      let exerciseName = exercise.name,
                      Self.key(exerciseName) != Self.key(name) else {
                    continue
                }
                appliedCorrection = AppliedCorrection(heardName: name, exerciseName: exerciseName)
                return exercise
            }
            return nil
        }
    }

    /// Forget the correction for `heardName`, e.g. after the user rejected it.
    func removeCorrection(heardName: String) {
        context.performAndWait {
            guard let correction = Self.fetchCorrection(heardName: Self.clean(heardName), context: context) else {
                return
            }
            context.delete(correction)
            try? context.save()
        }
    }

    // MARK: - Cloud

    /// The `exercise_name_correction_check` request for `check`.
    ///
    /// `recorded_via` says whether Siri or the user, by hand, recorded the lift. Servers from
    /// before it existed ignore it.
    ///
    /// `pool` is the user's "Help improve Siri recognition" opt-in: when true, the server files the
    /// pairs it judges mishearings, under `preferredLanguage`, for the daily review.
    static func checkPayload(_ check: Check, pool: Bool, preferredLanguage: String) -> [String: Any] {
        [
            "exercise_name": check.exerciseName,
            "attempts": check.attempts.map {
                [
                    "heard_name": $0.heardName,
                    "lift_count": $0.liftCount,
                    "seconds_before": $0.secondsBefore
                ] as [String: Any]
            },
            "recorded_via": check.recordedVia.rawValue,
            "pool": pool,
            "preferredLanguage": preferredLanguage
        ]
    }

    /// Sends a check to the `exercise_name_correction_check` cloud function.
    static let cloudChecker: Checker = { check in
        guard let functions = await HeavierApp.functions else {
            throw CheckError.unavailable
        }
        // A fresh read: the toggle may have changed since this process loaded `Settings.shared`.
        let pool = Settings().contributeSiriCorrections
        if pool {
            // Pairs are only recorded for a signed-in caller. If sign-in fails, the check still runs.
            _ = try? await AnonymousAuth.uid()
        }
        let payload = checkPayload(check, pool: pool, preferredLanguage: Locale.preferredLanguages.first ?? "")
        let response = try await functions.httpsCallable("exercise_name_correction_check").call(payload)
        guard let dict = response.data as? [String: Any],
              let corrections = dict["corrections"] as? [[String: Any]] else {
            throw CheckError.malformedResponse
        }
        return corrections.map { ($0["is_mishearing"] as? Bool) ?? false }
    }

    enum CheckError: Error {
        case unavailable
        case malformedResponse
    }

    // MARK: - Helpers

    private static func fetchCorrection(heardName: String, context: NSManagedObjectContext) -> ExerciseNameCorrection? {
        let request = ExerciseNameCorrection.fetchRequest()
        request.predicate = NSPredicate(format: "heardName ==[c] %@", heardName)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    private static func liftCount(_ exercise: Exercise) -> Int {
        exercise.lifts?.count ?? 0
    }

    // MARK: - Pooled corrections

    /// Remember the pooled correction a cloud response applied (ignored unless `source` says pooled).
    func notePooled(source: String?, _ pooled: PooledCorrection?) {
        guard source == Self.pooledCorrectionSource, let pooled else {
            return
        }
        appliedPooledCorrection = pooled
    }

    /// The noted pooled correction, but only if it is what produced `exerciseName`, the exercise the
    /// user is being asked to confirm. Nil when a personal correction swapped in an exercise or the
    /// user ended up with a different one, so confirm and reject never act on a pair they weren't offered.
    func pooledCorrection(confirming exerciseName: String?) -> PooledCorrection? {
        guard appliedCorrection == nil,
              let pooled = appliedPooledCorrection,
              let exerciseName,
              Self.key(exerciseName) == Self.key(pooled.exercise) else {
            return nil
        }
        return pooled
    }

    /// Stop offering the pooled correction for `heardName` to this user.
    func suppressPooled(heardName: String) {
        let name = Self.clean(heardName)
        guard !name.isEmpty else {
            return
        }
        var names = suppressedPooledNames().filter { Self.key($0) != Self.key(name) }
        names.append(name)
        save(Array(names.suffix(Self.maxSuppressedPooled)), forKey: Constants.pooledSuppressedKey)
    }

    /// Heard names whose pooled correction this user rejected, oldest first. Sent with every
    /// resolver request as `pooled_suppressed`, which also tells the server this app handles
    /// pooled corrections.
    func suppressedPooledNames() -> [String] {
        load([String].self, forKey: Constants.pooledSuppressedKey) ?? []
    }

    func recentAttempts() -> [Attempt] {
        let cutoff = dateProvider().addingTimeInterval(-Constants.attemptWindow)
        return load([Attempt].self, forKey: Constants.attemptsKey)?.filter { $0.date >= cutoff } ?? []
    }

    private func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// A name with surrounding and repeated whitespace removed.
    static func clean(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Language-neutral comparison key: cleaned, case- and width-folded.
    static func key(_ name: String) -> String {
        clean(name).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}
