//
//  Persistence.swift
//  Overload
//
//  Created by Eric Schulte on 9/22/20.
//

import CoreData
import Combine

struct PersistenceController {
    static let shared = PersistenceController()
    
    static var scrapContext: NSManagedObjectContext = {
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.parent = PersistenceController.shared.container.viewContext
        return context
    } ()

    static var preview: PersistenceController = {
        let result = PersistenceController(inMemory: true)
        let viewContext = result.container.viewContext
        let exerciseNames = ["Romanian Deadlift", "Back Squat", "Bench Press"]
        for exerciseIndex in 0..<exerciseNames.count {
            let exercise = Exercise(context: viewContext)
            exercise.name = exerciseNames[exerciseIndex]
            exercise.id = UUID()
            
            var lifts = NSMutableOrderedSet()
            for liftIndex in 0..<90 {
                let lift = Lift(context: viewContext)
                lift.id = UUID()
                lift.timestamp = Date() + TimeInterval((liftIndex * 60 * 60 * 24))
                lift.reps = 10
                lift.sets = 3
                lift.weight = 135
                lift.exercise = exercise
                lifts.add(lift)
            }
            
            exercise.lifts = lifts
        }
        do {
            try viewContext.save()
        } catch {
            // Replace this implementation with code to handle the error appropriately.
            // fatalError() causes the application to generate a crash log and terminate.
            // You should not use this function in a shipping application, although it may be useful during development.
            let nsError = error as NSError
            fatalError("Unresolved error \(nsError), \(nsError.userInfo)")
        }
        return result
    }()

    let container: NSPersistentCloudKitContainer
    
    private static var defaultsKey = "defaults_loaded"
    private static var defaultsV2Key = "defaultsV2_loaded"
    private static var featureAddRelevanceKey = "feature_relevance_v1"
    
    class ExerciseJSONObject: Decodable {
        let name: String
        let relevance: Int
        let movementType: String?
    }

    init(inMemory: Bool = false) {
        // Before any fetched results controller exists, so cached lift state is always
        // invalidated ahead of controllers re-sorting on it.
        Exercise.observeLiftChanges()
        container = NSPersistentCloudKitContainer(name: "Overload")
        if inMemory {
            container.persistentStoreDescriptions.first!.url = URL(fileURLWithPath: "/dev/null")
        }

        // Allow Siri intents to access data when device is locked (after first unlock since boot)
        // Without this, Siri will prompt "You'll need to unlock your iPhone first"
        if let description = container.persistentStoreDescriptions.first {
            description.setOption(
                FileProtectionType.completeUntilFirstUserAuthentication as NSObject,
                forKey: NSPersistentStoreFileProtectionKey
            )

            // Migrate existing store files to use completeUntilFirstUserAuthentication BEFORE loading.
            // The protection attribute is set when the store is created and persists,
            // so we must change it on existing files before Core Data opens them.
            if let storeURL = description.url {
                PersistenceController.migrateFileProtectionIfNecessary(storeURL: storeURL)
            }
        }

        container.viewContext.automaticallyMergesChangesFromParent = true
        container.loadPersistentStores(completionHandler: { (_, error) in
            if let error = error as NSError? {
                // Replace this implementation with code to handle the error appropriately.
                // fatalError() causes the application to generate a crash log and terminate.
                // You should not use this function in a shipping application, although it may
                // be useful during development.

                /*
                Typical reasons for an error here include:
                * The parent directory does not exist, cannot be created, or disallows writing.
                * The persistent store is not accessible, due to permissions or data protection
                * when the device is locked.
                * The device is out of space.
                * The store could not be migrated to the current model version.
                Check the error message to determine what the actual problem was.
                */
                fatalError("Unresolved error \(error), \(error.userInfo)")
            } else {
                PersistenceController.performDataMigration()
            }
        })
    }
    
