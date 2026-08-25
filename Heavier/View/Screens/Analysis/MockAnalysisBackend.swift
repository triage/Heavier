//
//  MockAnalysisBackend.swift
//  Heavier
//
//  Created by Claude on 2026-08-24.
//

import Foundation
import CoreData

/// A fake for everything the analysis sends off the phone: no auth, no
/// callable, no Firestore, no paid agent run.
///
/// Only the network is faked. `HistoryAnalysisService` runs its real state
/// machine, watchdog, cooldown, and Core Data persistence on top of this, so
/// what you see in the simulator is the shipping flow driven by canned data.
///
/// Use it through `HistoryAnalysisService.mock(_:)` rather than directly.
@MainActor
final class MockAnalysisBackend: AnalysisBackend {

    enum Constants {
        /// How long the mock pretends the submit call takes.
        static let submitDelay: TimeInterval = 0.8
        /// Gap between progress updates. A real run is one to three minutes;
        /// this is short enough to watch a whole run without waiting.
        static let stepDelay: TimeInterval = 1.2
        /// Tool names in the order a typical run reports them.
        static let progressTools = [
            "run_query",
            "exercise_progression",
            "movement_type_frequency",
            "detect_plateaus",
            "run_query"
        ]
    }

    /// What the fake server does. Each case walks the service down a different
    /// branch of its state machine.
    enum Scenario {
        /// Runs through progress updates, then returns `report`.
        case success(report: String = MockAnalysisBackend.sampleReport)
        /// Submits fine, then the job document reports a server-side failure.
        case serverFailure(message: String = "The analysis ran out of time.")
        /// The submit is refused outright — no job, straight to the error state.
        case rejected(message: String = "There's no training history to analyse yet.")
        /// The submit call fails in a way that might still have created a job.
        /// The service attaches anyway; nothing ever appears, so the watchdog
        /// gives up after `missingDocumentTimeout` (30s).
        case submitUnavailable(message: String = "The network connection was lost.")
        /// The job document never appears. Same 30s watchdog path, without the
        /// submit failing first.
        case neverStarts
        /// Progress arrives and then stops forever. The stall watchdog ends it
        /// after `stalledJobTimeout` (10 minutes) — long, so mostly useful for
        /// leaving the screen and coming back.
        case stalls
        /// The server recognises the history and hands back an earlier job's
        /// id, which the service must switch to listening on.
        case cached(report: String = MockAnalysisBackend.sampleReport)
    }

    private let scenario: Scenario
    private let submitDelay: TimeInterval
    private let stepDelay: TimeInterval
    private var delivery: Task<Void, Never>?

    /// The id handed back by the last `submit`. Worth asserting against in the
    /// `cached` scenario, where it deliberately differs from the id sent.
    private(set) var lastIssuedJobId: String?

    /// - Parameters:
    ///   - submitDelay: How long the fake submit call takes.
    ///   - stepDelay: Gap between progress updates. Tests pass something near
    ///     zero; on screen the defaults are what make a run watchable.
    init(
        scenario: Scenario = .success(),
        submitDelay: TimeInterval = Constants.submitDelay,
        stepDelay: TimeInterval = Constants.stepDelay
    ) {
        self.scenario = scenario
        self.submitDelay = submitDelay
        self.stepDelay = stepDelay
    }

    func submit(_ submission: AnalysisSubmission) async throws -> String {
        try? await Task.sleep(for: .seconds(submitDelay))

        switch scenario {
        case .rejected(let message):
            throw AnalysisBackendError.rejected(message: message)
        case .submitUnavailable(let message):
            throw AnalysisBackendError.unavailable(message: message)
        case .cached:
            let cachedId = "cached-" + UUID().uuidString.lowercased()
            lastIssuedJobId = cachedId
            return cachedId
        case .success, .serverFailure, .neverStarts, .stalls:
            lastIssuedJobId = submission.jobId
            return submission.jobId
        }
    }

    func observe(jobId: String, onUpdate: @escaping @MainActor (AnalysisJobUpdate) -> Void) async throws {
        stopObserving()

        // `neverStarts` and `submitUnavailable` are the absence of a document:
        // attach, emit nothing, and let the caller's watchdog decide.
        switch scenario {
        case .neverStarts, .submitUnavailable, .rejected:
            return
        case .success, .serverFailure, .stalls, .cached:
            break
        }

        delivery = Task { [scenario, stepDelay] in
            var reported = [String]()
            for tool in Constants.progressTools {
                try? await Task.sleep(for: .seconds(stepDelay))
                guard !Task.isCancelled else {
                    return
                }
                // The server coalesces repeats, so a tool already reported does
                // not appear twice — same as the real progress array.
                if !reported.contains(tool) {
                    reported.append(tool)
                }
                onUpdate(.running(progress: reported))
            }

            try? await Task.sleep(for: .seconds(stepDelay))
            guard !Task.isCancelled else {
                return
            }

            switch scenario {
            case .success(let report), .cached(let report):
                onUpdate(.complete(report: report))
            case .serverFailure(let message):
                onUpdate(.failed(message: message))
            case .stalls:
                // Deliberately silent from here on.
                break
            case .rejected, .submitUnavailable, .neverStarts:
                break
            }
        }
    }

