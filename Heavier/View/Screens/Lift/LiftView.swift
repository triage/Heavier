//
//  LiftView.swift
//  Overload
//
//  Created by Eric Schulte on 10/28/20.
//

import Foundation
import SwiftUI
import CoreData
import FirebaseAnalytics
import FirebaseCore
import FirebaseFunctions
#if !APPCLIP
import TipKit
import Speech
import AVFoundation
#endif

struct DateButton: View {
    @Binding var date: Date
    
    private let datePickerPaddingLeading: CGFloat = 10.0
    
    struct ViewModel {
        static var dateFormatter: DateFormatter {
            let dateFormatter = DateFormatter()
            dateFormatter.dateStyle = .short
            return dateFormatter
        }
        
        let date: Date
        var dateText: String {
            if Calendar.current.isDateInToday(date) {
                return String(localized: "Today")
            }
            return ViewModel.dateFormatter.string(from: date)
        }
    }
    
    var body: some View {
        LiftButton(
            text: ViewModel(date: date).dateText,
            imageName: "calendar",
            selected: !Calendar.current.isDateInToday(date),
            imageNameTrailing: nil
        )
    }
}

struct LiftView: View {
    let exercise: Exercise
    let lift: Lift?
    private let mode: Mode
    
    enum SheetType: Identifiable {
        case calendar
        case notes

        // swiftlint:disable:next identifier_name
        var id: Int {
            hashValue
        }
    }


    @State var reps: Float
    @State var sets: Float
    @State var weight: Float
    @State var notes: String = ""
    @State var sheetType: SheetType?
#if !APPCLIP
    @State private var showingSpeechTranscription = false
    @State private var speechPermissionDenied = false
    @Environment(\.scenePhase) private var scenePhase
#endif
    
    @Binding var presented: Bool
    
    @Environment(\.managedObjectContext) var context
    @Bindable var dateObserved = ObservableValue(value: Date())
    
    enum Mode {
        case creating
        case editing
    }
    
    init(exercise: Exercise, lift: Lift?, presented: Binding<Bool>, mode: Mode = .creating) {
        self.exercise = exercise
        self.lift = lift
        self.mode = mode
        self._presented = presented

        _notes = .init(initialValue: lift?.notes ?? "")
        _sets = .init(initialValue: Float(lift?.sets ?? 3))
        _reps = .init(initialValue: Float(lift?.reps ?? 10))
        _weight = .init(initialValue: Float(lift?.weightLocalized.weight ?? Settings.shared.units.defaultWeight))
        if mode == .editing, let timestamp = lift?.timestamp {
            dateObserved.value = timestamp
        }
    }
    
    var volume: Float {
        Float(Float(reps) * Float(sets) * weight)
    }
    
    var volumeText: String {
        "= \(Lift.weightsFormatter.string(from: NSNumber(value: volume))!) \(Settings.shared.units.label)"
    }
    
    func save() {
        func updateFromState(lift: Lift) {
            lift.reps = Int16(reps)
            lift.sets = Int16(sets)
            lift.weight = Float(Lift.normalize(weight: weight))
            lift.notes = notes
            lift.timestamp = dateObserved.value
            lift.exercise?.timestamp = Date()
        }
        
        if mode == .creating {
            let lift = Lift(context: exercise.managedObjectContext!)
            lift.id = UUID()
            lift.exercise = exercise
            updateFromState(lift: lift)
            lift.notes = nil
        } else if let lift = lift {
            updateFromState(lift: lift)
        }
        
        do {
            try exercise.managedObjectContext!.save()
            PersistenceController.shared.container.viewContext.performAndWait {
                do {
                    try PersistenceController.shared.container.viewContext.save()
                } catch {
                    print("Error saving viewContext: \(error)")
                }
            }
#if canImport(FirebaseFunctions)
            Task {
                do {
                    let _ = try await Functions.functions().httpsCallable("exercise_add_name").call(["query": exercise.name!])
                } catch {
                    /* noop */
                }
                
                // Backfill movement type if necessary
                if exercise.movementType == nil {
                    await ExerciseDataBackfillActor.shared.backfillMovementTypeIfNecessary(
                        ExerciseSendable(exercise: exercise)
                    )
                }
            }
            #endif
            
            exercise.invalidateLiftCaches()

            let hapticFeedback = UIImpactFeedbackGenerator(style: .medium)
            hapticFeedback.impactOccurred()

            presented.toggle()


            // Schedule workout summary notification for 1 hour from now
            // This cancels any existing notification and reschedules
            NotificationManager.shared.scheduleWorkoutSummaryNotification()

            if mode == .creating {
                learnFromSiriRetries()
            }

            UserFeatureMessaging.shared.userDidInteract()
            HeavierAnalytics.sendEvent("Lift", properties: ["action": "recorded", "source": "UI"])
            Task {
#if !APPCLIP
                await RecordLiftSiriTip.liftRecorded.donate()
                #endif
            }
        } catch (_) {
            print("error saving")
        }
    }

