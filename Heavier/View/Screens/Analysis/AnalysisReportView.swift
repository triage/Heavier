//
//  AnalysisReportView.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import SwiftUI
import MarkdownUI

/// The finished report.
///
/// The worker's system prompt restricts it to headings, bold, and bullet lists,
/// so this only has to render that much — no tables, no code blocks.
struct AnalysisReportView: View {

    private enum Constants {
        /// Corner radius of the footer button, matching the empty state.
        static let buttonCornerRadius: CGFloat = Theme.Spacing.medium * 2.0
    }

    let report: String
    let onRegenerate: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Markdown(report)
                    .markdownTextStyle(\.strong) {
                        FontWeight(.bold)
                    }
                    .padding(.horizontal, Theme.Spacing.edgesDefault)
                    .padding(.vertical, Theme.Spacing.large)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: onRegenerate) {
                HStack {
                    Image(systemName: "arrow.clockwise")
                    Text("New analysis")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
                }
                .padding(Theme.Spacing.medium)
                .frame(maxWidth: .infinity)
                .foregroundColor(Color(.textInverse))
                .background(Color(.accent))
                .cornerRadius(Constants.buttonCornerRadius)
            }
            .padding(.horizontal, Theme.Spacing.edgesDefault)
            .padding(.bottom, Theme.Spacing.large)
        }
        .background(Color(.systemBackground))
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
            AnalysisReportView(report: sample, onRegenerate: {})
                .previewDisplayName("Light")

            AnalysisReportView(report: sample, onRegenerate: {})
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark")
        }
    }
}
