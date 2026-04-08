//
//  WorkoutProgressIntent.swift
//  Heavier
//

import Foundation
import AppIntents
import CoreData

struct WorkoutProgressIntent: AppIntent {

    static var title: LocalizedStringResource = "Check workout progress"
    static var description: IntentDescription = IntentDescription(
        LocalizedStringResource("Get a quick summary of today's workout so far and what to add before you're done")
    )

    static var parameterSummary: some ParameterSummary {
        Summary("Check my workout progress in Heavier")
    }

    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        HeavierAnalytics.sendEvent("Siri", properties: ["action": "progress_check"])

        let context = PersistenceController.shared.container.viewContext
        let service = WorkoutProgressService(context: context)

        do {
            let summary = try await service.fetchProgressSummary()
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "progress_check_complete", "success": true])
            return .result(dialog: IntentDialog(stringLiteral: summary))
        } catch WorkoutProgressError.noLiftsToday {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "progress_check_complete", "success": false, "reason": "no_lifts"])
            return .result(dialog: IntentDialog(stringLiteral: String(localized: "You haven't logged any lifts today yet. Time to get started!")))
        } catch {
            HeavierAnalytics.sendEvent("Siri", properties: ["action": "progress_check_complete", "success": false, "reason": "error"])
            return .result(dialog: IntentDialog(stringLiteral: String(localized: "I couldn't fetch your workout progress right now. Try again in a moment.")))
        }
    }
}
