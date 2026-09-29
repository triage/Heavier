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
    
    static func setsRemaining(today: [Lift]?, goal: RecommendedLiftResponse) -> Int? {
        guard let today = today, !today.isEmpty else {
            // No lifts done yet, all sets remaining
            return goal.sets
        }
        
        // Calculate total sets done today
        let setsDone = today.reduce(0) { $0 + Int($1.sets) }
        
        // Calculate remaining sets
        let remaining = goal.sets - setsDone
        
        // Return remaining sets, or nil if goal is already met/exceeded
        return remaining > 0 ? remaining : nil
    }
    
    static func metGoal(liftsToday: [Lift]?, recommendedLiftResponse: RecommendedLiftResponse?) -> Bool {
        guard let recommendedLiftResponse = recommendedLiftResponse, let liftsToday = liftsToday, !liftsToday.isEmpty else {
            return false
        }
        
        // Calculate total sets and reps from all lifts today
        let totalSets = liftsToday.reduce(0) { $0 + Int($1.sets) }
        let totalReps = liftsToday.reduce(0) { $0 + Int($1.sets * $1.reps) }
        
        // Check if any lift met or exceeded the weight target
        let metWeightTarget = liftsToday.contains { Double($0.weight) >= recommendedLiftResponse.weight }
        
        // User met the goal if they did at least the recommended sets, reps, and weight
        return totalSets >= recommendedLiftResponse.sets &&
               totalReps >= (recommendedLiftResponse.sets * recommendedLiftResponse.reps) &&
               metWeightTarget
    }
    
    /// Whether today's lifts met the goal. Prefers the server's verdict, which judges
    /// sets, reps and weight against the goal; falls back to the on-device check
    /// when the server couldn't be reached or no goal was sent.
    static func isGoalMet(liftsToday: [Lift]?, recommendedLiftResponse: RecommendedLiftResponse?, goalEvaluation: GoalEvaluation?) -> Bool {
        guard recommendedLiftResponse != nil else {
            return false
        }
        if let goalEvaluation = goalEvaluation {
            return goalEvaluation.metGoal
        }
        return metGoal(liftsToday: liftsToday, recommendedLiftResponse: recommendedLiftResponse)
    }

    static func displayRepresentation(lift: Lift, recommendedLiftResponse: RecommendedLiftResponse?, goalEvaluation: GoalEvaluation? = nil) -> String? {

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

        let units = Settings().units == .imperial ? String(localized: "pounds") : String(localized: "kilograms")

        if lift.isBodyweight {
            return displayRepresentationBodyweight(
                name: name,
                liftsToday: liftsToday,
                previousDate: previousDate,
                recommendedLiftResponse: recommendedLiftResponse,
                goalEvaluation: goalEvaluation,
                boosts: boosts
            )
        }

        var volumeMessage: String = ""
        if let dailyVolume = dailyVolume,
           let dailyVolumeFormatted = NumberFormatter.Heavier.weightFormatter.string(from: Lift.localize(weight: dailyVolume) as NSNumber) {
            volumeMessage = String(localized: ", for a total daily volume of \(dailyVolumeFormatted) \(units)")
        }

        var message = String(localized: "Recorded \(name)\(volumeMessage).")
        if let previousDate = previousDate,
           let dateFormatted = previousDate.date.localizedMonthDayRepresentation {
            let previousDateVolume = Lift.localize(weight: previousDate.lifts.volume)
            if let dailyVolume = dailyVolume {
                let remaining = Lift.localize(weight: previousDate.lifts.volume - dailyVolume)

                let didMeetGoal = isGoalMet(liftsToday: liftsToday, recommendedLiftResponse: recommendedLiftResponse, goalEvaluation: goalEvaluation)

                if didMeetGoal, let recommendedLiftResponse = recommendedLiftResponse {
                    if let boost = boosts.randomElement() {
                        message.append(String(localized: "\n\(boost) You met your goal of \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps at \(Int(recommendedLiftResponse.weight)) \(units)!"))
                    }
                } else if remaining > 0 {
                    if let volumeMessage = NumberFormatter.Heavier.weightFormatter.string(from: previousDateVolume as NSNumber) {
                        var maximumLiftMessage = ""
                        if shouldAddMaximumMessage(lifts: liftsToday ?? []),
                           let maximumLift = previousDate.lifts.maximumWeightLift,
                           let weightFormatted = NumberFormatter.Heavier.weightFormatter.string(from: Lift.localize(weight: maximumLift.weight) as NSNumber) {
                            maximumLiftMessage = String(localized: ", and your biggest lift was \(Lift.setsDescription(Int(maximumLift.sets))) of \(maximumLift.reps) at \(weightFormatted) \(units)")
                        }

                        if shouldSummarizePreviousVolume(liftsToday: liftsToday) {
                            let previousMessage = String(localized: "On \(dateFormatted), you lifted \(volumeMessage) \(units)\(maximumLiftMessage).")
                            message.append("\n\(previousMessage)")
                        }

                        if let recommendedLiftResponse = recommendedLiftResponse, !didMeetGoal, liftsToday?.count == 1 {
                            message.append("\nYour goal for today should be to lift \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps at \(Int(recommendedLiftResponse.weight)) \(units).")
                        } else if let recommendedLiftResponse = recommendedLiftResponse, !didMeetGoal, let liftsToday = liftsToday, liftsToday.count > 1, let setsRemaining = RecordLiftIntent.setsRemaining(today: liftsToday, goal: recommendedLiftResponse) {
                            message.append(String(localized: "\nYou have \(Lift.setsDescription(setsRemaining)) remaining."))
                        } else if let setsRemaining = RecordLiftIntent.setsRemaining(previousDay: previousDate.lifts, today: liftsToday, last: lift) {
                            switch remainingMessageType(setsRemaining: setsRemaining) {
                            case .sets:
                                message.append(String(localized: "\nYou have \(Lift.setsDescription(setsRemaining)) remaining."))
                            case .volume:
                                if let remainingFormatted = NumberFormatter.Heavier.weightFormatter.string(from: remaining as NSNumber) {
                                    message.append(String(localized: "\nYou have \(remainingFormatted) \(units) remaining."))
                                }
                            }
                        }
                    }
                } else if
                    let excessFormatted = NumberFormatter.Heavier.weightFormatter.string(from: -1 * remaining as NSNumber),
                    let boost = boosts.randomElement() {
                    message.append(String(localized: "\n\(boost) You improved on your previous volume by \(excessFormatted) \(units)."))
                }
            }
        }
        return message
    }

    private static func displayRepresentationBodyweight(
        name: String,
        liftsToday: [Lift]?,
        previousDate: (date: Date, lifts: [Lift])?,
        recommendedLiftResponse: RecommendedLiftResponse?,
        goalEvaluation: GoalEvaluation?,
        boosts: [String]
    ) -> String {
        let dailyReps = liftsToday?.reps ?? 0

        var repsMessage: String = ""
        if dailyReps > 0 {
            repsMessage = String(localized: ", for a total of \(dailyReps) reps today")
        }

        var message = String(localized: "Recorded \(name)\(repsMessage).")

        if let previousDate = previousDate,
           let dateFormatted = previousDate.date.localizedMonthDayRepresentation {
            let previousReps = previousDate.lifts.reps

            let didMeetGoal = isGoalMet(liftsToday: liftsToday, recommendedLiftResponse: recommendedLiftResponse, goalEvaluation: goalEvaluation)

            if didMeetGoal, let recommendedLiftResponse = recommendedLiftResponse {
                if let boost = boosts.randomElement() {
                    message.append(String(localized: "\n\(boost) You met your goal of \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps!"))
                }
            } else if dailyReps < previousReps {
                let remainingReps = previousReps - dailyReps

                if shouldSummarizePreviousVolume(liftsToday: liftsToday) {
                    let previousMessage = String(localized: "On \(dateFormatted), you did \(previousReps) reps.")
                    message.append("\n\(previousMessage)")
                }

                if let recommendedLiftResponse = recommendedLiftResponse, !didMeetGoal, liftsToday?.count == 1 {
                    message.append(String(localized: "\nYour goal for today should be \(recommendedLiftResponse.sets) sets of \(recommendedLiftResponse.reps) reps."))
                } else if let recommendedLiftResponse = recommendedLiftResponse, !didMeetGoal, let liftsToday = liftsToday, liftsToday.count > 1, let setsRemaining = RecordLiftIntent.setsRemaining(today: liftsToday, goal: recommendedLiftResponse) {
                    message.append(String(localized: "\nYou have \(Lift.setsDescription(setsRemaining)) remaining."))
                } else {
                    message.append(String(localized: "\nYou have \(remainingReps) reps remaining."))
                }
            } else if dailyReps > previousReps, let boost = boosts.randomElement() {
                let excessReps = dailyReps - previousReps
                message.append(String(localized: "\n\(boost) You did \(excessReps) more reps than last time."))
            }
        }

        return message
    }
}

