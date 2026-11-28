//
//  DayMusclesCard.swift
//  Heavier
//

import SwiftUI

/// Which muscles the day hit and missed, expanding to the sets each one got.
struct DayMusclesCard: View {
    let muscleSets: [MuscleSets]
    let missedMuscles: [Muscle]
    @Binding var showsDetails: Bool

    private enum Constants {
        /// Faint enough that the chip's text stays readable in light and dark
        static let chipFillOpacity = 0.18
        /// Room around a chip's text without making chips look like buttons
        static let chipVerticalPadding: CGFloat = 5.0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            Text("Muscles")
                .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
                .foregroundStyle(.secondary)
            FlowLayout(spacing: Theme.Spacing.smallPlus, alignment: .leading) {
                ForEach(muscleSets, id: \.muscle) { entry in
                    chip(entry.muscle, systemImage: "checkmark.circle.fill", color: .green)
                        .accessibilityLabel(String(localized: "\(entry.muscle.localizedName), trained"))
                }
                ForEach(missedMuscles, id: \.self) { muscle in
                    chip(muscle, systemImage: "circle", color: .orange)
                        .accessibilityLabel(String(localized: "\(muscle.localizedName), not trained"))
                }
            }
            Button {
                withAnimation {
                    showsDetails.toggle()
                }
            } label: {
                HStack(spacing: Theme.Spacing.small) {
                    Text(showsDetails ? String(localized: "Hide details") : String(localized: "Show details"))
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
                    Image(systemName: showsDetails ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                }
            }
            // Keeps the tap on the button: a plain button in a `List` row takes the whole row
            .buttonStyle(.borderless)
            if showsDetails {
                details
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.Spacing.medium)
    }

    private func chip(_ muscle: Muscle, systemImage: String, color: Color) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
            Text(muscle.localizedName)
                .sfCompactDisplay(.medium, size: Theme.Font.Size.medium)
        }
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Constants.chipVerticalPadding)
        .background(color.opacity(Constants.chipFillOpacity), in: Capsule())
        .accessibilityElement(children: .ignore)
    }

    /// Bars are relative to the day's most worked muscle, which `muscleSets` lists first
    private var details: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.smallPlus) {
            ForEach(muscleSets, id: \.muscle) { entry in
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    HStack {
                        Text(entry.muscle.localizedName)
                        Spacer()
                        Text(String(localized: "\(entry.sets) sets"))
                            .foregroundStyle(.secondary)
                    }
                    .sfCompactDisplay(.medium, size: Theme.Font.Size.medium)
                    ProgressView(value: Double(entry.sets), total: Double(max(muscleSets.first?.sets ?? 1, 1)))
                        .tint(.green)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

#Preview("Legs, inner thighs and calves missed") {
    @Previewable @State var showsDetails = true
    List {
        DayMusclesCard(
            muscleSets: [MuscleSets(muscle: .glutes, sets: 8), MuscleSets(muscle: .quads, sets: 5)],
            missedMuscles: [.hamstrings, .adductors, .calves],
            showsDetails: $showsDetails
        )
    }
    .listStyle(.plain)
}
