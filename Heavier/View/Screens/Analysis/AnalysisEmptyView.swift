//
//  AnalysisEmptyView.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import SwiftUI
import UIKit

/// What the analysis tab shows before a report exists: the size of the history
/// the user has built, then the offer to have it analysed.
///
/// The totals are the pitch. "Generate an analysis" means nothing on its own;
/// "you have logged 1,412 lifts, want them looked at?" does.
struct AnalysisEmptyView: View {

    private enum Constants {
        /// The closing line, set apart from the totals above it.
        static let headlineSize: CGFloat = Theme.Font.Size.large * 1.25
        /// Vertical rhythm between the individual stat lines. Tighter than
        /// `Theme.Spacing` offers, so they read as one block.
        static let statSpacing: CGFloat = 6.0
        /// Corner radius of the primary button, matching NotificationPermissionView.
        static let buttonCornerRadius: CGFloat = Theme.Spacing.medium * 2.0
    }

    let stats: AnalysisStats
    /// Surfaced above the button when a previous attempt failed. The server's
    /// messages are written for the user, so they are shown verbatim.
    var errorMessage: String?
    let onGenerate: () -> Void

    private var units: Settings.Units {
        Settings.shared.units
    }

    private var volumeFormatted: String {
        let localized = Lift.localize(weight: stats.totalVolume)
        let formatter = NumberFormatter.Heavier.weightFormatter
        return formatter.string(from: NSNumber(value: localized)) ?? "\(Int(localized))"
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()

            VStack(alignment: .leading, spacing: Constants.statSpacing) {
                Text("You've been using Heavier for:").sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    .padding(.bottom, Theme.Spacing.medium)
                
                statLine("**^[\(stats.daysSinceFirstLift)](inflect: true)** days")
                statLine("**^[\(stats.workoutDays)](inflect: true)** daily workouts")
                statLine("**^[\(stats.uniqueExercises)](inflect: true)** unique exercises")
                statLine("**^[\(stats.liftCount)](inflect: true)** lifts")
                statLine("**\(volumeFormatted)** total \(units.pluralName)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.edgesDefault)

            Text("Let's take it to the next level")
                .sfCompactDisplay(.bold, size: Constants.headlineSize)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Spacing.edgesDefault)
                .padding(.top, Theme.Spacing.medium)
                .padding(.bottom, Theme.Spacing.medium)

            if let errorMessage {
                Text(errorMessage)
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Spacing.edgesDefault)
            }

            if !stats.isEligibleForAnalysis {
                // The server refuses a history this thin, and says so in an
                // error. Saying it here instead keeps a new user out of a round
                // trip that can only fail.
                Text("^[\(stats.trainingDaysRemaining) more workouts](inflect: true) to unlock your analysis")
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Spacing.edgesDefault)
            }

            Button(action: {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onGenerate()
            }) {
                HStack {
                    Image(systemName: "sparkles")
                    Text("Generate detailed analysis")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                }
                .padding(Theme.Spacing.medium)
                .frame(maxWidth: .infinity)
                .foregroundColor(Color(.white))
                .background(stats.isEligibleForAnalysis ? Color(.blue) : Color(.secondaryLabel))
                .cornerRadius(Constants.buttonCornerRadius)
            }
            .disabled(!stats.isEligibleForAnalysis)
            .padding(.horizontal, Theme.Spacing.edgesDefault)
            .padding(.bottom, Theme.Spacing.large)
            
            Spacer()
        }
        .background(Color(.systemBackground))
    }

    /// One stat, written as a whole localizable sentence with the figure in
    /// markdown bold and inflected against its own number.
    private func statLine(_ key: String.LocalizationValue) -> some View {
        Text(styled(AttributedString(localized: key), size: Theme.Font.Size.large))
    }

    /// Maps markdown `**bold**` onto the app's own bold face.
    ///
    /// Applying `.font(.custom(...))` to the whole `Text` would leave SwiftUI to
    /// synthesize a bold for a font that ships a real one. Styling run by run
    /// keeps the numerals in SF Compact Display Bold, and keeps each stat a
    /// single translatable sentence rather than concatenated fragments.
    private func styled(_ markdown: AttributedString, size: CGFloat) -> AttributedString {
        var styled = markdown
        let runs = styled.runs.map { run in
            (run.range, run.inlinePresentationIntent?.contains(.stronglyEmphasized) ?? false)
        }
        for (range, isBold) in runs {
            let variation: Theme.Font.SFCompactDisplay.Variation = isBold ? .bold : .regular
            styled[range].font = .custom(
                variation.rawValue,
                size: UIFontMetrics.default.scaledValue(for: size)
            )
        }
        return styled
    }
}

// MARK: - Previews
struct AnalysisEmptyView_Previews: PreviewProvider {
    static let established = AnalysisStats(
        daysSinceFirstLift: 412,
        workoutDays: 214,
        uniqueExercises: 37,
        liftCount: 1_412,
        totalVolume: 1_284_500.0,
        spanWeeks: 58.0
    )

    static let newcomer = AnalysisStats(
        daysSinceFirstLift: 9,
        workoutDays: 4,
        uniqueExercises: 6,
        liftCount: 22,
        totalVolume: 18_400.0,
        spanWeeks: 1.2
    )

    static var previews: some View {
        Group {
            AnalysisEmptyView(stats: established, onGenerate: {})
                .previewDisplayName("Eligible")

            AnalysisEmptyView(stats: newcomer, onGenerate: {})
                .previewDisplayName("Not enough history")

            AnalysisEmptyView(
                stats: established,
                errorMessage: "You've already requested an analysis today. Try again tomorrow.",
                onGenerate: {}
            )
            .previewDisplayName("After a failure")

            AnalysisEmptyView(stats: established, onGenerate: {})
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark")
        }
    }
}
