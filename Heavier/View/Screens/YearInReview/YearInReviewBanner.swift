//
//  YearInReviewBanner.swift
//  Heavier
//
//  Created by Claude on 2026-11-30.
//

import SwiftUI

/// The entry point to the Year in Review at the top of the Analysis screen,
/// shown while a review is on offer (December and January, with enough
/// training that year).
struct YearInReviewBanner: View {

    let year: Int
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Flipped on appear to start the gift's wiggle.
    @State private var hasAppeared = false

    private enum Constants {
        static let cornerRadius: CGFloat = 18
        static let iconSize: CGFloat = 26
        static let titleSize: CGFloat = 17
        static let subtitleSize: CGFloat = 14
        static let padding: CGFloat = 14
        static let textSpacing: CGFloat = 2
        /// Seconds between the gift's wiggles: enough to catch the eye, not
        /// enough to nag on a screen the user came to for something else.
        static let wiggleInterval: TimeInterval = 4
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: Constants.padding) {
                Image(systemName: "gift.fill")
                    .font(.system(size: Constants.iconSize, weight: .bold))
                    .foregroundStyle(YearInReviewPalette.accent)
                    .symbolEffect(
                        .wiggle,
                        options: reduceMotion ? .nonRepeating : .repeat(.periodic(delay: Constants.wiggleInterval)),
                        value: hasAppeared
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Constants.textSpacing) {
                    // A year is a label, not a quantity: no grouping separator.
                    Text("Your \(String(year)) Year in Review is here",
                         comment: "Analysis screen banner; the argument is a year, e.g. 2026")
                        .sfDisplay(.bold, size: Constants.titleSize)
                    Text("Relive your year of lifting", comment: "Analysis screen banner subtitle")
                        .sfDisplay(.medium, size: Constants.subtitleSize)
                        .opacity(YearInReviewLayout.secondaryTextOpacity)
                }
                .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: Constants.subtitleSize, weight: .bold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(Constants.padding)
            .background(
                YearInReviewPalette.grape.linear,
                in: RoundedRectangle(cornerRadius: Constants.cornerRadius, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onAppear { hasAppeared = true }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

#Preview("Banner") {
    YearInReviewBanner(year: 2026) {}
        .padding()
}

#Preview("Banner, German") {
    YearInReviewBanner(year: 2026) {}
        .padding()
        .environment(\.locale, Locale(identifier: "de"))
}
