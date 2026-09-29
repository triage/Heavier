//
//  ListViewObservable.swift
//  Heavier
//

import Foundation
import CoreData
import Combine
import Intents

final class ListViewObservable: NSObject, ObservableObject, NSFetchedResultsControllerDelegate {
    private enum Constants {
        /// Delay between the last keystroke and running the search fetch, so a fresh
        /// Core Data fetch + sort isn't triggered on every character typed.
        static let searchDebounce: RunLoop.SchedulerTimeType.Stride = .milliseconds(250)
    }

    @Published var rows = [AnyHashable]()
    @Published var query: String = ""

    private let service: ListService
    private let fetchedResultsController: NSFetchedResultsController<Exercise>
    private var cancellables = Set<AnyCancellable>()

    init(service: ListService = ListService(context: PersistenceController.shared.container.viewContext)) {
        self.service = service
        fetchedResultsController = service.makeFetchedResultsController(query: nil)
        super.init()
        fetchedResultsController.delegate = self
        fetchRows()

        $query
            .dropFirst()
            .removeDuplicates()
            .debounce(for: Constants.searchDebounce, scheduler: RunLoop.main)
            .sink { [weak self] query in
                self?.updateSearch(query)
            }
            .store(in: &cancellables)
    }

    private func updateSearch(_ query: String) {
        fetchedResultsController.fetchRequest.predicate = Exercise.CoreData.predicate(query: query)
        fetchRows()
    }

    func fetchRows() {
        do {
            try fetchedResultsController.performFetch()
            guard let exercises = fetchedResultsController.fetchedObjects else {
                return
            }
            rows = service.rows(from: exercises, query: query)
        } catch { }
    }

    func controller(
        _ controller: NSFetchedResultsController<NSFetchRequestResult>,
        didChange anObject: Any,
        at indexPath: IndexPath?,
        for type: NSFetchedResultsChangeType,
        newIndexPath: IndexPath?
    ) {
        // Adding or deleting a lift reports its exercise as updated. Invalidate here as well as in
        // `Exercise.observeLiftChanges()` because this is guaranteed to run before
        // `controllerDidChangeContent` re-sorts on `lastLiftDate`.
        (anObject as? Exercise)?.invalidateLiftCaches()
    }

    func controllerDidChangeContent(_ controller: NSFetchedResultsController<NSFetchRequestResult>) {
        guard let exercises = controller.fetchedObjects as? [Exercise] else {
            return
        }
        rows = service.rows(from: exercises, query: query)
    }
}
