//
//  RootCalendarView.swift
//  Heavier
//
//  Created by Eric Schulte on 8/1/21.
//

import Foundation
import SwiftUI
import Combine
import CoreData
import FirebaseAnalytics

struct RootCalendarView: View {
    @State var dateComponents: DateComponents?
    @State var lifts: LiftsObservable
    @State private var daySelected: DateComponents? = nil
    @State private var movementTypeSelected: MovementType? = nil
    
    private let managedObjectContext: NSManagedObjectContext
    
    private static let title = "Calendar"
    
    init(context: NSManagedObjectContext) {
        self.managedObjectContext = context
        _lifts = .init(wrappedValue: LiftsObservable(exercise: nil, context: context))
    }
    
    var body: some View {
        return VStack {
            HStack {
                MovementTypeSelector(movementTypeSelected: $movementTypeSelected)
                Spacer()
            }.padding(.horizontal, Theme.Spacing.edgesDefault)
            
            LiftsCalendarView(
                lifts: $lifts.lifts,
                movementTypeSelected: $movementTypeSelected,
                timestampBounds: Lift.timestampBoundsMonth(managedObjectContext: managedObjectContext)
            ) { day in
                daySelected = day.components
            }
            .analyticsScreen(name: "Calendar")
            .frame(maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: .topLeading)
            .navigationTitle(RootCalendarView.title)
            .navigationDestination(for: $daySelected) { daySelected in
                LiftsOnDateView(daySelected: daySelected, context: managedObjectContext)
            }
        }
    }
}

struct RootCalendarView_Previews: PreviewProvider {
    @State static var text = ""
    static var previews: some View {
        Group {
            RootCalendarView(context: PersistenceController.preview.container.viewContext)
        }
    }
}