    /// A new lift was just recorded by hand. If Siri failed to record it moments ago, ask the
    /// cloud whether those attempts were Siri mishearing this exercise, so a later Siri run
    /// gets it right (`SiriExerciseCorrectionService.recordManualLift`).
    private func learnFromSiriRetries() {
#if !APPCLIP
        guard let exerciseName = exercise.name else { return }
        let corrections = SiriExerciseCorrectionService(context: PersistenceController.shared.container.viewContext)
        if corrections.recordManualLift(exerciseName: exerciseName, liftDate: dateObserved.value) != nil {
            Task { await corrections.sendPendingChecks() }
        }
#endif
    }

#if !APPCLIP
    func saveLifts(_ transcribedLifts: [TranscribedLift]) {
        for transcribedLift in transcribedLifts {
            let lift = Lift(context: exercise.managedObjectContext!)
            lift.id = UUID()
            lift.exercise = exercise
            lift.reps = Int16(transcribedLift.reps)
            lift.sets = Int16(transcribedLift.sets)
            lift.weight = Float(Lift.normalize(weight: transcribedLift.weight))
            lift.timestamp = dateObserved.value
            lift.notes = nil
        }
        exercise.timestamp = Date()

        do {
            try exercise.managedObjectContext!.save()
            PersistenceController.shared.container.viewContext.performAndWait {
                do {
                    try PersistenceController.shared.container.viewContext.save()
                } catch {
                    print("Error saving viewContext: \(error)")
                }
            }
#if canImport(FirebaseFunctions)
            Task {
                do {
                    let _ = try await Functions.functions().httpsCallable("exercise_add_name").call(["query": exercise.name!])
                } catch { /* noop */ }

                if exercise.movementType == nil {
                    await ExerciseDataBackfillActor.shared.backfillMovementTypeIfNecessary(
                        ExerciseSendable(exercise: exercise)
                    )
                }
            }
#endif

            exercise.invalidateLiftCaches()

            let hapticFeedback = UIImpactFeedbackGenerator(style: .medium)
            hapticFeedback.impactOccurred()

            presented.toggle()

            NotificationManager.shared.scheduleWorkoutSummaryNotification()
            learnFromSiriRetries()
            UserFeatureMessaging.shared.userDidInteract()
            HeavierAnalytics.sendEvent("Lift", properties: ["action": "recorded", "source": "speech"])
            Task {
                await RecordLiftSiriTip.liftRecorded.donate()
            }
        } catch {
            print("error saving lifts from speech transcription")
        }
    }
#endif

