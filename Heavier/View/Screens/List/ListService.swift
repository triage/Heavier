//
//  ListService.swift
//  Heavier
//

import Foundation
import CoreData

/// Fetches and orders `Exercise` rows for the Exercises list/search screen.
///
/// Search results are ordered with the exercise most recently logged first, so this relies on
/// `Exercise.lastLiftDate` (backed by `Exercise.lastLiftCache`) staying cheap to read — see
/// `Exercise+LiftDate.swift`.
public class ListService {
    private let context: NSManagedObjectContext

    public init(context: NSManagedObjectContext = PersistenceController.shared.container.viewContext) {
        self.context = context
    }

    public func makeFetchedResultsController(query: String?) -> NSFetchedResultsController<Exercise> {
        NSFetchedResultsController(
            fetchRequest: Exercise.CoreData.searchFetchRequest(query),
            managedObjectContext: context,
            sectionNameKeyPath: nil,
            cacheName: nil
        )
    }

    /// Orders fetched exercises by most-recently-lifted first, then surfaces a direct
    /// name match (or an "add new" placeholder row) at the top of the list.
    public func rows(from exercises: [Exercise], query: String) -> [AnyHashable] {
        var rows: [AnyHashable] = exercises.sorted {
            if $0.lastLiftDate != nil && $1.lastLiftDate == nil {
                return true
            } else if $0.lastLiftDate == nil && $1.lastLiftDate != nil {
                return false
            }
            guard let first = $0.lastLiftDate, let second = $1.lastLiftDate else {
                return false
            }
            return first > second
        }

        if let directMatch = exercises.first(where: { $0.name?.lowercased() == query.lowercased() }),
           let index = rows.firstIndex(of: directMatch) {
            // Found a direct match. Move it to first position.
            rows.move(fromOffsets: IndexSet(integer: index), toOffset: 0)
        } else if query.count > 0 {
            rows.insert(query, at: 0)
        }
        return rows
    }
}
