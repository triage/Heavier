//
//  Lift+DisplayRepresentation.swift
//  Heavier
//
//  Created by Eric Schulte on 12/18/24.
//

import Foundation

extension RecordLiftIntent {
    private static func shouldAddMaximumMessage(lifts: [Lift]) -> Bool {
        // only return the extended message on the first lift of the day
        return lifts.count == 1
    }
    
    enum RemainingMessageType {
        case volume
        case sets
    }
    
    static func remainingMessageType(setsRemaining: Int) -> RemainingMessageType {
        /*
         Only render "X sets of Y remaining" if there are <=2 sets remaining
         */
        if setsRemaining <= 2 {
            return .sets
        } else {
            return .volume
        }
    }
    
    static func shouldSummarizePreviousVolume(liftsToday: [Lift]?) -> Bool {
        /*
         Only render "On [date], you lifted X" on the first lift of the day
         */
        return liftsToday?.count == 1
    }
    
    static func setsRemaining(previousDay: [Lift]?, today: [Lift]?, last: Lift) -> Int? {
        guard let previousDay = previousDay, let today = today else {
            return nil
        }
        let weightRemaining = previousDay.volume - today.volume
        let setsRemaining = Int(ceil(weightRemaining / last.volume))
        return setsRemaining
    }
    
    /// The spoken summary after recording a lift.
    /// - Parameters:
    ///   - units: The unit to speak weights in. Defaults to the user's setting; Siri passes
    ///     the unit the user spoke the lift in, so the reply (including today's goal) matches it.
    ///   - goalProgress: Today's progress toward `recommendedLiftResponse`, as judged by
    ///     `GoalProgressService`. When nil it's judged locally (without goal adjustment).
    static func displayRepresentation(
        lift: Lift,
        recommendedLiftResponse: RecommendedLiftResponse?,
        units: Settings.Units = Settings().units,
        goalProgress: GoalProgress? = nil
    ) -> String? {

        guard let exercise = lift.exercise,
              let name = exercise.name else {
            return nil
        }

        let boosts = [
            String(localized: "Nice job!"),
            String(localized: "Nice work!"),
            String(localized: "Congratulations!"),
            String(localized: "You did it!"),
            String(localized: "Light weight, baby!")
        ]

        let liftsToday = exercise.liftsToday()
        let dailyVolume = liftsToday?.volume
        var previousDate: (date: Date, lifts: [Lift])? = nil
        if let liftsOnPreviousDay = exercise.liftsOnPreviousDay() {
            previousDate = liftsOnPreviousDay
        }

        let unitsName = units.spokenName

        if lift.isBodyweight {
            return displayRepresentationBodyweight(
                name: name,
                liftsToday: liftsToday,
                previousDate: previousDate,
                recommendedLiftResponse: recommendedLiftResponse,
                goalProgress: goalProgress,
                boosts: boosts
            )
        }

        var volumeMessage: String = ""
        if let dailyVolume = dailyVolume,
           let dailyVolumeFormatted = NumberFormatter.Heavier.weightFormatter.string(from: units.weight(fromStoredWeight: dailyVolume) as NSNumber) {
            volumeMessage = String(localized: ", for a total daily volume of \(dailyVolumeFormatted) \(unitsName)")
        }

        var message = String(localized: "Recorded \(name)\(volumeMessage).")

        // With a goal, judge today against the goal only; volume is the fallback when there's no goal.
        if let recommendedLiftResponse = recommendedLiftResponse {
            let progress = goalProgress ?? GoalProgress(goal: recommendedLiftResponse, lifts: liftsToday ?? [])
            let goalWeight = goalWeightDescription(recommendedLiftResponse, in: units)
            if progress.isAdjusted {
                message.append(adjustedGoalMessage(progress, units: units, boosts: boosts))
            } else if progress.metGoal {
                if let boost = boosts.randomElement() {
                    message.append(String(localized: "\n\(boost) You met your goal of \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps at \(goalWeight) \(unitsName)!"))
                }
            } else if shouldSummarizePreviousVolume(liftsToday: liftsToday) {
                if let previousMessage = previousVolumeSummary(previousDate: previousDate, liftsToday: liftsToday, units: units) {
                    message.append("\n\(previousMessage)")
                }
                message.append("\nYour goal for today should be to lift \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps at \(goalWeight) \(unitsName).")
            } else {
                message.append(String(localized: "\nYou have \(Lift.setsDescription(progress.setsRemaining)) remaining."))
            }
            return message
        }

        if let previousDate = previousDate, let dailyVolume = dailyVolume {
            let remaining = units.weight(fromStoredWeight: previousDate.lifts.volume - dailyVolume)

            if remaining > 0 {
                if shouldSummarizePreviousVolume(liftsToday: liftsToday),
                   let previousMessage = previousVolumeSummary(previousDate: previousDate, liftsToday: liftsToday, units: units) {
                    message.append("\n\(previousMessage)")
                }

                if let setsRemaining = RecordLiftIntent.setsRemaining(previousDay: previousDate.lifts, today: liftsToday, last: lift) {
                    switch remainingMessageType(setsRemaining: setsRemaining) {
                    case .sets:
                        message.append(String(localized: "\nYou have \(Lift.setsDescription(setsRemaining)) remaining."))
                    case .volume:
                        if let remainingFormatted = NumberFormatter.Heavier.weightFormatter.string(from: remaining as NSNumber) {
                            message.append(String(localized: "\nYou have \(remainingFormatted) \(unitsName) remaining."))
                        }
                    }
                }
            } else if
                let excessFormatted = NumberFormatter.Heavier.weightFormatter.string(from: -1 * remaining as NSNumber),
                let boost = boosts.randomElement() {
                message.append(String(localized: "\n\(boost) You improved on your previous volume by \(excessFormatted) \(unitsName)."))
            }
        }
        return message
    }

