//
//  CoreDataTestSupport.swift
//  HeavierTests
//

import CoreData
@testable import Heavier

// Two NSManagedObjectModel instances that describe the identical schema are
// still, to Core Data, two different models: entity descriptions are compared
// by instance identity, not structural equality, so an object born under one
// instance is "the wrong type" for a relationship validated against the
// other (NSInvalidArgumentException, "Unacceptable type of value for to-one
// relationship... desired type = X; given type = X"). MockAnalysisStore
// (production code) already loads its own single model instance from the
// compiled .momd's current version, so tests reuse that exact instance
// instead of loading a second, independent one - keeping the whole process
// down to one model instance rather than two "correct" ones that clash.
//
// Swift Testing also runs @Test functions across every file in the target
// concurrently, so this is a single top-level `let` referenced by every test
// file: Swift initializes it exactly once even under concurrent first access.
let sharedCoreDataTestModel: NSManagedObjectModel = {
    guard let model = MockAnalysisStore.model else {
        fatalError("Failed to load Overload Core Data model for tests")
    }
    return model
}()
