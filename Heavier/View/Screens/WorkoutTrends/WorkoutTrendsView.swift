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
        Markdown(trendsText)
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
    p
    • Rows: volume decreased last week; consider adding an extra back set to keep balance.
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
