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
    /// `ignoringCooldown` is true when the user asked for a report the
    /// cooldown would otherwise have withheld, and confirmed it.
    let onGenerate: (_ ignoringCooldown: Bool) -> Void

    /// Set by "Generate anyway", which confirms before spending a run.
    @State private var isConfirmingEarlyGeneration = false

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

    /// There is always a way to generate a report from here.
    ///
    /// The cooldown used to replace the button with a sentence, which left the
    /// screen telling the user when their next analysis was available and
    /// giving them nothing to do about it — and no way to tell a deliberate
    /// wait from a bug. It now sets the *emphasis*: a filled button when the
    /// wait is over, the date plus a quiet, confirmed override before then.
    @ViewBuilder
    private var footer: some View {
        VStack(spacing: Theme.Spacing.medium) {
            if !canGenerateNewReport, let nextEligibleDate {
                Text("Your next analysis is available \(Self.eligibleDateFormatter.string(from: nextEligibleDate))")
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            if canGenerateNewReport {
                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onGenerate(false)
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
            } else {
                Button {
                    isConfirmingEarlyGeneration = true
                } label: {
                    Text("Generate anyway")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
                        .padding(.vertical, Theme.Spacing.small)
                        .frame(maxWidth: .infinity)
                        .foregroundColor(Color(.blue))
                }
                .confirmationDialog(
                    "Generate a new analysis now?",
                    isPresented: $isConfirmingEarlyGeneration,
                    titleVisibility: .visible
                ) {
                    Button("Generate now") {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onGenerate(true)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(
                        "Your last analysis is recent. A new one looks at the same months of training, "
                        + "so it may say much the same thing."
                    )
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.edgesDefault)
        .padding(.bottom, Theme.Spacing.large)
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
                onGenerate: { _ in }
            )
            .previewDisplayName("Eligible")

            AnalysisReportView(
                report: sample,
                canGenerateNewReport: false,
                nextEligibleDate: Date().addingTimeInterval(9 * 24 * 60 * 60),
                onGenerate: { _ in }
            )
            .previewDisplayName("Cooling down")

            AnalysisReportView(
                report: sample,
                canGenerateNewReport: true,
                nextEligibleDate: nil,
                onGenerate: { _ in }
            )
            .preferredColorScheme(.dark)
            .previewDisplayName("Dark")
        }
    }
}
