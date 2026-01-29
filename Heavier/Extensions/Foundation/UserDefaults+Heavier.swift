//
//  UserDefaults+Heavier.swift
//  Heavier
//
//  Created by Eric Schulte on 12/21/24.
//

import Foundation

@propertyWrapper
struct UserDefault<Value> {
    let key: String
    let defaultValue: Value
    var container: UserDefaults = .standard

    var wrappedValue: Value {
        get {
            return container.object(forKey: key) as? Value ?? defaultValue
        }
        set {
            container.set(newValue, forKey: key)
        }
    }

    var projectedValue: UserDefault<Value> {
        self
    }
}

extension UserDefaults {
    @UserDefault(key: "features", defaultValue: nil)
    static var features: [String: Int]?
    
    @UserDefault(key: "defaults_loaded", defaultValue: false)
    static var defaultsLoaded: Bool

    @UserDefault(key: "defaultsV2_loaded", defaultValue: false)
    static var defaultsV2Loaded: Bool

    @UserDefault(key: "feature_relevance_v1", defaultValue: false)
    static var featureRelevance: Bool
    
    @UserDefault(key: "feature_movement_type", defaultValue: false)
    static var featureMovementType: Bool

    @UserDefault(key: "migration_file_protection_none", defaultValue: false)
    static var migrationFileProtectionNone: Bool
}
