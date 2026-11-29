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
    let id: UUID
    let name: String
    init?(exercise: Exercise) {
        guard let name = exercise.name, let id = exercise.id else {
            return nil
        }
        self.id = id
        self.name = name
    }
}

/// The exercises each backfill still has to ask about, read into values. Build it on the
/// exercises' own context: managed objects must never reach `ExerciseDataBackfillActor`.
struct ExerciseBackfillWork: Sendable {
    let movementType: [ExerciseSendable]
    let muscles: [ExerciseSendable]

    init(_ exercises: [Exercise]) {
        // A day has many lifts of one exercise
        var seen = Set<NSManagedObjectID>()
        let exercises = exercises.filter { seen.insert($0.objectID).inserted }
        movementType = exercises.filter { $0.movementType == nil }.compactMap(ExerciseSendable.init)
        muscles = exercises.filter { $0.muscles == nil }.compactMap(ExerciseSendable.init)
    }
}

@globalActor actor ExerciseDataBackfillActor {
    static let shared = ExerciseDataBackfillActor()
    
    private struct MovementTypeResolver: Decodable {
        let movement_type: MovementType
    }
    
    private struct MuscleResolver: Decodable {
        let muscles: [String]
    }
    
    private var processedExercises: Set<UUID> = []
    private var processedMuscleExercises: Set<UUID> = []
    
    func backfillMovementTypesIfNecessary(_ exercises: [ExerciseSendable]) async {
        await withDiscardingTaskGroup { group in
            for exercise in exercises {
                group.addTask { [weak self] in
                    await self?.backfillMovementTypeIfNecessary(exercise)
                }
            }
        }
    }
    
    func backfillMovementTypeIfNecessary(_ exercise: ExerciseSendable?) async {
        guard let exercise = exercise else {
            return
        }
        // Check if this exercise has already been processed
        guard !processedExercises.contains(exercise.id) else {
            return
        }
        
        // Mark as processed to prevent concurrent duplicate processing
        processedExercises.insert(exercise.id)
        do {
            let result = try await Functions.functions()
                .httpsCallable("exercise_resolve_movement_type", requestAs: [String: String].self, responseAs: MovementTypeResolver.self)
                .call(["query": exercise.name, "preferredLanguage": Locale.preferredLanguages.first ?? "en"])
            
            await PersistenceController.shared.container.performBackgroundTask { context in
                do {
                    guard let found = Exercise.CoreData.fetch(with: exercise.id, context: context) else {
                        print("Error: Exercise object not found for objectID \(exercise.id)")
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
    
    func backfillMusclesIfNecessary(_ exercises: [ExerciseSendable]) async {
        await withDiscardingTaskGroup { group in
            for exercise in exercises {
                group.addTask { [weak self] in
                    await self?.backfillMuscles(exercise)
                }
            }
        }
    }
    
    private func backfillMuscles(_ exercise: ExerciseSendable) async {
        // Once per launch: a failure or an unknown exercise is asked again next launch
        guard processedMuscleExercises.insert(exercise.id).inserted else {
            return
        }
        do {
            let result = try await Functions.functions()
                .httpsCallable("exercise_resolve_muscles", requestAs: [String: String].self, responseAs: MuscleResolver.self)
                .call(["query": exercise.name, "preferredLanguage": Locale.preferredLanguages.first ?? "en"])
            
            guard let muscles = Muscle.stored(codes: result.muscles) else {
                return
            }
            await PersistenceController.shared.container.performBackgroundTask { context in
                do {
                    guard let found = Exercise.CoreData.fetch(with: exercise.id, context: context) else {
                        return
                    }
                    found.muscles = muscles
                    try context.save()
                } catch {
                    print("error saving muscles: \(error)")
                }
            }
        } catch {
            print("Error resolving muscles for \(exercise.name): \(error)")
        }
    }
}
