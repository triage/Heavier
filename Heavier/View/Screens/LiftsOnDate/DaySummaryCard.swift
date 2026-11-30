//
//  DaySummaryCard.swift
//  Heavier
//

import Charts
import SwiftUI

/// The day at a glance: a movement-type donut beside the day's totals.
struct DaySummaryCard: View {
    let summary: DaySummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Constants {
        /// Large enough to hold a type name in its hole, small enough that the exercise list stays in view
        static let donutSize: CGFloat = 112.0
        /// Hole size relative to the donut, leaving room for the center label
        static let donutInnerRatio: CGFloat = 0.7
        /// Gap between slices so neighbouring colors stay distinct
        static let donutSliceGap: CGFloat = 1.5
        /// Fades the secondary color so "Other" reads as a neutral gray
        static let otherSliceOpacity = 0.5
        /// Lets long translated type names shrink to fit the donut's hole
        static let centerMinimumScale: CGFloat = 0.4
        /// The donut doesn't grow with the text size, so its label stops growing here
        static let centerMaxTypeSize = DynamicTypeSize.xxLarge
        /// Share of the hole the label may span, keeping wide names clear of the ring
        static let centerWidthRatio: CGFloat = 0.85
        /// Converts a fraction to the whole percent shown, to hide changes that would read as 0%
        static let percentScale = 100.0
    }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.large) {
            donut
            VStack(alignment: .leading, spacing: Theme.Spacing.smallPlus) {
                line(counts)
                line(repsAndVolume)
                volumeChange
                newBests
            }
        }
        .padding(.vertical, Theme.Spacing.medium)
    }

    private var donut: some View {
        Chart(summary.movementTypeSlices, id: \.movementType) { slice in
            SectorMark(
                angle: .value(String(localized: "Sets"), slice.sets),
                innerRadius: .ratio(Constants.donutInnerRatio),
                angularInset: Constants.donutSliceGap
            )
            .foregroundStyle(color(for: slice.movementType))
        }
        .chartBackground { _ in
            VStack(spacing: 0) {
                Text(name(of: summary.primaryMovementType ?? .unknown))
                    .modifier(centerFont(size: Theme.Font.Size.mediumPlus))
                if otherTypeCount > 0 {
                    Text(String(localized: "+ \(otherTypeCount) more"))
                        .modifier(centerFont(size: Theme.Font.Size.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(Constants.centerMinimumScale)
            .frame(width: Constants.donutSize * Constants.donutInnerRatio * Constants.centerWidthRatio)
        }
        .frame(width: Constants.donutSize, height: Constants.donutSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(donutAccessibilityLabel)
    }

    /// Like `sfCompactDisplay`, but capped: the full text is still in the donut's VoiceOver label
    private func centerFont(size: CGFloat) -> Theme.Font.SFCompactDisplay {
        let category = UIContentSizeCategory(min(dynamicTypeSize, Constants.centerMaxTypeSize))
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        return Theme.Font.SFCompactDisplay(
            variation: .medium,
            size: UIFontMetrics.default.scaledValue(for: size, compatibleWith: traits)
        )
    }

    /// Movement types trained besides the primary one; "Other" doesn't count
    private var otherTypeCount: Int {
        max(summary.movementTypeSlices.filter { $0.movementType != .unknown }.count - 1, 0)
    }

    private var counts: String {
        [
            String(localized: "\(summary.exerciseCount) exercises"),
            String(localized: "\(summary.setCount) sets")
        ].joined(separator: " · ")
    }

    private var repsAndVolume: String {
        var parts = [String(localized: "\(summary.repCount) reps")]
        let volume = NSNumber(value: Lift.localize(weight: summary.volumeKg))
        if summary.volumeKg > 0, let formatted = Lift.weightsFormatter.string(from: volume) {
            parts.append("\(formatted) \(Settings.shared.units.label)")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var volumeChange: some View {
        if let change = summary.volumeChangeVsLastSimilar,
           let type = summary.primaryMovementType,
           (change * Constants.percentScale).rounded() != 0 {
            let percent = change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))
            line(
                String(localized: "\(percent) vs last \(name(of: type)) day"),
                systemImage: change > 0 ? "arrow.up" : "arrow.down"
            )
            .foregroundStyle(change > 0 ? Color.green : Color.secondary)
        }
    }

    @ViewBuilder private var newBests: some View {
        if summary.newBestCount > 0 {
            line(String(localized: "\(summary.newBestCount) new bests"), systemImage: "trophy")
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
    }

    /// Not a `Label`: inside a `List` it pushes the icon and text far apart
    private func line(_ text: String, systemImage: String) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            line(text)
        }
    }

    private var donutAccessibilityLabel: String {
        ListFormatter.localizedString(byJoining: summary.movementTypeSlices.map {
            String(localized: "\(name(of: $0.movementType)), \($0.sets) sets")
        })
    }

    private func name(of movementType: MovementType) -> String {
        movementType.localizedDescription ?? String(localized: "Other")
    }

    private func color(for movementType: MovementType) -> Color {
        movementType == .unknown
            ? Color.secondary.opacity(Constants.otherSliceOpacity)
            : movementType.color
    }
}

#Preview("Legs and core, up, 2 bests") {
    List {
        DaySummaryCard(summary: DaySummary(
            exerciseCount: 4,
            setCount: 17,
            repCount: 112,
            volumeKg: 5400,
            movementTypeSlices: [
                MovementTypeSlice(movementType: .legs, sets: 14),
                MovementTypeSlice(movementType: .core, sets: 3)
            ],
            primaryMovementType: .legs,
            volumeChangeVsLastSimilar: 0.08,
            newBestCount: 2,
            muscleSets: [],
            missedMuscles: []
        ))
        .listRowSeparator(.hidden)
    }
    .listStyle(.plain)
}

#Preview("Bodyweight core, no comparison") {
    List {
        DaySummaryCard(summary: DaySummary(
            exerciseCount: 1,
            setCount: 3,
            repCount: 30,
            volumeKg: 0,
            movementTypeSlices: [MovementTypeSlice(movementType: .core, sets: 3)],
            primaryMovementType: .core,
            volumeChangeVsLastSimilar: nil,
            newBestCount: 0,
            muscleSets: [],
            missedMuscles: []
        ))
        .listRowSeparator(.hidden)
    }
    .listStyle(.plain)
}