    func stopObserving() {
        delivery?.cancel()
        delivery = nil
    }
}

// MARK: - Canned report

extension MockAnalysisBackend {

    /// Shaped like a real report: the worker is restricted to headings, bold,
    /// and bullets, and this uses all three so the renderer is exercised.
    nonisolated static let sampleReport = """
    ## Where you are

    You've trained **142 sessions** over the last eleven months, averaging just \
    over three a week. That consistency is the single biggest reason your \
    numbers have moved — nothing here is a programming trick.

    ## What's working

    - **Back squat** is your clearest win: 225 lb for 3×5 in October, 285 lb for \
    3×5 last week. That's a 27% gain with no missed sessions.
    - Your **pull volume** has caught up with your press volume for the first \
    time. Rows and chin-ups are now within 10% of bench and overhead press.
    - Session length has come *down* while tonnage has gone up. You're resting \
    less between warm-ups, not rushing your working sets.

    ## Where you've stalled

    - **Bench press** has sat at 185 lb for 5×3 since February. Six weeks at the \
    same top set with the same rep target isn't a plateau in strength — it's a \
    plateau in *stimulus*.
    - **Deadlift** frequency dropped to once every eleven days around March and \
    never recovered.

    ## What to do next

    - Take bench down to **165 lb** and build back over four weeks, adding a \
    set rather than weight in weeks two and three.
    - Put deadlifts back on a fixed day. Once a week beats "when I feel fresh" — \
    your own log shows the weeks you waited were the weeks you skipped.
    - Leave the squat alone. It's the one lift that doesn't need your attention.
    """
}

// MARK: - Supporting fakes

/// Hands back a canned payload without touching Core Data, so the mock flow
/// works on a simulator with an empty — or enormous — history.
struct MockHistoryExporter: HistoryExporting {

    /// Set to throw the empty-history error the real builder throws, to see
    /// how the screen reports it.
    let error: Error?

    init(error: Error? = nil) {
        self.error = error
    }

    func encodedPayload(context: NSManagedObjectContext) throws -> String {
        if let error {
            throw error
        }
        return "bW9jay1oaXN0b3J5LXBheWxvYWQ="
    }
}

/// Push registration is best-effort and off-device; in a mock run it does
/// nothing at all.
@MainActor
final class MockPushTokenRegistrar: PushTokenRegistering {

    private(set) var registeredJobIds = [String]()

    func registerIfAuthorized(jobId: String) async {
        registeredJobIds.append(jobId)
    }
}

// MARK: - Assembly

/// The store a mock run reads and writes.
///
/// A plain `NSPersistentContainer` on `/dev/null` rather than
/// `PersistenceController(inMemory:)`: that one is a CloudKit container whose
/// load handler kicks off the real migration against
/// `PersistenceController.shared`, which is the last thing a preview should be
/// doing.
enum MockAnalysisStore {

    private enum Constants {
        static let modelName = "Overload"
        /// Seeded history, sized to clear the analysis eligibility gate
        /// (20 training days over 8 weeks) with room to spare.
        static let seededExerciseNames = ["Back Squat", "Bench Press", "Deadlift"]
        static let seededTrainingDays = 24
        /// Days between seeded sessions — 24 sessions every four days spans
        /// about thirteen weeks.
        static let seededDayStride = 4
        static let seededSets: Int16 = 3
        static let seededReps: Int16 = 5
        /// Kilograms, as Core Data stores them.
        static let seededWeight: Float = 100.0
    }

    /// - Parameter seeded: whether to insert enough history for the screen's
    ///   totals to look like a real lifter's. `false` gives the "keep logging"
    ///   empty state.
    /// Loaded once and shared. `NSPersistentContainer(name:)` loads a *fresh*
    /// copy of the model every time, and two live copies make Core Data's
    /// class-to-entity lookup ambiguous — `+[Exercise entity]` starts logging
    /// "failed to find a unique match", and inserting by subclass can trap.
    private static let model: NSManagedObjectModel? = {
        guard let url = Bundle.main.url(forResource: Constants.modelName, withExtension: "momd"),
              let model = NSManagedObjectModel(contentsOf: url) else {
            assertionFailure("Mock analysis store couldn't load the \(Constants.modelName) model")
            return nil
        }
        return model
    }()

    static func container(seeded: Bool = true) -> NSPersistentContainer {
        let description = NSPersistentStoreDescription()
        description.url = URL(fileURLWithPath: "/dev/null")

        let container: NSPersistentContainer
        if let model {
            container = NSPersistentContainer(name: Constants.modelName, managedObjectModel: model)
        } else {
            container = NSPersistentContainer(name: Constants.modelName)
        }
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error {
                assertionFailure("Mock analysis store failed to load: \(error)")
            }
        }

