//
//  LiftsSection.swift
//  Heavier
//
//  Created by Eric Schulte on 1/14/21.
//

import Foundation
import CoreData

@Observable class LiftsSection: NSFetchedResultsSectionInfo, Equatable {
    static func == (lhs: LiftsSection, rhs: LiftsSection) -> Bool {
        return lhs.name == rhs.name
    }
    
    let exercise: Exercise
    private var hashValue: String!

    init?(name: String, lifts: [Lift]) {
        guard let exercise = lifts.first?.exercise else {
            return nil
        }
        self.exercise = exercise
        self.name = name
        self.indexTitle = name
        self.numberOfObjects = lifts.count
        self.objects = lifts
        self.hashValue = self.computeHashValue()
        self.groups = lifts.groupedByWeightAndReps.values.sorted { first, second in
            first.mostRecent.timestamp! < second.mostRecent.timestamp!
        }
    }
    
    private func computeHashValue() -> String {
        guard let lifts = objects as? [Lift],
              let first = (lifts.first)?.timestamp,
              let last = (lifts.last)?.timestamp else {
            return ""
        }
        let hashValue = lifts.identifiableHashValue
        return "\(first) - \(last) - \(hashValue)"
    }
    
    var groups: [[Lift]]?
    
    var name: String
    
    var indexTitle: String?
    
    var numberOfObjects: Int
    
    var objects: [Any]?
    
    var lifts: [Lift]? {
        return objects as? [Lift]
    }
}

extension LiftsSection: Identifiable {
    // swiftlint:disable:next identifier_name
    var id: String {
        hashValue
    }
}

extension LiftsSection {
    /// Splits already-sorted lifts into sections the way `NSFetchedResultsController`
    /// does: each run of adjacent lifts sharing a value for `sectionNameKeyPath`
    /// becomes one section.
    ///
    /// Built from the controller's `fetchedObjects` rather than its `sections`,
    /// because the section info the controller hands back is not refreshed when an
    /// object is inserted into a section that already exists. A lift saved for a day
    /// the exercise already had lifts on left that day's section reporting the lifts
    /// it held when the section was first created.
    static func sections(lifts: [Lift], sectionNameKeyPath: String) -> [LiftsSection] {
        var sections = [LiftsSection]()
        var currentName: String?
        var currentLifts = [Lift]()

        func closeCurrentSection() {
            guard let name = currentName, !currentLifts.isEmpty else {
                return
            }
            if let section = LiftsSection(name: name, lifts: currentLifts) {
                sections.append(section)
            }
        }

        for lift in lifts {
            let name = sectionName(for: lift, sectionNameKeyPath: sectionNameKeyPath)
            if name != currentName {
                closeCurrentSection()
                currentName = name
                currentLifts = []
            }
            currentLifts.append(lift)
        }
        closeCurrentSection()

        return sections
    }

    /// Matches how the controller names a section: the key path's value, described.
    /// Key paths can point at non-strings - `exercise.id` is a `UUID` - so everything
    /// goes through `String(describing:)`.
    private static func sectionName(for lift: Lift, sectionNameKeyPath: String) -> String {
        guard let value = lift.value(forKeyPath: sectionNameKeyPath) else {
            return ""
        }
        return String(describing: value)
    }
}