    var body: some View {
        NavigationStack {
            ZStack {
                VStack(alignment: .leading, spacing: Theme.Spacing.large) {
                    ScrollView {
#if !APPCLIP
                        TappableTipView(tip: RecordLiftSiriTip())
                            .padding(.bottom, Theme.Spacing.medium)
#endif
                        MostRecentLift(lift: lift)
                        VStack(alignment: .leading, spacing: Theme.Spacing.large) {
                            HStack {
                                Button(action: {
                                    sheetType = .calendar
                                }, label: {
                                    DateButton(date: $dateObserved.value)
                                })

                                Button(action: {
                                    sheetType = .notes
                                }, label: {
                                    LiftButton(
                                        text: String(localized: "Notes", comment: "Notes"),
                                        imageName: "note.text",
                                        selected: notes.count > 0,
                                        imageNameTrailing: notes.count > 0 ? "checkmark.circle.fill" : nil
                                    )
                                })
                            }.zIndex(1)

                            LiftPicker(
                                label: "sets",
                                range: 1...20,
                                interval: 1,
                                value: $sets,
                                initialValue: Float(lift?.sets ?? 1)
                            ).zIndex(0)

                            LiftPicker(
                                label: "reps",
                                range: 1...50,
                                interval: 1,
                                value: $reps,
                                initialValue: Float(lift?.reps ?? 1)
                            ).zIndex(0)

                            LiftPicker(
                                label: Settings.shared.units.label,
                                range: 0...Settings.shared.units.maxWeight,
                                interval: Settings.shared.units.interval,
                                value: $weight,
                                initialValue: Float(lift?.weightLocalized.weight ?? 1),
                                allowCustomInput: true
                            ).zIndex(0)

                            HStack(alignment: .lastTextBaseline, spacing: Theme.Spacing.medium) {
                                Text(volumeText)
                                    .sfCompactDisplay(.medium, size: Theme.Font.Size.giga)
                                    .minimumScaleFactor(0.4)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Button(action: {
                        save()
                    }, label: {
                        Text("Save", comment: "Save")
                            .padding(Theme.Spacing.medium)
                            .frame(maxWidth: .infinity)
                            .foregroundColor(Color.white)
                            .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                    }).background(Color.blue)
                    .cornerRadius(Theme.Spacing.medium * 2.0)
                    .padding([.top], Theme.Spacing.large)

                    Spacer()
                }
                .padding([.top, .leading, .trailing], Theme.Spacing.large)
#if !APPCLIP
                .allowsHitTesting(!showingSpeechTranscription)
#endif
#if !APPCLIP
                if showingSpeechTranscription {
                    Rectangle()
                        .fill(.thinMaterial)
                        .ignoresSafeArea()
                        .zIndex(9)
                        .transition(.opacity)
                    SpeechTranscriptionView(
                        onConfirm: { lifts in saveLifts(lifts) },
                        onDismiss: { showingSpeechTranscription = false }
                    )
                    .zIndex(10)
                    .transition(.opacity)
                }
#endif
            }
#if !APPCLIP
            .animation(.easeInOut(duration: 0.2), value: showingSpeechTranscription)
#endif
            .navigationTitle(exercise.name!)
#if !APPCLIP
            .toolbar {
                if !showingSpeechTranscription && !speechPermissionDenied {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: { showingSpeechTranscription = true }) {
                            Image(systemName: "mic.fill")
                        }
                    }
                }
            }
            .task { speechPermissionDenied = Self.isSpeechPermissionDenied }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { speechPermissionDenied = Self.isSpeechPermissionDenied }
            }
#endif
            .sheet(item: $sheetType) { sheetType in
                switch sheetType {
                case .calendar:
                    NavigationView {
                        VStack {
                            DatePicker("", selection: $dateObserved.value, displayedComponents: [.date])
                                .labelsHidden()
                                .datePickerStyle(GraphicalDatePickerStyle())
                                .padding(Theme.Spacing.medium)
                            Spacer()
                        }.navigationTitle(String(localized: "Select Date", comment: "Select Date"))
                    }
                case .notes:
                    NotesView(notes: $notes) {
                        self.sheetType = nil
                    }
                }
            }
        }
        .onChange(of: dateObserved.value) { _, _ in
            if sheetType == .calendar {
                sheetType = nil
            }
        }
        .analyticsScreen(name: "Lift")
    }

#if !APPCLIP
    private static var isSpeechPermissionDenied: Bool {
        let speech = SFSpeechRecognizer.authorizationStatus()
        let mic = AVAudioApplication.shared.recordPermission
        return speech == .denied || speech == .restricted || mic == .denied
    }
#endif
}

struct LiftView_ContentPreviews: PreviewProvider {
    @State static var presented = true
    
    static var previews: some View {
        
        func makeExercise() -> Exercise {
            let exercise = Exercise(context: PersistenceController.preview.container.viewContext)
            exercise.name = "Romanian Deadlift"
            exercise.id = UUID()
            return exercise
        }
        
        let (exercise1, exercise2) = (makeExercise(), makeExercise())
        
        func makeLift() -> Lift {
            let lift = Lift(context: PersistenceController.preview.container.viewContext)
            lift.reps = 10
            lift.sets = 3
            lift.weight = 135
            lift.id = UUID()
            lift.timestamp = Date()
            return lift
        }
        
        let lift = makeLift()
        exercise1.lifts = NSOrderedSet(object: makeLift())
        
        let lift2 = makeLift()
        lift2.notes = "Hello World"
        exercise1.lifts = NSOrderedSet(object: lift2)
        
        return Group {
            LiftView(exercise: exercise1, lift: lift, presented: $presented)
                .previewDisplayName("Light")
            LiftView(exercise: exercise1, lift: lift, presented: $presented).colorScheme(.dark)
                .previewDisplayName("Dark")
            LiftView(exercise: exercise1, lift: lift2, presented: $presented)
            LiftView(exercise: exercise2, lift: lift2, presented: $presented, mode: .editing)
                    .environment(\.colorScheme, ColorScheme.dark)
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