        if seeded {
            seed(context: container.viewContext)
        }
        return container
    }

    private static func seed(context: NSManagedObjectContext) {
        let exercises = Constants.seededExerciseNames.map { name -> Exercise in
            let exercise = Exercise(context: context)
            exercise.id = UUID()
            exercise.name = name
            return exercise
        }

        let day: TimeInterval = 24 * 60 * 60
        for session in 0..<Constants.seededTrainingDays {
            // Oldest first, ending today.
            let daysAgo = (Constants.seededTrainingDays - session) * Constants.seededDayStride
            let timestamp = Date().addingTimeInterval(-Double(daysAgo) * day)
            for exercise in exercises {
                let lift = Lift(context: context)
                lift.id = UUID()
                lift.timestamp = timestamp
                lift.sets = Constants.seededSets
                lift.reps = Constants.seededReps
                lift.weight = Constants.seededWeight
                lift.exercise = exercise
            }
        }
        try? context.save()
    }
}

extension HistoryAnalysisService {

    /// A service wired entirely to fakes — safe to run anywhere, including
    /// previews and a simulator with no Firebase configuration.
    ///
    /// Reports are written to an **in-memory** store, so a mock run never
    /// touches the user's real analysis history or its two-week cooldown.
    ///
    /// The screen also reads lifetime totals straight from the environment's
    /// managed object context, so a preview must hand it this service's
    /// `viewContext` — see `AnalysisView`'s previews.
    ///
    /// ```swift
    /// AnalysisView(service: .mock(.success()))
    /// AnalysisView(service: .mock(.serverFailure()))
    /// ```
    ///
    /// - Parameters:
    ///   - scenario: What the fake server does.
    ///   - existingReports: Reports to pretend were generated earlier. Pass a
    ///     recent date to land on the cooldown footer instead of the button.
    ///   - seedHistory: Whether the store starts with enough lifts to be
    ///     eligible for analysis.
    ///   - exporter: Swap in `MockHistoryExporter(error:)` to see an export
    ///     failure, or `HistoryPayloadBuilder()` to export the seeded history.
    static func mock(
        _ scenario: MockAnalysisBackend.Scenario = .success(),
        existingReports: [ReportRecord] = [],
        seedHistory: Bool = true,
        exporter: any HistoryExporting = MockHistoryExporter()
    ) -> HistoryAnalysisService {
        let container = MockAnalysisStore.container(seeded: seedHistory)
        let context = container.viewContext
        for record in existingReports.sorted(by: { $0.date < $1.date }) {
            let managed = AnalysisReport(context: context)
            managed.id = UUID()
            managed.date = record.date
            managed.report = record.report
        }
        try? context.save()

        // A real in-flight id left by an earlier real run would send the mock
        // service off to reattach to a job the fake backend knows nothing about.
        UserDefaults.standard.removeObject(forKey: inFlightJobIdKey)

        return HistoryAnalysisService(
            container: container,
            payloadBuilder: exporter,
            pushTokenService: MockPushTokenRegistrar(),
            backend: MockAnalysisBackend(scenario: scenario)
        )
    }
}

// MARK: - Launch arguments

#if DEBUG
extension HistoryAnalysisService {

    private enum LaunchArguments {
        /// Followed by a scenario name in the scheme's launch arguments.
        static let flag = "-mockAnalysis"
        /// How long ago the pre-existing report in `complete` was generated.
        /// Inside the two-week cooldown, so the footer shows the wait, not the
        /// button.
        static let existingReportAge: TimeInterval = -2 * 24 * 60 * 60
    }

    /// A mock service if the scheme was launched with `-mockAnalysis <name>`,
    /// otherwise `nil`.
    ///
    /// Edit Scheme → Run → Arguments, then add `-mockAnalysis` and one of:
    /// `success`, `complete`, `failure`, `rejected`, `neverStarts`, `stalls`,
    /// `cached`. DEBUG only — a release build ignores the argument entirely.
    static func launchArgumentConfigured() -> HistoryAnalysisService? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flagIndex = arguments.firstIndex(of: LaunchArguments.flag) else {
            return nil
        }
        let name = arguments.indices.contains(flagIndex + 1) ? arguments[flagIndex + 1] : "success"

        switch name {
        case "complete":
            // Skips the run entirely: opens straight onto a finished report.
            return .mock(
                .success(),
                existingReports: [
                    ReportRecord(
                        date: Date().addingTimeInterval(LaunchArguments.existingReportAge),
                        report: MockAnalysisBackend.sampleReport
                    )
                ]
            )
        case "failure":
            return .mock(.serverFailure())
        case "rejected":
            return .mock(.rejected())
        case "neverStarts":
            return .mock(.neverStarts)
        case "stalls":
            return .mock(.stalls)
        case "cached":
            return .mock(.cached())
        default:
            return .mock(.success())
        }
    }
}
#endif
