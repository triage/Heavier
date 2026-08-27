//
//  LiftsObservable.swift
//  Overload
//
//  Created by Eric Schulte on 11/21/20.
//

import Foundation
import CoreData
import Combine

enum LiftsObservableSubject {
    case inserted(lift: Lift, didMeetVolumeGoal: Bool)
    case updated(lift: Lift)
}

@Observable final class LiftsObservable: NSObject, Publisher {
    
    typealias Output = LiftsObservableSubject
    typealias Failure = Never
    
    // Subject to manage the sending of values
    private let liftSubject = PassthroughSubject<Output, Never>()
    
    // Conformance to Publisher
    func receive<S>(subscriber: S) where S : Subscriber, Failure == S.Failure, Output == S.Input {
        liftSubject.receive(subscriber: subscriber)
    }
    
    var lifts: [Lift] = []
    var sections: [LiftsSection] = []
    private let fetchedResultsController: NSFetchedResultsController<Lift>
    /// Kept so sections can be rebuilt from `fetchedObjects` on every change.
    private let sectionNameKeyPath: String
    
    private init(fetchedResultsController: NSFetchedResultsController<Lift>, sectionNameKeyPath: String) {
        self.fetchedResultsController = fetchedResultsController
        self.sectionNameKeyPath = sectionNameKeyPath
        super.init()
        
        fetchedResultsController.delegate = self
        do {
            try fetchedResultsController.performFetch()
            reload()
            Task {
                await backfillMovementTypes()
            }
        } catch { /* noop */}
    }
    
    /// Re-reads the controller's fetched objects and re-derives the sections from
    /// them. The controller's own `sections` are deliberately not used: they are not
    /// refreshed when an object is inserted into a section that already exists, which
    /// left a day's row showing the lifts it had before the newest one was saved.
    private func reload() {
        lifts = fetchedResultsController.fetchedObjects ?? []
        sections = LiftsSection.sections(lifts: lifts, sectionNameKeyPath: sectionNameKeyPath)
    }
    
    @ExerciseDataBackfillActor func backfillMovementTypes() async {
        let exercisesWithoutMovementTypes = lifts.compactMap {
            $0.exercise
        }.filter {
            $0.movementType == nil
        }
        await ExerciseDataBackfillActor.shared.backfillMovementTypesIfNecessary(exercisesWithoutMovementTypes)
    }
    
    convenience init(
        dateComponents: DateComponents,
        context managedObjectContext: NSManagedObjectContext
    ) {
        self.init(
            fetchedResultsController: NSFetchedResultsController(
                fetchRequest: Lift.CoreData.fetchRequest(day: dateComponents)!,
                managedObjectContext: managedObjectContext,
                sectionNameKeyPath: Lift.CoreData.KeyPath.exerciseId,
                cacheName: nil
            ),
            sectionNameKeyPath: Lift.CoreData.KeyPath.exerciseId
        )
    }
    
    convenience init(
        exercise: Exercise,
        dateComponents: DateComponents,
        context managedObjectContext: NSManagedObjectContext
    ) {
        self.init(
            fetchedResultsController: NSFetchedResultsController(
                fetchRequest: Lift.CoreData.fetchRequest(exercise: exercise, ascending: true, day: dateComponents),
                managedObjectContext: managedObjectContext,
                sectionNameKeyPath: Lift.CoreData.KeyPath.exerciseId,
                cacheName: nil
            ),
            sectionNameKeyPath: Lift.CoreData.KeyPath.exerciseId
        )
    }
    
    convenience init(
        exercise: Exercise?,
        context managedObjectContext: NSManagedObjectContext,
        ascending: Bool = true,
        sectionNameKeyPath: String = #keyPath(Lift.dayGroupingIdentifier)
    ) {
        self.init(
            fetchedResultsController: NSFetchedResultsController(
                fetchRequest: Lift.CoreData.fetchRequest(exercise: exercise, ascending: ascending),
                managedObjectContext: managedObjectContext,
                sectionNameKeyPath: sectionNameKeyPath,
                cacheName: nil
            ),
            sectionNameKeyPath: sectionNameKeyPath
        )
    }
}

extension LiftsObservable: NSFetchedResultsControllerDelegate {
    func controllerDidChangeContent(_ controller: NSFetchedResultsController<NSFetchRequestResult>) {
        reload()
    }
    
    func controller(_ controller: NSFetchedResultsController<NSFetchRequestResult>,
                    didChange anObject: Any,
                    at indexPath: IndexPath?,
                    for type: NSFetchedResultsChangeType,
                    newIndexPath: IndexPath?) {
        switch type {
        case .insert:
            if let inserted = anObject as? Lift {
                guard let exercise = inserted.exercise, let liftsToday = exercise.liftsToday() else {
                    return
                }
                Task {
                    if let sendable = ExerciseSendable(exercise: exercise) {
                        await ExerciseDataBackfillActor.shared.backfillMovementTypeIfNecessary(sendable)
                    }
                }
                var previousVolume = liftsToday.volume
                if let previousDate = exercise.liftsOnPreviousDay() {
                    previousVolume = previousDate.1.volume
                }
                liftSubject.send(.inserted(lift: inserted, didMeetVolumeGoal: liftsToday.volume > previousVolume))
            }
        case .update:
            if let updated = anObject as? Lift {
                liftSubject.send(.updated(lift: updated))
            }
        default:
            break
        }
    }
}
