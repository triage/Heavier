//
//  Settings.Units+Spoken.swift
//  Heavier
//

import Foundation

/// Lets Siri lifts be recorded and replayed in the unit the user spoke ("20 kilograms")
/// rather than the unit set in Settings, e.g. when traveling to a gym that uses the other unit.
/// Weights are stored in kilograms; these helpers convert between that and a given unit.
extension Settings.Units {

    /// The unit for a `weightUnits` code returned by the `lift_resolve_params` cloud function
    /// ("lb" or "kg"). Returns nil when no unit was spoken or the code is unrecognized.
    init?(spokenWeightUnitsCode code: String?) {
        switch code?.lowercased() {
        case "lb":
            self = .imperial
        case "kg":
            self = .metric
        default:
            return nil
        }
    }

    /// The full unit name as Siri speaks it, e.g. "pounds"
    var spokenName: String {
        switch self {
        case .imperial:
            return String(localized: "pounds")
        case .metric:
            return String(localized: "kilograms")
        }
    }

    /// Converts a weight in this unit to the stored unit (kilograms)
    func storedWeight(fromWeight weight: Float) -> Float {
        switch self {
        case .imperial:
            return weight / Constants.Measurement.Conversion.MetricImperialConversion.factor
        case .metric:
            return weight
        }
    }

    /// Converts a stored weight (kilograms) to this unit
    func weight(fromStoredWeight storedWeight: Float) -> Float {
        switch self {
        case .imperial:
            return storedWeight * Constants.Measurement.Conversion.MetricImperialConversion.factor
        case .metric:
            return storedWeight
        }
    }

    /// Converts a weight in this unit to `units`
    func convert(weight: Double, to units: Settings.Units) -> Double {
        guard self != units else {
            return weight
        }
        return Double(units.weight(fromStoredWeight: storedWeight(fromWeight: Float(weight))))
    }
}