    @discardableResult
    private static func importDefaultExercisesIfNecessary() async -> Bool {
        if UserDefaults.defaultsLoaded == true {
            // already have old-style default content
            if UserDefaults.featureRelevance == false {
                // upgrade
                let _ = await PersistenceController.shared.container.performBackgroundTask { (context) -> Bool in
                    guard let exercises: [ExerciseJSONObject]
                            = JSONSerialization.load(fileName: "exercises-default") else {
                        return false
                    }
                    exercises.forEach { json in
                        let fetchRequest: NSFetchRequest<Exercise> = Exercise.fetchRequest()
                        fetchRequest.predicate = NSPredicate(format: "name =[c] %@", json.name)
                        if let results: [Exercise] = try? context.fetch(fetchRequest) {
                            results.forEach {
                                $0.relevance = Int16(json.relevance)
                                $0.movementType = json.movementType
                            }
                        }
                    }
                    do {
                        try context.save()
                        UserDefaults.featureRelevance = true
                        return true
                    } catch {
                        return true
                    }
                }
            } else {
                return false
            }
        }
        return false
    }
    
    @discardableResult
    private static func addRelevanceIfNecessary() -> Future<Bool, Never> {
        Future { promise in
            if UserDefaults.defaultsV2Loaded == false {
                PersistenceController.shared.container.performBackgroundTask { (context) in
                    guard let exercises: [ExerciseJSONObject]
                            = JSONSerialization.load(fileName: "exercises-default") else {
                        return
                    }
                    exercises.forEach { json in
                        let localizedName = String(localized: LocalizedStringResource(String.LocalizationValue(json.name), table: "Exercises"))
                        guard let exercise
                                = Exercise(
                                    name: localizedName.capitalized,
                                    relevance: json.relevance,
                                    movementType: json.movementType,
                                    context: context
                                ) else {
                            return
                        }
                        exercise.id = UUID()
                    }
                    do {
                        try context.save()
                        UserDefaults.defaultsV2Loaded = true
                        promise(.success(true))
                    } catch {
                        promise(.success(true))
                    }
                }
            }
            promise(.success(false))
        }
    }
    
    @discardableResult
    private static func addMovementTypeIfNecessary() -> Future<Bool, Never> {
        Future { promise in
            if UserDefaults.featureMovementType == false {
                PersistenceController.shared.container.performBackgroundTask { (context) in
                    guard let exercisesJSON: [ExerciseJSONObject]
                            = JSONSerialization.load(fileName: "exercises-default") else {
                        return
                    }
                    do {
                        let exercises = try context.fetch(Exercise.fetchRequest())
                        exercises.forEach { exercise in
                            let matchingExercise = exercisesJSON.first {
                                exercise.name?.lowercased() == $0.name.lowercased()
                            }
                            if let matchingExercise = matchingExercise {
                                exercise.movementType = matchingExercise.movementType
                            }
                        }
                        
                        try context.save()
                        UserDefaults.featureMovementType = true
                        promise(.success(true))
                    } catch {
                        promise(.success(true))
                    }
                }
            }
            promise(.success(false))
        }
    }
    
    private static func performDataMigration() {
        Task {
            let migrated = await importDefaultExercisesIfNecessary()
            if !migrated {
                addRelevanceIfNecessary()
            }
            addMovementTypeIfNecessary()
        }
    }

    /// Migrates existing Core Data store files to use completeUntilFirstUserAuthentication,
    /// allowing Siri intents to access data after the device's first unlock since boot.
    /// Must be called BEFORE loadPersistentStores since the file must not be open.
    private static func migrateFileProtectionIfNecessary(storeURL: URL) {
        guard !UserDefaults.migrationFileProtectionNone else {
            return
        }

        let fileManager = FileManager.default
        // Core Data SQLite stores have multiple files: .sqlite, .sqlite-wal, .sqlite-shm
        let relatedExtensions = ["", "-wal", "-shm"]

        for ext in relatedExtensions {
            let fileURL = ext.isEmpty ? storeURL : storeURL.deletingPathExtension().appendingPathExtension(storeURL.pathExtension + ext)

            guard fileManager.fileExists(atPath: fileURL.path) else {
                continue
            }

            do {
                try fileManager.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: fileURL.path
                )
            } catch {
                // Log but don't fail - the store will still work, just may prompt for unlock
                print("Failed to update file protection for \(fileURL.path): \(error)")
            }
        }

        UserDefaults.migrationFileProtectionNone = true
    }
}

