//
//  HeavierAppIntent.swift
//  HeavierAppIntent
//
//  Created by Eric Schulte on 11/17/24.
//

import AppIntents
import CoreLocation
import CoreData

struct RecordLiftIntent: AppIntent {
    static var title: LocalizedStringResource = "Record a lift"
    
    @Parameter(title: LocalizedStringResource("Exercise"), description: LocalizedStringResource("Exercise name, reps, sets and weight"), requestValueDialog: IntentDialog(LocalizedStringResource("What did you lift?")))
    var message: AttributedString
    
    @Parameter(default: [])
    var mediaItems: [IntentFile]
    
    @Parameter(default: Date())
    var entryDate: Date?
    
    @Parameter
    var location: CLPlacemark?

    @Parameter(title: LocalizedStringResource("Name"), description: LocalizedStringResource("Exercise name"))
    var name: String?
    
    @Parameter(title: LocalizedStringResource("Sets"), description: LocalizedStringResource("The number of sets"))
    var sets: Int?
    
    @Parameter(title: LocalizedStringResource("Reps"), description: LocalizedStringResource("The number of reps"))
    var reps: Int?
    
    @Parameter(title: LocalizedStringResource("Weight"), description: LocalizedStringResource("The amount of weight lifted"))
    var weight: Double?
    
    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$message) \(\.$sets) sets of \(\.$reps) reps at \(\.$weight)")
    }
    
    var units: String {
        Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")
    }
    
    struct ParamsResolved: Codable {
        let reps: Int?
        let sets: Int?
        let weight: Double?
        let name: String?
        let name_original: String?
        let nameSource: String?
        let isBodyweight: Bool?
        let inputUnclear: Bool?
    }
    
    func confirmationDialog(exercise: Exercise, units: String, reps: Int? = nil, sets: Int? = nil, weight: Double? = nil) -> String? {
        guard let name = exercise.name,
              let reps = reps,
              let sets = sets,
              let weight = weight
        else {
            return nil
        }
        if weight == 0 {
            return String(localized: "Confirm \(name) \(Lift.setsDescription(sets)) of \(reps).")
        }
        guard let weightFormatted = NumberFormatter.Heavier.weightFormatter.string(from: weight as NSNumber) else {
            return nil
        }
        return String(localized: "Confirm \(name) \(Lift.setsDescription(sets)) of \(reps) at \(weightFormatted) \(units).")
    }
    
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LiftEntity?> & ProvidesDialog {
        self.reps = nil
        self.sets = nil
        self.weight = nil
        self.name = nil
        let context = PersistenceController.shared.container.viewContext
        var exercise: Exercise!
        var resolvedAsBodyweight = false
        var nameOriginal: String? = nil
        var nameSource: String? = nil
        HeavierAnalytics.sendEvent("Siri", properties: ["action": "invoke", "message": message])
        do {
            // try with chatgpt. If chatgpt fails for any reason, continue normally.
            if let parsed = await RecordLiftIntent.resolveParamsFromInput(String(message.characters), context: context) {
                // If the voice input was too garbled to understand, re-prompt the user
                if parsed.inputUnclear == true {
                    self.message = try await $message.requestValue(.init(stringLiteral: String(localized: "I didn't quite catch that. Could you try again?")))
                    // Re-parse with the new input
                    if let reparsed = await RecordLiftIntent.resolveParamsFromInput(String(message.characters), context: context),
                       reparsed.inputUnclear != true {
                        self.reps = reparsed.reps
                        self.sets = reparsed.sets ?? 1
                        self.name = reparsed.name
                        self.weight = reparsed.weight
                        resolvedAsBodyweight = reparsed.isBodyweight ?? false
                        nameOriginal = reparsed.name_original
                        nameSource = reparsed.nameSource
                    }
                } else {
                    self.reps = parsed.reps
                    self.sets = parsed.sets ?? 1
                    self.name = parsed.name
                    self.weight = parsed.weight
                    resolvedAsBodyweight = parsed.isBodyweight ?? false
                    nameOriginal = parsed.name_original
                    nameSource = parsed.nameSource
                }

                let mostRecentLift = Lift.CoreData.mostRecent(context: context)

                if let name = self.name {
                    exercise = try await RecordLiftIntent.resolveExercise(
                        name: name,
                        nameOriginal: nameOriginal,
                        nameSource: nameSource,
                        fuzzyMatchName: true,
                        context: context,
                        resolve: $message
                    )
                } else if let mostRecentExercise = mostRecentLift?.exercise {
                    /*
                     chatgpt couldn't find an exercise (or the user didn't specify one,
                     ie: "5 reps at 500 pounds" ... but there was a lift with an exercise
                     super recently (5 minutes). xise, and fill it in for the users
                     */
                    exercise = mostRecentExercise
                }

                // they can forget their weight, too
                if weight == nil, !resolvedAsBodyweight, let lastWeight = mostRecentLift?.weight {
                    self.weight = Double(lastWeight)
                }
            }
        } catch (let error) {
            if error as? RecordLiftIntentError == RecordLiftIntentError.willNotCreate {
                HeavierAnalytics.sendEvent("Siri", properties: ["action": "complete", "created": false, "reason": "Will not create"])
                throw error
            }
        }

        if let exercise = exercise {
            name = exercise.name
        } else {
            let fallbackName = name ?? String(message.characters)
            exercise = try await RecordLiftIntent.resolveExercise(
                name: fallbackName,
                nameOriginal: nameOriginal ?? fallbackName,
                nameSource: nameSource,
                fuzzyMatchName: true,
                context: context,
                resolve: $message
            )
            if let name = exercise?.name {
                self.name = name
            }
        }

        if reps == nil {
            self.reps = try await $reps.requestValue(.init(stringLiteral: String(localized: "How many reps?")))
        }

        if sets == nil {
            self.sets = try await $sets.requestValue(.init(stringLiteral: String(localized: "How many sets?")))
        }

        if weight == nil {
            if resolvedAsBodyweight {
                self.weight = 0
            } else {
                self.weight = try await $weight.requestValue(.init(stringLiteral: String(localized: "How much weight?")))
            }
        }
        
        guard let sets = sets,
              let reps = reps,
              let weight = weight,
              let name = name,
              let confirmationDialog = confirmationDialog(
                exercise: exercise,
                units: units,
                reps: reps,
                sets: sets,
                weight: weight
              ) else {
            throw AppIntentError.Unrecoverable.unknown
        }
        
        let confirm = try await $name.requestConfirmation(for: name, dialog: IntentDialog(stringLiteral: confirmationDialog))
        HeavierAnalytics.sendEvent("Siri", properties: ["action": "confirm", "name": exercise?.name ?? ""])
        
        if !confirm {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "complete", "created": false, "name": exercise?.name ?? "", "reason": "Not confirm"])
            throw RecordLiftIntentError.willNotCreate
        }

        var recommended: RecommendedLiftResponse? = nil
        
        do {
            recommended = try await RecommendedLiftService(exercise: exercise, recommendedLift: nil).fetchRecommendation()
        } catch {
            /* noop */
        }

        let lift = Lift(context: context)
        lift.id = UUID()
        lift.timestamp = Date()
        lift.reps = Int16(reps)
        lift.sets = Int16(sets)
        lift.weight = Lift.normalize(weight: Float(weight))
        lift.exercise = exercise
        try context.save() // Save changes on the background context

        // Schedule workout summary notification for 1 hour from now
        NotificationManager.shared.scheduleWorkoutSummaryNotification()

        // Ask the server whether this lift met today's goal. Runs after the save
        // so a slow or failed call can never lose the lift; the new lift is sent
        // as the pending one and excluded from today's earlier lifts. Skipped when
        // there's no previous day, since the response doesn't mention the goal
        // then. A nil result falls back to the on-device check.
        var goalEvaluation: GoalEvaluation? = nil
        if let recommended = recommended, exercise.liftsOnPreviousDay() != nil {
            goalEvaluation = await GoalEvaluationService().evaluate(
                goal: recommended,
                todayLifts: (exercise.liftsToday() ?? []).filter { $0 != lift },
                pendingLift: .init(weight: weight, reps: reps, sets: sets)
            )
        }

        if let entity = LiftEntity(
            lift: lift,
            context: .record,
            recommended: recommended,
            goalEvaluation: goalEvaluation
        ) {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "complete", "created": true, "name": exercise?.name ?? ""])
            HeavierAnalytics.sendEvent("Lift", properties: ["action": "recorded", "source": "Siri"])
            return .result(value: entity, dialog: IntentDialog(entity.displayRepresentation.title))
        } else {
            throw AppIntentError.Unrecoverable.unknown
        }
    }

    static let openAppWhenRun: Bool = false
}

struct LiftShortcuts: AppShortcutsProvider {
    // IMPORTANT: AppShortcutPhrase values must be inline string literals.
    // The system extracts phrases at build time via static analysis and
    // cannot resolve references to properties in other types.
    static var appShortcuts: [AppShortcut] {
        return [
            AppShortcut(
                intent: RecordLiftIntent(),
                phrases: [
                    "Record in \(.applicationName)",
                ],
                shortTitle: LocalizedStringResource("Record a lift"),
                systemImageName: "scalemass.fill"
            ),
            AppShortcut(
                intent: ExerciseLookupIntent(),
                phrases: [
                    "Lookup in \(.applicationName)",
                    "What should I lift in \(.applicationName)",
                ],
                shortTitle: LocalizedStringResource("Lookup exercise"),
                systemImageName: "magnifyingglass"
            ),
            AppShortcut(
                intent: WorkoutProgressIntent(),
                phrases: [
                    "How's my progress in \(.applicationName)",
                ],
                shortTitle: LocalizedStringResource("Check progress"),
                systemImageName: "figure.strengthtraining.traditional"
            )
        ]
    }
}
