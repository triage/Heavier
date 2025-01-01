//
//  ExerciseDataBackfiller.swift
//  Heavier
//
//  Created by Eric Schulte on 12/31/24.
//

import Foundation
import FirebaseFunctions
import CoreData

struct ExerciseSendable: Sendable {
    let managedObjectID: NSManagedObjectID
    let name: String
    init?(exercise: Exercise) {
        guard let name = exercise.name else {
            return nil
        }
        self.managedObjectID = exercise.objectID
        self.name = name
    }
}

actor ExerciseDataBackfiller {
    static let shared = ExerciseDataBackfiller()
    
    private struct MovementTypeResolver: Decodable {
        let movement_type: MovementType
    }
    
    private var processedExercises: Set<NSManagedObjectID> = []
    
    func backfillMovementTypesIfNecessary(_ exercises: [Exercise]) async {
        do {
            let exercises = exercises.filter {
                $0.movementType == nil
            }
            try exercises.first?.managedObjectContext?.obtainPermanentIDs(for: exercises)
            let sendables = exercises.map {
                ExerciseSendable(exercise: $0)
            }
            await withDiscardingTaskGroup { group in
                for exercise in sendables {
                    group.addTask { [weak self] in
                        await self?.backfillMovementTypeIfNecessary(exercise)
                    }
                }
            }
        } catch(let error) {
            print("error getting ids: \(error)")
        }
    }
    
    func backfillMovementTypeIfNecessary(_ exercise: ExerciseSendable?) async {
        guard let exercise = exercise else {
            return
        }
        // Check if this exercise has already been processed
        guard !processedExercises.contains(exercise.managedObjectID) else {
            return
        }
        
        // Mark as processed to prevent concurrent duplicate processing
        processedExercises.insert(exercise.managedObjectID)
        do {
            let result = try await Functions.functions()
                .httpsCallable("exercise_resolve_movement_type", requestAs: [String: String].self, responseAs: MovementTypeResolver.self)
                .call(["query": exercise.name])
            
            await PersistenceController.shared.container.performBackgroundTask { context in
                do {
                    guard let found = try context.existingObject(with: exercise.managedObjectID) as? Exercise else {
                        print("Error: Exercise object not found for objectID \(exercise.managedObjectID)")
                        return
                    }
                    found.movementType = result.movement_type.rawValue
                    try context.save()
                } catch (let error) {
                    /* noop */
                    print("error saving:\(error)")
                }
            }
        } catch(let error) {
            /* noop */
            print("Error resolving movement type for \(exercise.name): \(error)")
        }
    }
}