    /// Today's goal weight, spoken in `units`.
    ///
    /// The goal comes back from the recommendation service in the user's unit setting
    /// (`goalUnits`). In that unit it's spoken as-is, fractions included; in the other unit it's converted and
    /// rounded to a whole number, since 61.23 kilograms isn't a weight anyone loads.
    static func goalWeightDescription(
        _ goal: RecommendedLiftResponse,
        in units: Settings.Units,
        goalUnits: Settings.Units = Settings().units
    ) -> String {
        guard units != goalUnits else {
            // Kept to two decimals: a goal can be 17.5 lb, and an adjusted goal is a lift's
            // weight converted back from kilograms (184.9999 for 185 lb), which this rounds away
            return NumberFormatter.Heavier.liftWeightFormatter.string(from: goal.weight as NSNumber) ?? "\(Int(goal.weight.rounded()))"
        }
        let converted = goalUnits.convert(weight: goal.weight, to: units)
        return NumberFormatter.Heavier.weightFormatter.string(from: converted as NSNumber) ?? "\(Int(converted.rounded()))"
    }

    /// What's left of a goal that was adjusted to how today is going (fewer reps, or a
    /// lighter working weight than recommended).
    /// - Parameter units: The unit to speak the weight in; nil for a bodyweight exercise.
    static func adjustedGoalMessage(_ progress: GoalProgress, units: Settings.Units?, boosts: [String]) -> String {
        let goal = progress.goal
        if progress.setsRemaining == 0 {
            let boost = boosts.randomElement() ?? ""
            return String(localized: "\n\(boost) That's all your sets for today.")
        }
        let sets = Lift.setsDescription(progress.setsRemaining)
        guard let units, goal.weight > 0 else {
            return String(localized: "\nBased on your sets so far, finish with \(sets) of \(goal.reps) reps.")
        }
        let weight = goalWeightDescription(goal, in: units)
        return String(localized: "\nBased on your sets so far, finish with \(sets) of \(goal.reps) reps at \(weight) \(units.spokenName).")
    }

