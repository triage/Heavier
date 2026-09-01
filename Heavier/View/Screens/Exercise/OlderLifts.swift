//
//  OlderLifts.swift
//  Heavier
//
//  Created by Eric Schulte on 1/10/21.
//

import Foundation
import CoreData
import SwiftUI

struct OlderLift: View {
    let day: Date
    let lifts: [Lift]
    
    func volume(lifts: [Lift]) -> String? {
        if lifts.isBodyweight {
            return "\(lifts.reps) reps"
        }
        let volume = Lift.localize(weight: lifts.volume)
        guard
            let formatted = Lift.weightsFormatter.string(from: NSNumber(value: volume)) else {
                return nil
        }
        return "\(formatted) \(Settings.shared.units.label)"
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            HStack {
                Text(MostRecentLift.lastLiftDateFormatter.string(from: day))
                    .foregroundStyle(Color(.calendarDayLifts))
                    .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                
                Spacer()
                
                if let volume = volume(lifts: lifts) {
                    Text(volume)
                        .foregroundStyle(Color(.calendarDayLifts))
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                }
            }
            
            GroupedLiftsOnDay(groups: lifts.weightAndRepGroups)
        }
        .padding(Theme.Spacing.medium)
        .background(
            RoundedRectangle(cornerRadius: Theme.Spacing.medium)
                .fill(Color(.textInverseBackground).opacity(0.07))
        )
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.small)
    }
}

/// The exercise's history, one row per day it was lifted on.
///
/// The days come from a `SectionedFetchRequest` rather than from the host's
/// `LiftsObservable`. `SectionedFetchRequest` is a `DynamicProperty`, so SwiftUI
/// drives its updates itself and it works out its own sections. Reading sections
/// off an observable instead put both of those in our hands and we got both wrong:
/// the only access to the observable was inside this `LazyVStack`'s content
/// closure, which SwiftUI evaluates lazily - outside the observation tracking that
/// runs during `body` - so nothing ever invalidated this view; and the sections
/// themselves came from `NSFetchedResultsController.sections`, which is not
/// refreshed when a lift is inserted into a day that already has one. A lift saved
/// from this screen only showed up after navigating away and back.
struct OlderLifts: View {
    /// Newest day first. The identifier is optional because a lift with no
    /// timestamp has no day; those sort last and render nothing.
    @SectionedFetchRequest private var days: SectionedFetchResults<String?, Lift>

    /// Setting this pushes the screen for that date. The host registers the destination.
    @Binding var dateSelected: Date?

    init(exercise: Exercise, dateSelected: Binding<Date?>) {
        self._dateSelected = dateSelected
        self._days = SectionedFetchRequest(
            sectionIdentifier: Lift.CoreData.History.sectionIdentifier,
            sortDescriptors: Lift.CoreData.History.sortDescriptors,
            predicate: Lift.CoreData.Predicate.exercise(exercise),
            animation: .default
        )
    }

    var body: some View {
        LazyVStack(alignment: .leading) {
            ForEach(days) { day in
                let lifts = Array(day)
                if let timestamp = lifts.first?.timestamp {
                    Button {
                        dateSelected = timestamp
                    } label: {
                        // Identity from the values the row draws, not from the
                        // lifts it holds - see `dayRowIdentifier`.
                        OlderLift(day: timestamp, lifts: lifts)
                            .id(lifts.dayRowIdentifier)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct OlderLiftsPreviews: PreviewProvider {
    static var previews: some View {
        
        Settings.shared.units = .metric
        
        let moc = PersistenceController.preview.container.viewContext
        
        let exercise = Exercise(context: moc)
        exercise.name = "Romanian Deadlift"
        exercise.id = UUID()
        var lifts = [Lift]()
        let secondsPerDay: TimeInterval = 60 * 60 * 24
        for date in [Date(), Date().addingTimeInterval(secondsPerDay), Date().addingTimeInterval(secondsPerDay * 2)] {
            for index in 0...3 {
                let lift = Lift(context: moc)
                lift.reps = 10 + Int16(index)
                lift.sets = 1
                lift.notes = "Middle\nHigh Outside"
                lift.weight = 20
                lift.id = UUID()
                lift.timestamp = date
                lifts.append(lift)
            }
        }
        exercise.lifts = NSOrderedSet(array: lifts)

        return Group {
            NavigationStack {
                OlderLifts(exercise: exercise, dateSelected: .constant(nil))
            }
            .previewDisplayName("light")
            NavigationStack {
                OlderLifts(exercise: exercise, dateSelected: .constant(nil))
            }
            .previewDisplayName("dark")
            .colorScheme(.dark)
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
