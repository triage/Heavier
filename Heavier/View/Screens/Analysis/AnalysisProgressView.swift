//
//  AnalysisProgressView.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import SwiftUI

/// Shown while the worker is running, which takes one to three minutes.
///
/// The server reports progress as the names of the tools its agent has called.
/// Those are engineering terms; what a lifter needs is a sentence about their
/// own training, so each one is translated before it reaches the screen.
struct AnalysisProgressView: View {

    private enum Constants {
        /// Size of the spinner above the status line.
        static let spinnerScale: CGFloat = 1.6
        /// A run makes ten to twenty tool calls, most of them repeats. Only the
        /// latest few are worth showing; the rest is noise.
        static let visibleSteps = 3
    }

    /// Tool names, oldest first, as the server has reported them.
    let progress: [String]
    /// True between tapping the button and the job appearing.
    let isSubmitting: Bool

    private var steps: [String] {
        // The server coalesces repeats, but a tool can still recur later in a
        // run. Collapsing to the distinct tail keeps the list from thrashing.
        var seen = Set<String>()
        let described = progress.reversed().compactMap { tool -> String? in
            let copy = Self.description(for: tool)
            guard seen.insert(copy).inserted else {
                return nil
            }
            return copy
        }
        return Array(described.prefix(Constants.visibleSteps))
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()

            ProgressView()
                .scaleEffect(Constants.spinnerScale)
                .padding(.bottom, Theme.Spacing.medium)

            Text("Analyzing your training history")
                .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.edgesDefault)

            Text("This takes a couple of minutes. You can leave this screen — it'll be here when you get back.")
                .sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.edgesDefault)

            VStack(spacing: Theme.Spacing.smallPlus) {
                if isSubmitting {
                    Text("Gathering your lifts")
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                        .foregroundStyle(.secondary)
                }
                ForEach(steps, id: \.self) { step in
                    Text(step)
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
            .animation(.default, value: steps)
            .padding(.top, Theme.Spacing.medium)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .accessibilityElement(children: .combine)
    }

    /// Maps a worker tool name onto something about the user's training.
    /// Unknown tools fall back to a generic line rather than leaking an
    /// identifier the user can't do anything with.
    static func description(for tool: String) -> String {
        switch tool {
        case "run_query":
            return String(localized: "Reading your history", comment: "Analysis - progress - run_query")
        case "exercise_progression":
            return String(localized: "Checking individual lifts", comment: "Analysis - progress - exercise_progression")
        case "movement_type_frequency":
            return String(localized: "Looking at your split", comment: "Analysis - progress - movement_type_frequency")
        case "detect_plateaus":
            return String(localized: "Finding plateaus", comment: "Analysis - progress - detect_plateaus")
        default:
            return String(localized: "Working through the numbers", comment: "Analysis - progress - unknown tool")
        }
    }
}

// MARK: - Previews
struct AnalysisProgressView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            AnalysisProgressView(progress: [], isSubmitting: true)
                .previewDisplayName("Submitting")

            AnalysisProgressView(
                progress: ["run_query", "exercise_progression", "detect_plateaus"],
                isSubmitting: false
            )
            .previewDisplayName("Running")

            AnalysisProgressView(
                progress: ["run_query", "movement_type_frequency"],
                isSubmitting: false
            )
            .preferredColorScheme(.dark)
            .previewDisplayName("Dark")
        }
    }
}
