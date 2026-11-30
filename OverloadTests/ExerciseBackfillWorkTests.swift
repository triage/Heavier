//
//  ExerciseBackfillWorkTests.swift
//  HeavierTests
//

import Testing
import CoreData
@testable import Heavier

struct ExerciseBackfillWorkTests {

    private func createContext() -> NSManagedObjectContext {
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        let container = NSPersistentContainer(name: "Overload", managedObjectModel: sharedCoreDataTestModel)
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        }
        return container.newBackgroundContext()
    }

    /// What goes to the backfill actor is values read here, never `Exercise` objects:
    /// it must still be readable after the objects are gone
    @Test func snapshotsWhatEachBackfillStillNeedsAsValues() {
        let context = createContext()
        let work: ExerciseBackfillWork = context.performAndWait {
            func exercise(_ name: String, movementType: String?, muscles: String?) -> Exercise {
                let exercise = Exercise(context: context)
                exercise.id = UUID()
                exercise.name = name
                exercise.movementType = movementType
                exercise.muscles = muscles
                return exercise
            }
            let exercises = [
                exercise("Kniebeuge", movementType: nil, muscles: nil),
                exercise("Планка", movementType: "core", muscles: nil),
                exercise("懸垂", movementType: nil, muscles: "lats"),
                exercise("Row", movementType: "pull", muscles: "lats")
            ]
            // A day has many lifts of one exercise
            let work = ExerciseBackfillWork(exercises + exercises)
            context.reset()
            return work
        }

        #expect(work.movementType.map(\.name) == ["Kniebeuge", "懸垂"])
        #expect(work.muscles.map(\.name) == ["Kniebeuge", "Планка"])
    }
}
