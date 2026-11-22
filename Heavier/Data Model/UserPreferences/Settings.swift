//
//  Settings.swift
//  Overload
//
//  Created by Eric Schulte on 12/1/20.
//

import Foundation
import Combine

@Observable final class Settings {
    
    static let shared = Settings()
    
    private enum Keys {
        static let units = "units"
        static let goal = "goal"
        static let userNotes = "userNotes"
        static let contributeSiriCorrections = "contributeSiriCorrections"
    }

    /// Where every setting is stored. `.standard` in the app; a throwaway suite in tests.
    @ObservationIgnored private let defaults: UserDefaults
    
    enum Units: Int, CustomStringConvertible, CaseIterable, Identifiable {
        case imperial
        case metric
        
        init(measurementSystem: Locale.MeasurementSystem) {
            switch (measurementSystem) {
            case .metric:
                self = .metric
            default:
                self = .imperial
            }
        }
        
        var description: String {
            switch self {
            case .imperial:
                return String(localized: "Imperial (lb)", comment: "Settings - Units - Imperial")
            case .metric:
                return String(localized: "Metric (kg)", comment: "Settings - Units - Metric")
            }
        }
        
        var jsonDescription: String {
            switch self {
            case .imperial:
                return String(localized: "lb", comment: "Pounds (abbreviation)")
            case .metric:
                return String(localized: "kg", comment: "Kilgrams (abbreviation)")
            }
        }
        
        // swiftlint:disable:next identifier_name
        var id: Int {
            rawValue   
        }
        
        var maxWeight: Float {
            switch self {
            case .imperial:
                return 700
            case .metric:
                return 320
            }
        }
        
        var interval: Float {
            switch self {
            case .imperial:
                return 5
            case .metric:
                return 2.5
            }
        }
        
        var defaultWeight: Float {
            switch self {
            case .imperial:
                return 45
            case .metric:
                return 20
            }
        }
        
        var label: String {
            switch self {
            case .imperial:
                return String(localized: "lb", comment: "Pounds (abbreviation")
            case .metric:
                return String(localized: "kg", comment: "Kilograms (abbreviation")
            }
        }

        /// Spelled-out unit name for prose. `label` is the abbreviation used in
        /// dense numeric UI; this one reads as part of a sentence.
        var pluralName: String {
            switch self {
            case .imperial:
                return String(localized: "pounds", comment: "Pounds (plural, spelled out)")
            case .metric:
                return String(localized: "kilograms", comment: "Kilograms (plural, spelled out)")
            }
        }
    }

    enum Goal: Int, CustomStringConvertible, CaseIterable, Identifiable {
        case hypertrophy
        case strength
        case endurance

        var description: String {
            switch self {
            case .hypertrophy:
                return String(localized: "Hypertrophy (Muscle Growth)", comment: "Settings - Goal - Hypertrophy")
            case .strength:
                return String(localized: "Strength (Max Weight)", comment: "Settings - Goal - Strength")
            case .endurance:
                return String(localized: "Endurance (High Reps)", comment: "Settings - Goal - Endurance")
            }
        }

        var jsonDescription: String {
            switch self {
            case .hypertrophy:
                return "hypertrophy"
            case .strength:
                return "strength"
            case .endurance:
                return "endurance"
            }
        }

        // swiftlint:disable:next identifier_name
        var id: Int {
            rawValue
        }
    }

    var units: Units = Units(measurementSystem: Locale.current.measurementSystem) {
        didSet {
            defaults.set(units.rawValue as NSNumber, forKey: Settings.Keys.units)
        }
    }

    var goal: Goal = Goal.hypertrophy {
        didSet {
            defaults.set(goal.rawValue as NSNumber, forKey: Settings.Keys.goal)
        }
    }

    var userNotes: String = "" {
        didSet {
            defaults.set(userNotes, forKey: Settings.Keys.userNotes)
        }
    }

    /// Whether the user opted in to sharing Siri mishearings (misheard name → exercise, no identity)
    /// so Siri recognises them for everyone. Off until the user turns it on.
    var contributeSiriCorrections: Bool = false {
        didSet {
            defaults.set(contributeSiriCorrections, forKey: Settings.Keys.contributeSiriCorrections)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let number = defaults.object(forKey: Settings.Keys.units) as? NSNumber {
            units = Units(rawValue: number.intValue)!
        } else {
            units = Units(measurementSystem: Locale.current.measurementSystem)
        }

        if let number = defaults.object(forKey: Settings.Keys.goal) as? NSNumber {
            goal = Goal(rawValue: number.intValue)!
        } else {
            goal = .hypertrophy
        }

        if let notes = defaults.string(forKey: Settings.Keys.userNotes) {
            userNotes = notes
        } else {
            userNotes = ""
        }

        contributeSiriCorrections = defaults.bool(forKey: Settings.Keys.contributeSiriCorrections)
    }
}
