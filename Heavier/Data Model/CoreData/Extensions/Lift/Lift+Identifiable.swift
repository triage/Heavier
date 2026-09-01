//
//  Lift+Identifiable.swift
//  Heavier
//
//  Created by Eric Schulte on 7/4/21.
//

import Foundation

extension Array where Element == Lift {
    var identifiableHashValue: String {
        compactMap { lift in
            "\(lift.shortDescription(units: Settings.shared.units))"
        }.joined(separator: "-")
    }
    
    /// Everything a day's row draws, so the row can be given an identity that
    /// changes when any of it does.
    ///
    /// SwiftUI compares a view's inputs to decide whether to re-run its body, and
    /// the row's inputs are managed object *references*: editing a lift's reps
    /// changes what the row should say without changing the array it was handed, so
    /// the row was never rebuilt and kept showing the old grouping.
    ///
    /// Reads the attributes directly rather than going through
    /// `identifiableHashValue`, which formats weights against the current units and
    /// leaves out notes - which the row does render.
    var dayRowIdentifier: String {
        map { lift in
            "\(lift.sets)x\(lift.reps)@\(lift.weight)|\(lift.notes ?? "")"
        }.joined(separator: "-")
    }
}
