//
//  Exercise+LiftDate.swift
//  Overload
//
//  Created by Eric Schulte on 11/22/20.
//

import Foundation
import CoreData

extension Exercise {
    var lastLiftDate: Date? {
        return lastLift?.timestamp
    }
    
    private static var groupingDateFormatter: DateFormatter {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        return dateFormatter
    }
    
    static var lastGroupCache = NSCache<Exercise, NSArray>()
    static var lastLiftCache = NSCache<Exercise, Lift>()

    /// Clears cached lift-derived state for this exercise. Call this whenever a `Lift`
    /// belonging to the exercise is created or deleted, since that can change what the
    /// most recent lift (and therefore the cached values derived from it) is.
    ///
    /// Most callers don't need to: `observeLiftChanges()` does this automatically for every
    /// change a managed object context reports.
    func invalidateLiftCaches() {
        Exercise.lastGroupCache.removeObject(forKey: self)
        Exercise.lastLiftCache.removeObject(forKey: self)
    }

    /// `userInfo` keys of `NSManagedObjectContext.didChangeObjectsNotification` whose objects can
    /// change an exercise's most recent lift. Refreshed objects are how changes merged in from
    /// other contexts (Siri, CloudKit imports, background saves) show up.
    private static let liftChangeKeys = [
        NSInsertedObjectsKey,
        NSUpdatedObjectsKey,
        NSDeletedObjectsKey,
        NSRefreshedObjectsKey,
        NSInvalidatedObjectsKey
    ]

    private static let liftChangeObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: NSManagedObjectContext.didChangeObjectsNotification,
        object: nil,
        queue: nil
    ) { notification in
        guard let userInfo = notification.userInfo else {
            return
        }
        Exercise.invalidateLiftCaches(forChangesIn: userInfo)
    }

    /// Starts invalidating the lift caches whenever any managed object context reports a change
    /// to a `Lift` or `Exercise`, so every path that records, edits or deletes a lift (the lift
    /// sheet, Siri, iCloud sync) is covered without each one remembering to invalidate.
    ///
    /// Call this before creating any `NSFetchedResultsController` that reads `lastLift`, so this
    /// observer runs ahead of the controller's own change handling. Calling it again is a no-op.
    static func observeLiftChanges() {
        _ = liftChangeObserver
    }

    /// Invalidates the caches of every exercise touched by a context change: the exercises
    /// themselves, and the exercises owning any changed lifts. A deleted lift may already have
    /// lost its `exercise`, but its exercise is then reported as updated (its `lifts` changed).
    static func invalidateLiftCaches(forChangesIn userInfo: [AnyHashable: Any]) {
        for key in liftChangeKeys {
            guard let objects = userInfo[key] as? Set<NSManagedObject> else {
                continue
            }
            for object in objects {
                if let exercise = object as? Exercise {
                    exercise.invalidateLiftCaches()
                } else if let lift = object as? Lift {
                    lift.exercise?.invalidateLiftCaches()
                }
            }
        }
    }
    
    func lastGroup(context: NSManagedObjectContext) -> [Lift]? {
        if let cached = Exercise.lastGroupCache.object(forKey: self) as? [Lift] {
            return cached
        }
        guard let fetchRequest = exerciseLiftsOnDayFetchRequest else {
            return nil
        }
        
        do {
            let results = try context.fetch(fetchRequest)
            Exercise.lastGroupCache.setObject(results as NSArray, forKey: self)
            return results
        } catch {
            return nil
        }
    }
    
    var exerciseLiftsOnDayFetchRequest: NSFetchRequest<Lift>? {
        guard let lastLift = lastLift,
              let timestamp = lastLift.timestamp,
              let exercise = lastLift.exercise
        else {
            return nil
        }
        let components = Calendar.current.dateComponents([.day, .month, .year], from: timestamp)
        // get the group it belongs to
        
        guard let dayPredicate = Lift.CoreData.Predicate.daySelected(components) else {
            return nil
        }
        
        let fetchRequest: NSFetchRequest<Lift> = Lift.fetchRequest()
        
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            dayPredicate,
            Lift.CoreData.Predicate.exercise(exercise),
            Lift.CoreData.Predicate.reps(lastLift.reps),
            Lift.CoreData.Predicate.weight(lastLift.weight)
        ])
        fetchRequest.predicate = predicate
        return fetchRequest
    }
    
    var lastLift: Lift? {
        if let cached = Exercise.lastLiftCache.object(forKey: self) {
            return cached
        }
        guard let lifts = lifts?.array as? [Lift] else {
            return nil
        }
        let mostRecent = lifts.sorted {

            if $0.timestamp != nil && $1.timestamp == nil {
                return true
            } else if $0.timestamp == nil && $1.timestamp != nil {
                return false
            }

            guard let first = $0.timestamp, let second = $1.timestamp else {
                return true
            }
            return first > second
        }.first
        if let mostRecent {
            Exercise.lastLiftCache.setObject(mostRecent, forKey: self)
        }
        return mostRecent
    }
}
