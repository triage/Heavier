//
//  RecordLiftIntentTests.swift
//  HeavierTests
//
//  Created by Eric Schulte on 1/29/25.
//

import Testing
@testable import Heavier
import CoreData

fileprivate extension Lift {
    convenience init(context: NSManagedObjectContext, exercise: Exercise, reps: Int16, sets: Int16, weight: Float) {
        self.init(context: context)
        self.reps = reps
        self.sets = sets
        self.weight = weight
        self.timestamp = Date()
    }
}


class TestCoreDataStack: NSObject {
    lazy var persistentContainer: NSPersistentContainer = {
        let description = NSPersistentStoreDescription()
        description.url = URL(fileURLWithPath: "/dev/null")
        let container = NSPersistentContainer(name: "Overload")
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        }
        return container
    }()
}

struct RecordLiftIntentTests {
    
    func createContext() -> NSManagedObjectContext {
        TestCoreDataStack().persistentContainer.newBackgroundContext()
    }
    
    func createExercise(context: NSManagedObjectContext) -> Exercise {
        let exercise = Exercise(context: context)
        exercise.name = "Test"
        return exercise
    }
    
    @Test func returnsSetsRemainingEqual() async throws {
        // Write your test here and use APIs like `#expect(...)` to check expected conditions.
        let context = createContext()
        let exercise = createExercise(context: context)
        
        let liftsOtherDay = [
            Lift(context: context, exercise: exercise, reps: 10, sets: 3, weight: 100),
        ]
        
        let liftsToday = [
            Lift(context: context, exercise: exercise, reps: 10, sets: 2, weight: 100),
        ]
        
        let setsRemaining = RecordLiftIntent.setsRemaining(previousDay: liftsOtherDay, today: liftsToday, last: liftsToday.last!)
        #expect(setsRemaining == 1)
    }
    
    @Test func returnsSetsRemainingIncreasedWeight() async throws {
        // Write your test here and use APIs like `#expect(...)` to check expected conditions.
        let context = createContext()
        let exercise = createExercise(context: context)
        
        let liftsOtherDay = [
            Lift(context: context, exercise: exercise, reps: 10, sets: 3, weight: 100),
        ]
        
        let liftsToday = [
            Lift(context: context, exercise: exercise, reps: 10, sets: 2, weight: 100),
        ]
        
        let setsRemaining = RecordLiftIntent.setsRemaining(previousDay: liftsOtherDay, today: liftsToday, last: liftsToday.last!)
        #expect(setsRemaining == 1)
    }
}
