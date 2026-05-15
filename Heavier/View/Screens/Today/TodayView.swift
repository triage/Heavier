//
//  TodayView.swift
//  Heavier
//

import SwiftUI

struct TodayView: View {
    let date: Date
    let trendsText: String
    var onSettingsChanged: (() -> Void)?

    @State private var movementType: MovementType = .push

    var body: some View {
        VStack(spacing: 0) {
            WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
            PlanContainerView(movementType: $movementType)
        }
    }
}
