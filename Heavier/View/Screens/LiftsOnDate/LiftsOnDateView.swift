//
//  LiftsOnDate.swift
//  Overload
//
//  Created by Eric Schulte on 11/28/20.
//

import Foundation
import SwiftUI
import CoreData

struct LiftsOnDateView: View {
    
    @State var lifts: LiftsObservable
    private let daySelected: DateComponents
    @State private var showWorkoutSummary = false
    @Environment(\.managedObjectContext) private var context
    
    init?(daySelected: DateComponents?, context: NSManagedObjectContext) {
        guard var daySelected = daySelected else {
            return nil
        }
        daySelected.calendar = Calendar.autoupdatingCurrent
        self.daySelected = daySelected
        _lifts = .init(wrappedValue: LiftsObservable(dateComponents: daySelected, context: context))
    }
    
    private static var dateFormatter: DateFormatter {
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .long
        return dateFormatter
    }
    
    struct Row: View {
        let section: LiftsSection
        
        func volume(lifts: [Lift]) -> String? {
            if lifts.isBodyweight {
                return "\(lifts.reps) reps"
            }
            let volume = Lift.localize(weight: lifts.volume)
            guard
                let formatted = Lift.weightsFormatter.string(from: NSNumber(value: volume)) else {
                    return nil
            }
            return "= \(formatted) \(Settings.shared.units.label)"
        }
        
        @Environment(\.managedObjectContext) var context

        var body: some View {
            NavigationLink(
                destination: ExerciseView(exercise: section.exercise, managedObjectContext: context),
                label: {
                    VStack(alignment: .leading) {
                        Text(section.exercise.name!)
                            .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                            .padding([.bottom, .top], Theme.Spacing.medium)
                        
                        if let lifts = section.lifts, let groups = section.groups {
                            GroupedLiftsOnDay(groups: groups)

                            if let volume = volume(lifts: lifts) {
                                Text(volume)
                                    .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
                                    .padding([.top, .bottom], Theme.Spacing.medium)
                            }
                        }
                    }
                }
            )
        }
    }
    
    var navigationTitle: String? {
        guard let date = daySelected.date else {
            return nil
        }
        return LiftsOnDateView.dateFormatter.string(from: date)
    }
    
    /// Recomputed in `body` so it stays in step with the rows below. Editing a lift in place
    /// refreshes neither until the day is reopened (the same on `main`).
    private var summary: DaySummary? {
        guard let date = daySelected.date else {
            return nil
        }
        return DaySummaryService(context: context).summary(for: lifts.lifts, on: date)
    }
    
    var body: some View {
        VStack {
            List {
                if let summary {
                    DaySummaryCard(summary: summary)
                        .listRowSeparator(.hidden)
                }
                ForEach(lifts.sections, id: \.id) { section in
                    Row(section: section)
                }
            }
            .listRowInsets(EdgeInsets())
            .listStyle(.plain)
        }
        .navigationTitle(navigationTitle ?? "")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: {
                    showWorkoutSummary = true
                }) {
                    Image(systemName: "sparkles")
                }
            }
        }
        .sheet(isPresented: $showWorkoutSummary) {
            WorkoutSummaryView(date: daySelected.date)
        }
    }
}

struct LiftsOnDate_Previews: PreviewProvider {
    
    static var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: Date())
    
    let lifts = Exercise.Preview.preview.lifts!.array as! [Lift]
    
    static var previews: some View {
        Group {
            LiftsOnDateView(
                daySelected: LiftsOnDate_Previews.components,
                context: PersistenceController.preview.container.viewContext
            )
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
