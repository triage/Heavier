//
//  ExerciseView.swift
//  Overload
//
//  Created by Eric Schulte on 9/27/20.
//

import Foundation
import SwiftUI
import CoreData
import Introspect
import UIKit
import Combine
import AlertToast
import ConfettiSwiftUI
import FirebaseAnalytics

struct ExerciseView: View {
    let exercise: Exercise
    
    @State private var confettiCounter: Int = 10
    @State private var liftViewPresented = false
    @State private var calendarButtonIsVisible = false
    @State private var calendarIsFloating = false
    @State private var calendaryUnderlayOpacity: Double = 0.0
    @State private var dateSelected: Date?
    
    @State private var lifts: LiftsObservable
    @State var toastMessage: Lift.Toast?
    @State var showToast = false
    
    // swiftlint:disable:next weak_delegate
    @StateObject private var scrollViewDelegate = UIScrollViewDelegateObservable()
    
    private static let showCalendarButtonAtScrollOffset: CGFloat = 330.0
    private static let animationDuration: TimeInterval = 0.24
    private static let scrollViewFloatingOffset: CGFloat = 86
    private static let calendarShadowRadius: CGFloat = 3.0
    
    init?(exercise: Exercise?, managedObjectContext: NSManagedObjectContext) {
        guard let exercise = exercise else {
            return nil
        }
        self.exercise = exercise
        
        _lifts = .init(
            wrappedValue: LiftsObservable(
                exercise: exercise,
                context: managedObjectContext,
                ascending: false
            )
        )
    }
    
    private func onScroll(value: CGPoint) {
        if calendarIsFloating {
            if scrollViewDelegate.isDragging {
                withAnimation(.easeIn(duration: ExerciseView.animationDuration)) {
                    calendarIsFloating.toggle()
                    calendarButtonIsVisible.toggle()
                }
            } else {
                guard !scrollViewDelegate.isDragging && !scrollViewDelegate.isDecelerating else {
                    return
                }
                withAnimation(.easeIn(duration: ExerciseView.animationDuration)) {
                    calendarIsFloating.toggle()
                    calendaryUnderlayOpacity = 0.0
                    if calendarButtonIsVisible == false {
                        calendarButtonIsVisible.toggle()
                    }
                }
            }
        } else if value.y > ExerciseView.showCalendarButtonAtScrollOffset && !calendarButtonIsVisible {
            // show the calendar button
            withAnimation(.easeOut(duration: ExerciseView.animationDuration)) {
                calendarButtonIsVisible.toggle()
            }
        } else if
            value.y < ExerciseView.showCalendarButtonAtScrollOffset &&
                calendarButtonIsVisible {
            // hide the calendar button
            withAnimation(.easeIn(duration: ExerciseView.animationDuration)) {
                calendarButtonIsVisible.toggle()
            }
        }
    }
    
    private func onTapCalendarButton() {
        withAnimation(.easeInOut(duration: ExerciseView.animationDuration)) {
            calendarIsFloating.toggle()
            calendaryUnderlayOpacity = 1.0
        }
    }
    
    private func onTapUnderlay() {
        withAnimation(.easeInOut(duration: ExerciseView.animationDuration)) {
            calendarIsFloating.toggle()
            calendaryUnderlayOpacity = 0.0
            calendarButtonIsVisible.toggle()
        }
    }
    
    private func onDateChanged(date: Date?) {
        if calendarIsFloating {
            withAnimation(.easeInOut(duration: ExerciseView.animationDuration)) {
                calendarIsFloating.toggle()
                calendaryUnderlayOpacity = 0.0
                calendarButtonIsVisible.toggle()
            }
        }
    }
    
    private var scrollViewContentOffset: CGFloat {
        scrollViewDelegate.offset.y
    }
    
    private var calendarOffset: CGFloat {
        if calendarIsFloating {
            return scrollViewContentOffset + ExerciseView.scrollViewFloatingOffset
        } else {
            return scrollViewContentOffset > LiftsCalendarView.frameHeight ?
                scrollViewContentOffset - LiftsCalendarView.calendarHeight : 0.0
        }
    }
    
    var shadowOpacity: Double {
        calendarIsFloating ? 0.12 : 0.0
    }
    
    @Environment(\.managedObjectContext) var context
    
    enum Confetti {
        static let radius = 400.0
        static let duration = 2.0
    }
    
    func startConfetti() {
        confettiCounter = 300
        withAnimation(.easeOut(duration: Confetti.duration)) {
            confettiCounter = 0
        }
    }
    
    let units = Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
    
