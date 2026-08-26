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
    var section: LiftsSection
    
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
    
    var day: Date? {
        section.lifts?.first?.timestamp
    }
    
    var body: some View {
        if let day = day, let groups = section.groups {
            VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
                HStack {
                    Text(MostRecentLift.lastLiftDateFormatter.string(from: day))
                        .foregroundStyle(Color(.calendarDayLifts))
                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    
                    Spacer()
                    
                    if let volume = volume(lifts: section.lifts!) {
                        Text(volume)
                            .foregroundStyle(Color(.calendarDayLifts))
                            .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                    }
                }
                
                GroupedLiftsOnDay(groups: groups)
            }
            .padding(Theme.Spacing.medium)
            .background(
                RoundedRectangle(cornerRadius: Theme.Spacing.medium)
                    .fill(Color(.textInverseBackground).opacity(0.07))
            )
            .padding(.horizontal, Theme.Spacing.medium)
            .padding(.vertical, Theme.Spacing.small)
        } else {
            EmptyView()
        }
    }
}

/// The exercise's history, grouped by day.
///
/// Deliberately *not* `Equatable`: it used to compare `exercise.lifts`, but both
/// sides of that comparison were the same `Exercise` instance, so `==` was always
/// true and SwiftUI skipped every update of this view - a lift added from this
/// screen only appeared after popping back and re-entering `ExerciseView`.
///
/// The sections come from the host's `LiftsObservable` rather than a second
/// fetched results controller of our own, so a newly inserted lift reaches the
/// list through the same update that refreshes the rest of the screen.
struct OlderLifts: View {
    /// The host's observable - the same lifts the calendar and charts sections read.
    let lifts: LiftsObservable

    /// Setting this pushes the screen for that date. The host registers the destination.
    @Binding var dateSelected: Date?

    var body: some View {
        LazyVStack(alignment: .leading) {
            ForEach(lifts.sections, id: \.id) { section in
                if let firstLift = section.lifts?.first, let timestamp = firstLift.timestamp {
                    Button {
                        dateSelected = timestamp
                    } label: {
                        OlderLift(section: section)
                            .id(section.id)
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

        let observable = LiftsObservable(exercise: exercise, context: moc, ascending: false)

        return Group {
            NavigationStack {
                OlderLifts(lifts: observable, dateSelected: .constant(nil))
            }
            .previewDisplayName("light")
            NavigationStack {
                OlderLifts(lifts: observable, dateSelected: .constant(nil))
            }
            .previewDisplayName("dark")
            .colorScheme(.dark)
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
