//
//  WorkoutSummaryView.swift
//  Heavier
//
//  Created by Claude on 2026-01-30.
//

import SwiftUI
import MarkdownUI

public struct WorkoutSummaryView: View {
    @StateObject private var summaryService = WorkoutSummaryService()
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationView {
            content
                .navigationTitle(String(localized: "Today's Workout"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: { dismiss() }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
        }
        .task {
            await summaryService.fetchSummary()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch summaryService.state {
        case .idle, .loading:
            loadingView
        case .ready:
            if let summary = summaryService.summary {
                summaryContentView(summary)
            } else {
                errorView("No summary available")
            }
        case .error(let message):
            errorView(message)
        }
    }

    private var loadingView: some View {
        VStack(spacing: Theme.Spacing.large) {
            ProgressView()
                .scaleEffect(1.5)
                .padding(.bottom, Theme.Spacing.medium)

            Text("Your AI coach is reviewing your workout...")
                .sfCompactDisplay(.medium, size: 16)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private func summaryContentView(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            // Date header
            Text(Date(), format: .dateTime.month(.wide).day().year())
                .sfDisplay(.bold, size: Theme.Font.Size.large)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal)
                .padding(.top)

            ScrollView {
                Markdown(summary)
                    .padding(.horizontal)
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
            }
        }
        .background(Color(.systemBackground))
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: Theme.Spacing.large) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text(message)
                .sfCompactDisplay(.medium, size: 16)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.edgesDefault)

            Button(action: {
                Task {
                    await summaryService.fetchSummary()
                }
            }) {
                Text("Try Again")
                    .sfCompactDisplay(.medium, size: 16)
                    .padding(.horizontal, Theme.Spacing.large)
                    .padding(.vertical, Theme.Spacing.medium)
                    .background(Color(.accent))
                    .foregroundColor(.white)
                    .cornerRadius(Theme.Spacing.medium)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

// MARK: - Previews
struct WorkoutSummaryView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            WorkoutSummaryView()
                .previewDisplayName("Default")

            WorkoutSummaryView()
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark Mode")
        }
    }
}
