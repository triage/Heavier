//
//  TodayView.swift
//  Heavier
//

import SwiftUI

struct TodayView: View {
    let date: Date
    let trendsText: String
    var onSettingsChanged: (() -> Void)?
    @Binding var plan: [ExercisePlan]
    @Binding var movementType: MovementType

    var body: some View {
        VStack(spacing: 0) {
            WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
            PlanView(plan: $plan, movementType: $movementType)
        }
    }
}
#Preview {
    @Previewable @State var movementType: MovementType = .push
    @Previewable @State var plan: [ExercisePlan] = []
    @Previewable let trendsText: String = """
            Over the past two weeks you've steadily increased volume on pressing movements, but *horizontal pulling has lagged behind*.

            *Highlights:*
            
            • Bench press: good progressive overload — you hit 3 sets of 8 at 185 lbs two sessions ago and maintained volume since.
            
            • Rows: volume decreased last week; consider adding an extra back set to keep balance.
        """
    TodayView(
        date: Date(),
        trendsText: trendsText,
        onSettingsChanged: nil
    )
}

