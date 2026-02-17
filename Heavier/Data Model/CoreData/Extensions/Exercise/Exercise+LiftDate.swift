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
    
    static var lastGroupCache = NSCache<Exercise, NSArray>()
    
    func clearLastGroupShortDescriptionCache() {
        Exercise.lastGroupCache.removeObject(forKey: self)
    }
    
    func lastGroup(context: NSManagedObjectContext) -> [[Lift]]? {
        if let cached = Exercise.lastGroupCache.object(forKey: self) as? [NSArray] {
            let groups = cached.compactMap { $0 as? [Lift] }
            if !groups.isEmpty { return groups }
        }
        guard let lastLift = lastLift,
              let timestamp = lastLift.timestamp else {
            return nil
        }

        let fetchRequest = Lift.CoreData.fetchRequest(
            exercise: self,
            ascending: true,
            date: timestamp
        )

        guard let results = try? context.fetch(fetchRequest),
              !results.isEmpty else {
            return nil
        }

        let groups = results.groupedByWeightAndReps.values.sorted { first, second in
            first.mostRecent.timestamp! < second.mostRecent.timestamp!
        }

        let nsGroups = groups.map { $0 as NSArray } as NSArray
        Exercise.lastGroupCache.setObject(nsGroups, forKey: self)
        return groups
    }
    
    var lastLift: Lift? {
        guard let lifts = lifts?.array as? [Lift] else {
            return nil
        }
        return lifts.sorted {
            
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
    }
}
