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
    
    struct ParamsResolved: Codable {
        let reps: Int?
        let sets: Int?
        let weight: Double?
        let name: String?
        let name_original: String?
        let nameSource: String?
        let isBodyweight: Bool?
        let inputUnclear: Bool?
        /// "lb" or "kg" when the user spoke a unit for the weight; nil otherwise
        let weightUnits: String?
        /// The pooled correction that resolved `name`, when `nameSource` is "pooled_correction"
        let pooledCorrection: SiriExerciseCorrectionService.PooledCorrection?

        /// The unit the user spoke the weight in, if they spoke one alongside a weight
        var spokenUnits: Settings.Units? {
            guard weight != nil else {
                return nil
            }
            return Settings.Units(spokenWeightUnitsCode: weightUnits)
        }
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
        guard let weightFormatted = NumberFormatter.Heavier.liftWeightFormatter.string(from: weight as NSNumber) else {
            return nil
        }
        return String(localized: "Confirm \(name) \(Lift.setsDescription(sets)) of \(reps) at \(weightFormatted) \(units).")
    }
    
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LiftEntity?> & ProvidesDialog {
        // Failures, above all Siri's "Something went wrong", are logged with the stage they
        // happened in (RecordLiftFailureLog).
        let tracker = RecordLiftStageTracker()
        // A previous run that never finished was cut short: a Siri timeout or a crash.
        if let interrupted = tracker.begin() {
            RecordLiftFailureLog.log(
                stage: interrupted.stage,
                reason: .interrupted,
                attemptID: interrupted.attemptID,
                elapsed: interrupted.elapsedAtStage,
                heard: interrupted.heard
            )
        }
        defer { tracker.finish() }
        do {
            return try await performRecording(tracker: tracker, attemptID: tracker.attemptID)
        } catch {
            if !tracker.failureLogged {
                RecordLiftFailureLog.logThrown(error, stage: tracker.stage, attemptID: tracker.attemptID, elapsed: tracker.elapsed, heard: String(message.characters))
            }
            throw error
        }
    }

    @MainActor
    private func performRecording(
        tracker: RecordLiftStageTracker,
        attemptID: UUID
    ) async throws -> some IntentResult & ReturnsValue<LiftEntity?> & ProvidesDialog {
        self.reps = nil
        self.sets = nil
        self.weight = nil
        self.name = nil
        let context = PersistenceController.shared.container.viewContext
        var exercise: Exercise!
        var resolvedAsBodyweight = false
        var nameOriginal: String? = nil
        var nameSource: String? = nil
        // The unit the user spoke the weight in ("20 kilograms"). When set, the lift is confirmed,
        // stored and replayed in it instead of the unit setting.
        var spokenUnits: Settings.Units? = nil
        // Learns from mis-heard exercise names: this run is recorded as an attempt, and
        // only becomes "successful" once a lift is saved below.
        let corrections = SiriExerciseCorrectionService(context: context)
        // Send any mishearing checks an earlier run queued but couldn't finish.
        Task { await corrections.sendPendingChecks() }
        // The user's learned mishearings, so the cloud parser can map them.
        let nameCorrections = corrections.namePayload()
        // Pooled corrections this user rejected before, so the cloud doesn't offer them again.
        let pooledSuppressed = corrections.suppressedPooledNames()
        HeavierAnalytics.sendEvent("Siri", properties: ["action": "invoke", "message": message])
        tracker.heard = String(message.characters)
        // Today's goal is fetched only after the parse and the user's confirmation. Start its
        // instance now so a cold start overlaps that wait instead of following it.
        Task { await SiriFunctionWarmer.shared.warm([.exerciseGoal]) }
        do {
            // try with chatgpt. If chatgpt fails for any reason, continue normally.
            if let parsed = await RecordLiftIntent.resolveParamsFromInput(String(message.characters), context: context, nameCorrections: nameCorrections, pooledSuppressed: pooledSuppressed, attemptID: attemptID) {
                // If the voice input was too garbled to understand, re-prompt the user
                if parsed.inputUnclear == true {
                    tracker.enter(.reprompt)
                    self.message = try await $message.requestValue(.init(stringLiteral: String(localized: "I didn't quite catch that. Could you try again?")))
                    tracker.heard = String(message.characters)
                    tracker.enter(.parse)
                    // Re-parse with the new input
                    if let reparsed = await RecordLiftIntent.resolveParamsFromInput(String(message.characters), context: context, nameCorrections: nameCorrections, pooledSuppressed: pooledSuppressed, attemptID: attemptID),
                       reparsed.inputUnclear != true {
                        self.reps = reparsed.reps
                        self.sets = reparsed.sets ?? 1
                        self.name = reparsed.name
                        self.weight = reparsed.weight
                        resolvedAsBodyweight = reparsed.isBodyweight ?? false
                        nameOriginal = reparsed.name_original
                        nameSource = reparsed.nameSource
                        corrections.notePooled(source: reparsed.nameSource, reparsed.pooledCorrection)
                        spokenUnits = reparsed.spokenUnits
                    }
                } else {
                    self.reps = parsed.reps
                    self.sets = parsed.sets ?? 1
                    self.name = parsed.name
                    self.weight = parsed.weight
                    resolvedAsBodyweight = parsed.isBodyweight ?? false
                    nameOriginal = parsed.name_original
                    nameSource = parsed.nameSource
                    corrections.notePooled(source: parsed.nameSource, parsed.pooledCorrection)
                    spokenUnits = parsed.spokenUnits
                }

                let mostRecentLift = Lift.CoreData.mostRecent(context: context)

                // Record what was heard before any prompt, so a declined or abandoned run
                // still counts as an unsuccessful attempt.
                corrections.recordAttempt(id: attemptID, heardName: nameOriginal ?? self.name)

                tracker.enter(.resolveExercise)
                if let name = self.name {
                    exercise = try await RecordLiftIntent.resolveExercise(
                        name: name,
                        nameOriginal: nameOriginal,
                        nameSource: nameSource,
                        fuzzyMatchName: true,
                        context: context,
                        resolve: $message,
                        corrections: corrections,
                        tracker: tracker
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
                    // Stored weights are kilograms; confirm in the unit setting
                    self.weight = Double(Lift.localize(weight: lastWeight))
                }
            }
        } catch (let error) {
            if error as? RecordLiftIntentError == RecordLiftIntentError.willNotCreate {
                HeavierAnalytics.sendEvent("Siri", properties: ["action": "complete", "created": false, "reason": "Will not create"])
                throw error
            }
            // Swallowed: the run falls back to resolving the raw message below.
            RecordLiftFailureLog.logThrown(error, stage: tracker.stage, outcome: .recovered, attemptID: attemptID, elapsed: tracker.elapsed, heard: String(message.characters))
        }

        tracker.enter(.resolveExercise)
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
                resolve: $message,
                corrections: corrections,
                tracker: tracker
            )
            if let name = exercise?.name {
                self.name = name
            }
        }

        // `exercise` is implicitly unwrapped; without one the code below would crash.
        guard exercise != nil else {
            tracker.fail(.noExercise)
            throw AppIntentError.Unrecoverable.entityNotFound
        }

        tracker.enter(.requestValues)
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
        
        // The lift count of what this attempt matched tells the mishearing check whether
        // Siri heard an exercise the user really does.
        corrections.recordMatch(id: attemptID, exercise: exercise)

        let recordedUnits = spokenUnits ?? Settings().units

        tracker.enter(.buildConfirmation)
        guard let sets = sets,
              let reps = reps,
              let weight = weight,
              let name = name,
              let confirmationDialog = confirmationDialog(
                exercise: exercise,
                units: recordedUnits.spokenName,
                reps: reps,
                sets: sets,
                weight: weight
              ) else {
            let missing = [
                sets == nil ? "sets" : nil,
                reps == nil ? "reps" : nil,
                weight == nil ? "weight" : nil,
                name == nil ? "name" : nil,
                exercise.name == nil ? "exercise_name" : nil,
            ].compactMap { $0 }
            if missing.isEmpty {
                tracker.fail(.formatFailed, detail: weight.map { String($0) })
            } else {
                tracker.fail(.missingValue, detail: missing.joined(separator: ","))
            }
            throw AppIntentError.Unrecoverable.unknown
        }
        
        // If the user rejects a lift we had swapped in from a learned correction, stop
        // applying that correction so they can reach the exercise they actually said.
        let forgetAppliedCorrection = {
            if let pooled = corrections.pooledCorrection(confirming: exercise?.name) {
                // Another user's correction this user doesn't want: never offer it to them again.
                corrections.suppressPooled(heardName: pooled.heard)
            } else if let applied = corrections.appliedCorrection {
                corrections.removeCorrection(heardName: applied.heardName)
            } else if nameSource == RecordLiftIntent.userCorrectionSource, let nameOriginal {
                // The cloud parser applied the correction.
                corrections.removeCorrection(heardName: nameOriginal)
            }
        }
        tracker.enter(.confirm)
        let confirm: Bool
        do {
            confirm = try await $name.requestConfirmation(for: name, dialog: IntentDialog(stringLiteral: confirmationDialog))
        } catch {
            forgetAppliedCorrection()
            throw error
        }
        HeavierAnalytics.sendEvent("Siri", properties: ["action": "confirm", "name": exercise?.name ?? ""])
        
        if !confirm {
            forgetAppliedCorrection()
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "complete", "created": false, "name": exercise?.name ?? "", "reason": "Not confirm"])
            throw RecordLiftIntentError.willNotCreate
        }
        // A confirmed pooled correction becomes the user's own, so it keeps working for them
        // even if the pooled pair is later withdrawn.
        if let pooled = corrections.pooledCorrection(confirming: exercise?.name) {
            await corrections.saveCorrections(heardNames: [pooled.heard], exerciseName: pooled.exercise)
        }

        let storedWeight = recordedUnits.storedWeight(fromWeight: Float(weight))
        let liftTimestamp = Date()
        // Today's lifts including this one, so a freshly fetched goal comes back with today's
        // progress toward it and no second round trip is needed
        var todayLifts: [AnyLift] = exercise.liftsToday() ?? []
        todayLifts.append(GoalProgressService.PendingLift(sets: Int16(sets), reps: Int16(reps), weight: storedWeight, timestamp: liftTimestamp))

        var recommended: RecommendedLiftResponse? = nil
        let recommendedLiftService = RecommendedLiftService(exercise: exercise, recommendedLift: nil)
        do {
            recommended = try await recommendedLiftService.fetchRecommendation(todayLifts: todayLifts)
        } catch {
            // The lift is still recorded, just without a recommendation.
            RecordLiftFailureLog.log(stage: .recommendation, reason: .cloudError, outcome: .recovered, error: error, attemptID: attemptID, elapsed: tracker.elapsed)
        }

        tracker.enter(.save)

        let lift = Lift(context: context)
        lift.id = UUID()
        lift.timestamp = liftTimestamp
        lift.reps = Int16(reps)
        lift.sets = Int16(sets)
        lift.weight = storedWeight
        lift.exercise = exercise
        try context.save() // Save changes on the background context
        tracker.enter(.result)

        // Ask whether this run's earlier, failed attempts were Siri mishearing this
        // exercise. Queued first, so a check cut short by Siri suspending the process is
        // retried on the next run.
        if let exerciseName = exercise.name,
           corrections.recordSuccess(id: attemptID, exerciseName: exerciseName) != nil {
            Task { await corrections.sendPendingChecks() }
        }

        // Schedule workout summary notification for 1 hour from now
        NotificationManager.shared.scheduleWorkoutSummaryNotification()

        var goalProgress: GoalProgress? = nil
        if let recommended {
            goalProgress = await GoalProgressService().progress(
                goal: recommended,
                lifts: todayLifts,
                prefetched: recommendedLiftService.progressData
            )
        }

        if let entity = LiftEntity(
            lift: lift,
            context: .record,
            recommended: recommended,
            units: recordedUnits,
            goalProgress: goalProgress
        ) {
            HeavierAnalytics.sendEvent("Siri", properties: [
                "action": "complete",
                "created": true,
                "name": exercise?.name ?? "",
                // How close successful runs come to Siri's timeout.
                "duration_ms": RecordLiftFailureLog.milliseconds(tracker.elapsed),
            ])
            HeavierAnalytics.sendEvent("Lift", properties: ["action": "recorded", "source": "Siri"])
            return .result(value: entity, dialog: IntentDialog(entity.displayRepresentation.title))
        } else {
            // The lift was saved; only Siri's response failed.
            tracker.fail(.entityBuildFailed)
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
