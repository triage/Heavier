//
//  ListView.swift
//  Overload
//
//  Created by Eric Schulte on 10/27/20.
//

import Foundation
import SwiftUI
import FirebaseCore
import FirebaseAnalytics
#if !APPCLIP
import TipKit
#endif

struct ListView: View {

    @State var exerciseSelected: Exercise?
    
    @StateObject var observer = ListViewObservable()
    
    var settings = Settings.shared
    @Environment(\.managedObjectContext) var context
    
    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        return formatter
    }()
    
    private struct LiftShortDescription: View {
        let group: [Lift]
        let settings: Settings
        var body: some View {
            VStack(alignment: .leading) {
                if let shortDescription = group.shortDescription(units: settings.units) {
                    Text(shortDescription)
                }
                if let timestamp = group.first?.timestamp {
                    Text(ListView.timestampFormatter.string(from: timestamp))
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                        .padding([.top], 2.0)
                }
            }
        }
    }
    
    private func cell(name: String) -> some View {
        Button {
            PersistenceController.scrapContext.reset()
            exerciseSelected = Exercise(
                name: name,
                relevance: Exercise.Relevance.maximum,
                movementType: nil,
                context: PersistenceController.scrapContext
            )
        } label: {
            HStack {
                Text(name)
                    .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                Spacer()
                Image(systemName: "plus.circle")
                    .font(.system(size: Theme.Font.Size.large))
            }
            .padding(.vertical, Theme.Spacing.medium)
        }
    }
    
    func delete(at offsets: IndexSet) {
        guard let offset = offsets.first,
              let exerciseToDelete = observer.rows[offset] as? Exercise else {
            return
        }
        let objectId = exerciseToDelete.objectID
        PersistenceController.shared.container.performBackgroundTask { context in
            let exerciseToDelete = context.object(with: objectId)
            context.delete(exerciseToDelete)
            do {
                try context.save()
            } catch {
                /* noop */
            }
        }
    }
    
    var body: some View {
        VStack {
            List {
                ForEach(observer.rows, id: \.hashValue) { row in
                    if let exercise = row as? Exercise {
                        ExerciseCell(
                            exerciseSelected: $exerciseSelected,
                            exercise: exercise
                        ).id(exercise.listViewIdentifier)
                    } else if let name = row as? String {
                        cell(name: name)
                            .id(name)
                    } else {
                        EmptyView()
                    }
                }
                .onDelete(perform: delete)
            }
            .listStyle(PlainListStyle())
            .navigationDestination(for: Exercise.self) { exercise in
                ExerciseView(exercise: exercise, managedObjectContext: PersistenceController.shared.container.viewContext)
            }
        }
        .safeAreaInset(edge: .bottom) {
#if !APPCLIP
            VStack(spacing: Theme.Spacing.medium) {
                TappableTipView(tip: ExerciseLookupSiriTip())
            }
            .padding(.horizontal, Theme.Spacing.edgesDefault)
#endif
        }
        .searchable(
            text: $observer.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: nil
        ).analyticsScreen(name: "List")
        .sheet(item: $exerciseSelected) { exercise in
            LiftView(
                exercise: exercise,
                lift: nil,
                presented: Binding(
                    get: { self.exerciseSelected != nil },
                    set: { newValue in
                        if !newValue {
                            self.exerciseSelected = nil
                        }
                    }
                )
            )
        }
    }
}

private extension Exercise {
    var listViewIdentifier: String {
        if let name = name, let timestamp = timestamp {
            return "\(name) - \(timestamp.timeIntervalSince1970)"
        }
        return ""
    }
}

struct ExerciseCell: View {
    @Binding var exerciseSelected: Exercise?

    @ObservedObject var exercise: Exercise
    var settings = Settings.shared
    
    @Environment(\.managedObjectContext) var context
    
    private struct LiftShortDescription: View {
        let lifts: [Lift]
        let settings: Settings
        var body: some View {
            VStack(alignment: .leading) {
                if let shortDescription = lifts.shortDescription(units: settings.units) {
                    Text(shortDescription)
                }
                if let timestamp = lifts.first?.timestamp {
                    Text(ListView.timestampFormatter.string(from: timestamp))
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                        .padding([.top], 2.0)
                }
            }
        }
    }
    
    var body: some View {
        NavigationLink(value: exercise) {
            HStack(alignment: .top, spacing: nil, content: {
                VStack(alignment: .leading) {
                    Text(exercise.name ?? "")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                    if let lastGroup = exercise.lastGroup(context: context) {
                        LiftShortDescription(lifts: lastGroup, settings: settings)
                    }
                }
                Spacer()
            })
            .padding(.vertical, Theme.Spacing.medium)
        }
        .buttonStyle(.plain)
    }
}

struct ContentView_Previews: PreviewProvider {
    @State static var text = ""
    static var previews: some View {
        Group {
            ListView()
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
