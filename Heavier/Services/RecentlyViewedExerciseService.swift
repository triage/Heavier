//
//  RecentlyViewedExerciseService.swift
//  Heavier
//

import Foundation
import CoreData

/// Remembers the exercise the user most recently had open in the app.
///
/// When Siri misunderstands a lift, users often open the exercise in the app to check
/// their goal or what they lifted last time, then ask Siri again. `RecordLiftIntent`
/// uses the exercise they were just looking at in two ways: it sends it to the cloud
/// parser as a hint for a garbled exercise name, and it records the lift against it
/// when the user leaves the exercise name out ("3 sets of 10 at 60").
///
/// The intent runs in the app's process, so the hint lives in `UserDefaults`.
final class RecentlyViewedExerciseService {
    private enum Constants {
        /// UserDefaults key holding the most recent `Viewing`.
        static let storageKey = "RecentlyViewedExercise.viewing"
        /// How long after the user stops looking at an exercise it stays a hint. Covers
        /// giving up on Siri, checking the exercise in the app, and asking again between
        /// sets, without carrying over to the next exercise of the workout.
        static let relevanceWindow: TimeInterval = 15 * 60
    }

    /// One look at an exercise in the app.
    struct Viewing: Codable, Equatable {
        let exerciseID: UUID?
        let name: String
        /// The last moment the exercise was known to be on screen.
        let viewedAt: Date
    }

    private let defaults: UserDefaults
    private let dateProvider: () -> Date

    init(
        defaults: UserDefaults = .standard,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.dateProvider = dateProvider
    }

    /// Notes that `exercise` is on screen now.
    func recordView(of exercise: Exercise) {
        guard let name = exercise.name, !name.isEmpty else {
            return
        }
        let viewing = Viewing(exerciseID: exercise.id, name: name, viewedAt: dateProvider())
        if let data = try? JSONEncoder().encode(viewing) {
            defaults.set(data, forKey: Constants.storageKey)
        }
    }

    /// The exercise the user looked at within the relevance window, if any.
    func recentViewing() -> Viewing? {
        guard let data = defaults.data(forKey: Constants.storageKey),
              let viewing = try? JSONDecoder().decode(Viewing.self, from: data) else {
            return nil
        }
        let age = dateProvider().timeIntervalSince(viewing.viewedAt)
        guard age >= 0, age <= Constants.relevanceWindow else {
            return nil
        }
        return viewing
    }

    /// The name of the exercise the user just looked at, to send to the cloud parser.
    func recentExerciseName() -> String? {
        recentViewing()?.name
    }

    /// The exercise the user just looked at, if it still exists.
    func recentExercise(context: NSManagedObjectContext) -> Exercise? {
        guard let viewing = recentViewing() else {
            return nil
        }
        if let exercise = Exercise.CoreData.fetch(with: viewing.exerciseID, context: context) {
            return exercise
        }
        // Exercises saved before they had IDs: fall back to the name.
        let request = Exercise.fetchRequest() as NSFetchRequest<Exercise>
        request.predicate = NSPredicate(format: "%K == %@", "name", viewing.name)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    /// The exercise to record a lift against when the user named none: whichever is
    /// fresher, the exercise they just looked at or the one they just lifted.
    /// - Parameter lastLift: The user's lift from moments ago, if any.
    func exerciseWhenUnnamed(lastLift: Lift?, context: NSManagedObjectContext) -> Exercise? {
        if let viewing = recentViewing(),
           viewing.viewedAt > (lastLift?.timestamp ?? .distantPast),
           let exercise = recentExercise(context: context) {
            return exercise
        }
        return lastLift?.exercise
    }
}
