//
//  WorkoutSummaryView.swift
//  Heavier
//
//  Created by Claude on 2026-01-30.
//

import SwiftUI
import MarkdownUI
import ConfettiSwiftUI

public struct WorkoutSummaryView: View {
    @StateObject private var summaryService: WorkoutSummaryService
    @Environment(\.dismiss) private var dismiss

    private let targetDate: Date
    /// Held here so the details stay open when the AI summary arrives
    @State private var showsMuscleDetails = false

    /// The day summary cards belong to today's workout; a past day shows them on its own screen
    private var showsDaySummary: Bool {
        Calendar.current.isDateInToday(targetDate)
    }

    public init(date: Date? = nil) {
        let resolvedDate = date ?? Date()
        self.targetDate = resolvedDate
        _summaryService = StateObject(wrappedValue: WorkoutSummaryService(date: date))
    }

    public var body: some View {
        NavigationView {
            content
                .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            await summaryService.fetchSummary()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch summaryService.state {
        case .idle, .loading:
            belowDaySummary(loadingView)
        case .ready:
            if let summary = summaryService.summary {
                WorkoutSummaryViewContent(
                    date: targetDate,
                    summary: summary,
                    showsMuscleDetails: showsDaySummary ? $showsMuscleDetails : nil,
                    onSettingsChanged: {
                    // Clear cache and refetch summary
                    WorkoutSummaryService.clearCache(for: targetDate)
                    Task {
                        await summaryService.fetchSummary()
                    }
                })
            } else {
                belowDaySummary(errorView("No summary available"))
            }
        case .error(let message):
            belowDaySummary(errorView(message))
        }
    }

    /// The day summary needs no network, so it shows while the AI summary loads or fails
    @ViewBuilder
    private func belowDaySummary(_ status: some View) -> some View {
        if showsDaySummary {
            ScrollView {
                VStack(spacing: Theme.Spacing.large) {
                    DaySummaryForDate(date: targetDate, showsMuscleDetails: $showsMuscleDetails)
                        .padding(.horizontal)
                    status
                }
            }
        } else {
            status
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

public struct WorkoutSummaryViewContent: View {
    public let date: Date
    public let summary: String

    /// Callback invoked when settings change and cache should be invalidated
    public var onSettingsChanged: (() -> Void)?

    /// Non-nil to show the day summary cards above the AI summary
    private let showsMuscleDetails: Binding<Bool>?

    @State private var confettiCounter: Int = 0
    @State private var showSettings = false
    @State private var initialGoal: Settings.Goal?
    @State private var initialUserNotes: String?

    public init(
        date: Date,
        summary: String,
        showsMuscleDetails: Binding<Bool>? = nil,
        onSettingsChanged: (() -> Void)? = nil
    ) {
        self.date = date
        self.summary = summary
        self.showsMuscleDetails = showsMuscleDetails
        self.onSettingsChanged = onSettingsChanged
    }
    
    enum Confetti {
        static let radius = 400.0
        static let duration = 2.0
    }
    
    func startConfetti() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        
        confettiCounter = 300
        withAnimation(.easeOut(duration: Confetti.duration)) {
            confettiCounter = 0
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            // Date header
            Text(date, format: .dateTime.month(.wide).day().year())
                .sfDisplay(.bold, size: Theme.Font.Size.large)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal)
                .padding(.top)

            ScrollView {
                if let showsMuscleDetails {
                    DaySummaryForDate(date: date, showsMuscleDetails: showsMuscleDetails)
                        .padding(.horizontal)
                }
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

            // Improve Analysis button
            Button(action: {
                initialGoal = Settings.shared.goal
                initialUserNotes = Settings.shared.userNotes
                showSettings = true
            }) {
                HStack {
                    Image(systemName: "wand.and.sparkles")
                    Text("Improve Analysis", comment: "Button to open settings to improve analysis")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.medium)
                .background(Color(.systemGray6))
                .foregroundColor(.primary)
                .cornerRadius(Theme.Spacing.medium)
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .confettiCannon(
            counter: $confettiCounter,
            num: 50,
            rainHeight: 600,
            openingAngle: .degrees(0),
            closingAngle: .degrees(180),
            radius: Confetti.radius
        )
        .onAppear {
            startConfetti()
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            // Check if goal or userNotes changed
            let goalChanged = initialGoal != Settings.shared.goal
            let notesChanged = initialUserNotes != Settings.shared.userNotes

            if goalChanged || notesChanged {
                onSettingsChanged?()
            }
        }) {
            SettingsView()
        }
    }
}

// MARK: - Previews
struct WorkoutSummaryView_Previews: PreviewProvider {
    static let sampleSummary = """
    Great session today! You focused on upper body pushing movements with solid volume across the board.

    *Workout Breakdown:*

    • **Bench Press**: 4 sets of 8 reps at 185 lbs — strong performance with consistent form. You maintained the same weight as last week while adding an extra set, which shows good progressive overload.

    • **Overhead Press**: 3 sets of 10 reps at 95 lbs — excellent stability and control. Your press has been steadily improving over the past month.

    • **Dips**: 3 sets of 12 reps (bodyweight) — nice work on hitting higher reps. Consider adding weight next session if these felt too easy.

    • **Tricep Pushdowns**: 3 sets of 15 reps at 50 lbs — good isolation work to finish the session.

    *Key Observations:*

    Your total pressing volume this week is up *12% compared to last week*, which aligns well with your hypertrophy goals. Form notes from your last session showed you maintaining proper shoulder positioning throughout the movements.

    *Recommendations for Next Session:*

    1. **Bench Press**: Try increasing to 190 lbs for your working sets. If you can hit 4×8 with good form, you're ready for this jump.

    2. **Add Horizontal Pulling**: Your pressing volume is strong, but I noticed you haven't done any rowing movements in 4 days. Consider adding *barbell rows* or *cable rows* tomorrow to maintain balance and shoulder health.

    3. **Recovery Focus**: You've trained 4 days this week with minimal rest days. Plan for an active recovery session or complete rest tomorrow to ensure your next workout is at full capacity.

    4. **Dip Progression**: Start the next pressing day with *weighted dips* using 10-15 lbs to keep challenging yourself.

    *Overall Assessment:*

    You're on track with your goals. Your consistency over the past two weeks has been excellent, and your progressive overload strategy is working. Keep prioritizing sleep and nutrition to support this training volume.

    Solid work — keep it up! 💪
    """

    static var previews: some View {
        Group {
            let sampleDate = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 30))!

            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummary)
                .previewDisplayName("Default")

            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummary)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark Mode")
        }
    }
}
