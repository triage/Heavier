import SwiftUI
import MarkdownUI

public struct WorkoutTrendsView: View {
    public let date: Date
    public let trendsText: String

    /// Callback invoked when settings change and cache should be invalidated
    public var onSettingsChanged: (() -> Void)?

    @State private var showSettings = false
    @State private var initialGoal: Settings.Goal?
    @State private var initialUserNotes: String?

    public init(date: Date, trendsText: String, onSettingsChanged: (() -> Void)? = nil) {
        self.date = date
        self.trendsText = trendsText
        self.onSettingsChanged = onSettingsChanged
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(date, format: .dateTime.month(.wide).day().year())
                .sfDisplay(.bold, size: Theme.Font.Size.large)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal)
                .padding(.top)

            ScrollView {
                Markdown(trendsText)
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
                    Image(systemName: "slider.horizontal.3")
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
struct WorkoutTrendsView_Previews: PreviewProvider {
    static let sampleText = """
    Over the past two weeks you've steadily increased volume on pressing movements, but *horizontal pulling has lagged behind*.

    *Highlights:*
    
    • Bench press: good progressive overload — you hit 3 sets of 8 at 185 lbs two sessions ago and maintained volume since.
    
    • Rows: volume decreased last week; consider adding an extra back set to keep balance.

    *Recommendations:*
    1) Add 1–2 sets of rowing or face pulls at the end of your pressing day.
    
    2) If you felt fatigued in the final sets, drop 5–10% of the working weight next session and focus on crisp form.
    
    3) Maintain weekly volume for legs; consider swapping one heavy day for a volume-focused session.

    Recovery notes: sleep and hydration have a strong correlation with recent dips in performance — prioritize 7–8 hours of sleep.

    Keep it up — small, consistent wins add up.
    
    *Recommendations:*
    1) Add 1–2 sets of rowing or face pulls at the end of your pressing day.
    
    2) If you felt fatigued in the final sets, drop 5–10% of the working weight next session and focus on crisp form.
    
    3) Maintain weekly volume for legs; consider swapping one heavy day for a volume-focused session.

    Recovery notes: sleep and hydration have a strong correlation with recent dips in performance — prioritize 7–8 hours of sleep.

    Keep it up — small, consistent wins add up.
    """

    static var previews: some View {
        Group {
            let sampleDate = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 3))!

            WorkoutTrendsView(date: sampleDate, trendsText: sampleText)
                .previewDisplayName("Default")

            WorkoutTrendsView(date: sampleDate, trendsText: sampleText)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark Mode")
        }
        .previewLayout(.sizeThatFits)
    }
}
