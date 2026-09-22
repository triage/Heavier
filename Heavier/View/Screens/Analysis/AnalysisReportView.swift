//
//  AnalysisReportView.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import SwiftUI
import UIKit
import MarkdownUI

/// The finished report.
///
/// The worker's system prompt restricts it to headings, bold, and bullet lists,
/// so this only has to render that much — no tables, no code blocks.
struct AnalysisReportView: View {

    private enum Constants {
        /// Corner radius of the footer button, matching the empty state.
        static let buttonCornerRadius: CGFloat = Theme.Spacing.medium * 2.0
        /// Identity of the report body, so a new one can be scrolled back to.
        static let reportAnchor = "report"
    }

    let report: String
    /// Whether the two-week cooldown since this report has elapsed.
    let canGenerateNewReport: Bool
    /// When `canGenerateNewReport` is false, the date the footer should name.
    let nextEligibleDate: Date?
    let onGenerate: () -> Void

    private static let eligibleDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Markdown(report)
                        .markdownTextStyle(\.emphasis) {
                            FontFamilyVariant(.normal)
                            FontWeight(.bold)
                            BackgroundColor(Color(.textInverseBackground))
                            ForegroundColor(Color(.textInverse))
                        }
                        .markdownTextStyle(\.strong) {
                            FontFamilyVariant(.normal)
                            FontWeight(.bold)
                            BackgroundColor(Color(.textInverseBackground))
                            ForegroundColor(Color(.textInverse))
                        }
                        .padding(.horizontal, Theme.Spacing.edgesDefault)
                        .padding(.vertical, Theme.Spacing.large)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(Constants.reportAnchor)
                }
                // A new report replaces the old one in the same scroll view, so
                // without this the user arrives at whatever offset they had left
                // the previous report at — halfway down a report they've never
                // seen.
                .onChange(of: report) { _, _ in
                    proxy.scrollTo(Constants.reportAnchor, anchor: .top)
                }
            }

            footer
        }
        .background(Color(.systemBackground))
    }

    /// The cooldown is a hard limit — an analysis is an expensive agent run,
    /// and two weeks is how often there is anything new to say. So the footer
    /// is the button or the date, never both: there is no way to spend a run
    /// early from here.
    @ViewBuilder
    private var footer: some View {
        if canGenerateNewReport {
            Button(action: {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onGenerate()
            }) {
                HStack {
                    Image(systemName: "sparkles")
                    Text("Generate new analysis")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                }
                .padding(Theme.Spacing.medium)
                .frame(maxWidth: .infinity)
                .foregroundColor(Color(.white))
                .background(Color(.blue))
                .cornerRadius(Constants.buttonCornerRadius)
            }
            .padding(.horizontal, Theme.Spacing.edgesDefault)
            .padding(.bottom, Theme.Spacing.large)
        } else if let nextEligibleDate {
            Text("Your next analysis is available \(Self.eligibleDateFormatter.string(from: nextEligibleDate))")
                .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Theme.Spacing.edgesDefault)
                .padding(.bottom, Theme.Spacing.large)
        }
    }
}

// MARK: - Previews
struct AnalysisReportView_Previews: PreviewProvider {
    static let sample = """
    ## Where you are

    Eighteen months of consistent logging, and the trend line on your squat is
    the clearest signal in the data.

    ## What's working

    - **Squat**: up 40 lb over the last six months, with no missed sessions.
    - **Frequency**: 3.2 sessions a week, remarkably steady.

    ## What isn't

    - **Horizontal pulling** has been flat since March.
    """

    static var previews: some View {
        Group {
            AnalysisReportView(
                report: sample,
                canGenerateNewReport: true,
                nextEligibleDate: nil,
                onGenerate: {}
            )
            .previewDisplayName("Eligible")

            AnalysisReportView(
                report: sample,
                canGenerateNewReport: false,
                nextEligibleDate: Date().addingTimeInterval(9 * 24 * 60 * 60),
                onGenerate: {}
            )
            .previewDisplayName("Cooling down")

            AnalysisReportView(
                report: sample,
                canGenerateNewReport: true,
                nextEligibleDate: nil,
                onGenerate: {}
            )
            .preferredColorScheme(.dark)
            .previewDisplayName("Dark")
        }
    }
}
