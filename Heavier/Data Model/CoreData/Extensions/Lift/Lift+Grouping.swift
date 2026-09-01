//
//  Lift+Grouping.swift
//  Overload
//
//  Created by Eric Schulte on 12/1/20.
//

import Foundation

extension Lift {
    
    /// Held rather than rebuilt per call: the day identifier is read once per lift
    /// every time the history's sections are evaluated, and a DateFormatter is
    /// expensive to make. The format is fixed, so there is nothing locale-dependent
    /// to invalidate.
    static let dayGroupingFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.timeStyle = .none
        dateFormatter.dateFormat = "yyyy-DD"
        return dateFormatter
    }()
    
    private static let monthGroupingFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.timeStyle = .none
        dateFormatter.dateFormat = "yyyy-MM"
        return dateFormatter
    }()
    
    @objc var dayGroupingIdentifier: String? {
        guard let timestamp = timestamp else {
            return nil
        }
        return Lift.dayGroupingFormatter.string(from: timestamp)
    }
    
    @objc var monthGroupingIdentifier: String? {
        guard let timestamp = timestamp else {
            return nil
        }
        return Lift.monthGroupingFormatter.string(from: timestamp)
    }
    
    @objc var weightsRepsGroupingIdentifier: String {
        "\(weight) - \(reps)"
    }
}

extension RandomAccessCollection where Element == Lift {    
    var groupedByWeightAndReps: [String: [Element]] {
        Dictionary(grouping: self) { (lift) -> String in
            lift.weightsRepsGroupingIdentifier
        }
    }
}

extension Array where Element == Lift {
    /// A day's lifts collapsed to one entry per weight and reps combination, in the
    /// order they were performed.
    var weightAndRepGroups: [[Lift]] {
        groupedByWeightAndReps.values.sorted { first, second in
            (first.mostRecent.timestamp ?? .distantPast) < (second.mostRecent.timestamp ?? .distantPast)
        }
    }
    
    var mostRecent: Element {
        return sorted { (first, second) -> Bool in
            first.timestamp! < second.timestamp!
        }.last!
    }
}