    var body: some View {
        return ScrollView {
            ZStack(alignment: .topLeading) {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Today's goal:")
                            .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
                            .padding(.bottom, Theme.Spacing.small)
                        HStack {
                            Text("3")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
                            Text(" sets").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                            Text("4")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
                            Text(" reps").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                            Text("180")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
                            Text(" \(units)").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                            Spacer()
                        }
                    }
                    .padding(Theme.Spacing.medium)
                    .background(Color.red)
                    .cornerRadius(Theme.Spacing.medium)
                }.padding(.horizontal, Theme.Spacing.smallPlus)
                
                if lifts.lifts.count > 0 {
                    OlderLifts(
                        exercise: exercise,
                        dateSelected: $dateSelected,
                        managedObjectContext: context
                    )
                    
                    BlackOverlay(visible: calendarIsFloating)
                        .opacity(calendaryUnderlayOpacity)
                        .offset(x: 0.0, y: scrollViewContentOffset)
                        .onTapGesture {
                            onTapUnderlay()
                        }
                   
                    // If we add .shadow to ExerciseCalendar, touch events don't register
                    // when we change the offset. This view is only intended to add a shadow
                    Group {
                        Spacer()
                    }
                    .frame(
                        width: ExerciseCalendar.screenWidth,
                        height: LiftsCalendarView.frameHeight
                    )
                    .edgesIgnoringSafeArea(.all)
                    .offset(x: 0, y: scrollViewContentOffset)
                    .clipped()
                    .shadow(
                        color: Color.black.opacity(shadowOpacity),
                        radius: ExerciseView.calendarShadowRadius, x: 0.0, y: ExerciseView.calendarShadowRadius
                    )
                    
                    EquatableView(content:
                        ExerciseCalendar(
                            lifts: $lifts.lifts,
                            dateSelected: $dateSelected
                        )
                    )
                    .offset(x: 0, y: calendarOffset + 120)
                    
                } else {
                    Text("No lifts recorded yet")
                        .offset(x: Theme.Spacing.large, y: Theme.Spacing.medium)
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
                        .frame(
                            minWidth: 0,
                            maxWidth: .infinity,
                            minHeight: 0,
                            maxHeight: .infinity,
                            alignment: .topLeading
                        )
                }
            }
        }
        .analyticsScreen(name: "Exercise")
        .introspectScrollView { scrollView in
            scrollView.delegate = scrollViewDelegate
        }
        .onChange(of: dateSelected) { _, newDate in
            onDateChanged(date: newDate)
        }
        .onChange(of: scrollViewDelegate.offset) { _, newValue in
            onScroll(value: newValue)
        }
        .onReceive(lifts) { updateType in
            switch updateType {
            case .inserted(let lift, let didMeetGoal):
                toastMessage = lift.toast(reason: .inserted)
                if didMeetGoal {
                    startConfetti()
                }
            case .updated(let lift):
                toastMessage = lift.toast(reason: .updated)
            }
        }.onChange(of: toastMessage) { _, newLift in
            showToast = toastMessage != nil
        }
        .confettiCannon(
            counter: $confettiCounter,
            num: 50,
            rainHeight: 600,
            openingAngle: .degrees(0),
            closingAngle: .degrees(180),
            radius: Confetti.radius
        )
        .toast(
            isPresenting: $showToast,
            duration: 4,
            tapToDismiss: true,
            alert: {
                AlertToast(
                    displayMode: .hud,
                    type: .regular,
                    title: toastMessage?.title ?? "",
                    subTitle: toastMessage?.subtitle ?? ""
                )
            },
            onTap: {},
            completion: { toastMessage = nil }
        ).overlay(
            CalendarButton {
                calendarButtonIsVisible.toggle()
                onTapCalendarButton()
            }
            .opacity(calendarButtonIsVisible ? 1.0 : 0.0)
            .offset(x: -Theme.Spacing.large, y: calendarButtonIsVisible ? 30 : -50), alignment: .topTrailing)
        
        .navigationTitle(exercise.name!)
        .toolbar(
            content: {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        liftViewPresented = true
                    }, label: {
                        Image(systemName: "plus")
                            .font(.system(size: Theme.Font.Size.large))
                    })
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    // This is stupid. If I don't put this here, after
                    // saving a new item to the context, the back button
                    // disappears. Possible Apple bug.
                    Text("")
                }
            }
        ).sheet(isPresented: $liftViewPresented) {
            LiftView(exercise: exercise, lift: lifts.lifts.first, presented: $liftViewPresented)
        }
    }
}

struct ExerciseView_Previews: PreviewProvider {
    
    static var previews: some View {
        Settings.shared.units = .metric
        
        let exercise = Exercise(context: PersistenceController.preview.container.viewContext)
        exercise.name = "Romanian Deadlift"
        exercise.id = UUID()
        var lifts = [Lift]()
        let secondsPerDay: TimeInterval = 60 * 60 * 24
        for _ in [Date(), Date().addingTimeInterval(secondsPerDay), Date().addingTimeInterval(secondsPerDay * 60)] {
            for index in 0...100 {
                let lift = Lift(context: PersistenceController.preview.container.viewContext)
                lift.reps = 10
                lift.sets = 1
                lift.notes = "Light weight, baby!"
                lift.weight = 20
                lift.id = UUID()
                lift.timestamp = Date().addingTimeInterval(TimeInterval(60 * 60 * 24 * index))
                lifts.append(lift)
            }
        }
        exercise.lifts = NSOrderedSet(array: lifts)
        
        let exerciseNoLifts = Exercise(context: PersistenceController.preview.container.viewContext)
        exerciseNoLifts.name = "Romanian Deadlift"
        exerciseNoLifts.id = UUID()
        
        let exerciseBodyweight = Exercise(context: PersistenceController.preview.container.viewContext)
        exerciseBodyweight.name = "Romanian Deadlift"
        exerciseBodyweight.id = UUID()
        
        lifts.removeAll()
        for index in 0...30 {
            let lift = Lift(context: PersistenceController.preview.container.viewContext)
            lift.reps = 10 + Int16(index)
            lift.sets = 2
            lift.weight = 0
            lift.id = UUID()
            lift.timestamp = Date().addingTimeInterval(60 * 60 * 12)
            lifts.append(lift)
        }
        exerciseBodyweight.lifts = NSOrderedSet(array: lifts)
        
        return Group {
            NavigationView {
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
            NavigationView {
                ExerciseView(
                    exercise: exerciseNoLifts,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
            NavigationView {
                ExerciseView(
                    exercise: exerciseBodyweight,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
