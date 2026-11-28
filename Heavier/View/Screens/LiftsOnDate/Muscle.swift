//
//  Muscle.swift
//  Heavier
//

import Foundation

/// A muscle an exercise works. Raw values are the codes `exercise_resolve_muscles` answers
/// with: adding or renaming one changes both.
enum Muscle: String, CaseIterable {
    case chest
    case frontDelts = "front_delts"
    case sideDelts = "side_delts"
    case rearDelts = "rear_delts"
    case triceps
    case biceps
    case forearms
    case lats
    case upperBack = "upper_back"
    case traps
    case lowerBack = "lower_back"
    case abs
    case obliques
    case quads
    case hamstrings
    case glutes
    case adductors
    case abductors
    case calves

    private static let separator: Character = ","

    /// `Exercise.muscles` as muscles. Codes this version doesn't know are skipped.
    static func list(from stored: String?) -> [Muscle] {
        (stored ?? "").split(separator: separator).compactMap { Muscle(rawValue: String($0)) }
    }

    /// The `Exercise.muscles` value for the server's codes. Nil when none is known,
    /// so the exercise stays untagged.
    static func stored(codes: [String]) -> String? {
        let known = codes.filter { Muscle(rawValue: $0) != nil }
        return known.isEmpty ? nil : known.joined(separator: String(separator))
    }

    /// The muscles a day of this movement type usually covers
    static func expected(for movementType: MovementType) -> [Muscle] {
        switch movementType {
        case .push:
            return [.chest, .frontDelts, .sideDelts, .triceps]
        case .pull:
            return [.lats, .upperBack, .rearDelts, .biceps]
        case .legs:
            return [.quads, .hamstrings, .glutes, .adductors, .abductors, .calves]
        case .core:
            return [.abs, .obliques, .lowerBack]
        case .unknown:
            return []
        }
    }

    var localizedName: String {
        switch self {
        case .chest: return String(localized: "Chest")
        case .frontDelts: return String(localized: "Front delts")
        case .sideDelts: return String(localized: "Side delts")
        case .rearDelts: return String(localized: "Rear delts")
        case .triceps: return String(localized: "Triceps")
        case .biceps: return String(localized: "Biceps")
        case .forearms: return String(localized: "Forearms")
        case .lats: return String(localized: "Lats")
        case .upperBack: return String(localized: "Upper back")
        case .traps: return String(localized: "Traps")
        case .lowerBack: return String(localized: "Lower back")
        case .abs: return String(localized: "Abs")
        case .obliques: return String(localized: "Obliques")
        case .quads: return String(localized: "Quads")
        case .hamstrings: return String(localized: "Hamstrings")
        case .glutes: return String(localized: "Glutes")
        case .adductors: return String(localized: "Inner thighs")
        case .abductors: return String(localized: "Outer hips")
        case .calves: return String(localized: "Calves")
        }
    }
}
