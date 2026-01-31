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
    let recommendedLift: RecommendedLiftResponse?

    @State private var confettiCounter: Int = 10
    @State private var liftViewPresented = false
    @State private var calendarButtonIsVisible = false
    @State private var calendarIsFloating = false
    @State private var calendaryUnderlayOpacity: Double = 0.0
    @State private var dateSelected: Date?
    @State private var recommendedLiftHeight: CGFloat = 0.0

    @State private var lifts: LiftsObservable
    @State var toastMessage: Lift.Toast?
    @State var showToast = false
    @State private var recommendedLiftService: RecommendedLiftService
    
    // swiftlint:disable:next weak_delegate
    @StateObject private var scrollViewDelegate = UIScrollViewDelegateObservable()
    
    private static let showCalendarButtonAtScrollOffset: CGFloat = 330.0
    private static let animationDuration: TimeInterval = 0.24
    private static let scrollViewFloatingOffset: CGFloat = 86
    private static let calendarShadowRadius: CGFloat = 3.0
    
    init?(exercise: Exercise?, managedObjectContext: NSManagedObjectContext, recommendedLift: RecommendedLiftResponse? = nil) {
        guard let exercise = exercise else {
            return nil
        }
        self.exercise = exercise
        self.recommendedLift = recommendedLift

        _lifts = .init(
            wrappedValue: LiftsObservable(
                exercise: exercise,
                context: managedObjectContext,
                ascending: false
            )
        )

        _recommendedLiftService = .init(
            wrappedValue: RecommendedLiftService(
                exercise: exercise,
                recommendedLift: recommendedLift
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

    var recommendationToolbarItem: AnyView? {
        switch recommendedLiftService.state {
        case .loading:
            return AnyView(
                ProgressView()
                    .progressViewStyle(.circular)
            )
        default:
            return nil
        }
    }
    
    var body: some View {
        return ScrollView {
            ZStack(alignment: .topLeading) {
                
                if lifts.lifts.count > 0 {

                    RecommendedLift(
                        exercise: exercise,
                        service: recommendedLiftService
                    )
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear {
                                    recommendedLiftHeight = geo.size.height
                                }
                                .onChange(of: geo.size.height) { _, newHeight in
                                    recommendedLiftHeight = newHeight
                                }
                        }
                    )

                    OlderLifts(
                        exercise: exercise,
                        dateSelected: $dateSelected,
                        managedObjectContext: context
                    )
                    .offset(x: 0, y: recommendedLiftHeight)
                    .padding(.bottom, recommendedLiftHeight)
                    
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
                        height: LiftsCalendarView.frameHeight + recommendedLiftHeight
                    )
                    .edgesIgnoringSafeArea(.all)
                    .offset(x: 0, y: scrollViewContentOffset + recommendedLiftHeight)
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
                    .offset(x: 0, y: calendarOffset + recommendedLiftHeight)
                    
                } else {
                    Text("No lifts recorded yet")
                        .offset(x: Theme.Spacing.large, y: Theme.Spacing.medium)
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .frame(
                            minWidth: 0,
                            maxWidth: .infinity,
                            minHeight: 0,
                            maxHeight: .infinity,
                            alignment: .topLeading
                        )
                        .padding(.trailing, Theme.Spacing.edgesDefault)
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
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if let recommendationItem = recommendationToolbarItem {
                        recommendationItem
                    }
                    Button(action: {
                        liftViewPresented = true
                    }, label: {
                        Image(systemName: "plus")
                            .font(.system(size: Theme.Font.Size.large))
                    })
                }
//                ToolbarItem(placement: .navigationBarLeading) {
//                    // This is stupid. If I don't put this here, after
//                    // saving a new item to the context, the back button
//                    // disappears. Possible Apple bug.
//                    Text("")
//                }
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
                    managedObjectContext: PersistenceController.preview.container.viewContext,
                    recommendedLift: RecommendedLiftResponse(weight: 135, reps: 10, sets: 3, change: "foobar", reason: "Failed attempt at 3 sets of 10 -> Repeat")
                )
            }
            NavigationView {
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
            .colorScheme(.dark)
            .previewDisplayName("dark")
            
            NavigationView {
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
            .previewDisplayName("light")

            NavigationView {
                ExerciseView(
                    exercise: exerciseNoLifts,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }.previewDisplayName("No Lifts")
            NavigationView {
                ExerciseView(
                    exercise: exerciseBodyweight,
                    managedObjectContext: PersistenceController.preview.container.viewContext
                )
            }
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}