    /// "On [date], you lifted X [units], and your biggest lift was ..." for the previous
    /// day this exercise was done. The biggest-lift clause is only added on the first lift of the day.
    private static func previousVolumeSummary(previousDate: (date: Date, lifts: [Lift])?, liftsToday: [Lift]?, units: Settings.Units) -> String? {
        let unitsName = units.spokenName
        guard let previousDate = previousDate,
              let dateFormatted = previousDate.date.localizedMonthDayRepresentation,
              let volumeMessage = NumberFormatter.Heavier.weightFormatter.string(from: units.weight(fromStoredWeight: previousDate.lifts.volume) as NSNumber) else {
            return nil
        }
        var maximumLiftMessage = ""
        if shouldAddMaximumMessage(lifts: liftsToday ?? []),
           let maximumLift = previousDate.lifts.maximumWeightLift,
           let weightFormatted = NumberFormatter.Heavier.liftWeightFormatter.string(from: units.weight(fromStoredWeight: maximumLift.weight) as NSNumber) {
            maximumLiftMessage = String(localized: ", and your biggest lift was \(Lift.setsDescription(Int(maximumLift.sets))) of \(maximumLift.reps) at \(weightFormatted) \(unitsName)")
        }
        return String(localized: "On \(dateFormatted), you lifted \(volumeMessage) \(unitsName)\(maximumLiftMessage).")
    }

    private static func displayRepresentationBodyweight(
        name: String,
        liftsToday: [Lift]?,
        previousDate: (date: Date, lifts: [Lift])?,
        recommendedLiftResponse: RecommendedLiftResponse?,
        goalProgress: GoalProgress?,
        boosts: [String]
    ) -> String {
        let dailyReps = liftsToday?.reps ?? 0

        var repsMessage: String = ""
        if dailyReps > 0 {
            repsMessage = String(localized: ", for a total of \(dailyReps) reps today")
        }

        var message = String(localized: "Recorded \(name)\(repsMessage).")

        let previousSummary: String? = {
            guard let previousDate = previousDate,
                  let dateFormatted = previousDate.date.localizedMonthDayRepresentation else {
                return nil
            }
            return String(localized: "On \(dateFormatted), you did \(previousDate.lifts.reps) reps.")
        }()

        // With a goal, judge today against the goal only; total reps are the fallback when there's no goal.
        if let recommendedLiftResponse = recommendedLiftResponse {
            let progress = goalProgress ?? GoalProgress(goal: recommendedLiftResponse, lifts: liftsToday ?? [])
            if progress.isAdjusted {
                message.append(adjustedGoalMessage(progress, units: nil, boosts: boosts))
            } else if progress.metGoal {
                if let boost = boosts.randomElement() {
                    message.append(String(localized: "\n\(boost) You met your goal of \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps!"))
                }
            } else if shouldSummarizePreviousVolume(liftsToday: liftsToday) {
                if let previousSummary = previousSummary {
                    message.append("\n\(previousSummary)")
                }
                message.append(String(localized: "\nYour goal for today should be \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps."))
            } else {
                message.append(String(localized: "\nYou have \(Lift.setsDescription(progress.setsRemaining)) remaining."))
            }
            return message
        }

        if let previousDate = previousDate {
            let previousReps = previousDate.lifts.reps

            if dailyReps < previousReps {
                if shouldSummarizePreviousVolume(liftsToday: liftsToday), let previousSummary = previousSummary {
                    message.append("\n\(previousSummary)")
                }
                message.append(String(localized: "\nYou have \(previousReps - dailyReps) reps remaining."))
            } else if dailyReps > previousReps, let boost = boosts.randomElement() {
                let excessReps = dailyReps - previousReps
                message.append(String(localized: "\n\(boost) You did \(excessReps) more reps than last time."))
            }
        }

        return message
    }
}
