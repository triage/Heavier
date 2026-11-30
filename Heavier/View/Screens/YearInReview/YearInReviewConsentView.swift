//
//  YearInReviewConsentView.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import SwiftUI

/// The first page of the Year in Review, shown on launch: a title card and the
/// consent to send this year's lifts to the server.
///
/// Consent is moving past this page — tapping the arrow or swiping down —
/// which is what starts the upload. Closing instead sends nothing.
struct YearInReviewConsentView: View {

    let year: Int
    /// True when a review was already built: nothing will be uploaded, so the
    /// consent copy is replaced with a plain "swipe to see it".
    let isAlreadyBuilt: Bool
    let onContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    private enum Constants {
        /// Mesh is 3×3; only the center point drifts.
        static let meshWidth = 3
        static let meshHeight = 3
        /// How far, in unit space, the mesh's center wanders.
        static let meshDrift: Float = 0.18
        /// Unit-space middle of the mesh.
        static let meshCenter: Float = 0.5
        /// The center's vertical drift runs at a different rate from its
        /// horizontal one, so its path never quite repeats.
        static let meshVerticalRate: Double = 0.8
        /// Seconds per radian of the mesh's drift. Slow, so it reads as a
        /// breathing background rather than motion competing with the text.
        static let meshPeriod: Double = 2.5
        /// How far the floating symbols bob, in points.
        static let floatAmplitude: CGFloat = 14
        /// Seconds per radian of the symbols' bob.
        static let floatPeriod: Double = 1.6
        static let floatingSymbolSize: CGFloat = 44
        static let floatingSymbolOpacity: Double = 0.35
        /// Delay between the title lines arriving.
        static let titleStagger: TimeInterval = 0.18
        static let titleYearSize: CGFloat = 110
        /// The symbols grow from this scale as the card appears.
        static let floatingSymbolInitialScale: CGFloat = 0.2
        static let arrowSize: CGFloat = 28
        /// The translucent disc behind the arrow.
        static let arrowBackgroundOpacity: Double = 0.18
        static let arrowPadding: CGFloat = 18
        static let arrowBottomInset: CGFloat = 60
        static let consentMaxWidth: CGFloat = 420
    }

    /// A decorative symbol scattered across the card.
    private struct FloatingSymbol: Identifiable {
        let name: String
        /// Position in unit space.
        let horizontal: CGFloat
        let vertical: CGFloat
        /// Offset into the bob cycle, so the symbols don't move in unison.
        let phase: Double

        var id: String { name }
    }

    private static let floatingSymbols: [FloatingSymbol] = [
        .init(name: "dumbbell.fill", horizontal: 0.18, vertical: 0.14, phase: 0.0),
        .init(name: "trophy.fill", horizontal: 0.82, vertical: 0.20, phase: 1.3),
        .init(name: "flame.fill", horizontal: 0.12, vertical: 0.62, phase: 2.4),
        .init(name: "figure.strengthtraining.traditional", horizontal: 0.86, vertical: 0.58, phase: 3.7),
        .init(name: "medal.fill", horizontal: 0.55, vertical: 0.08, phase: 5.1)
    ]

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                background(time: time)
                floatingSymbols(time: time)
                content
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: YearInReviewLayout.entranceDuration)) {
                hasAppeared = true
            }
        }
    }

    // MARK: - Layers

    private func background(time: TimeInterval) -> some View {
        let drift = Constants.meshDrift
        let phase = time / Constants.meshPeriod
        let center = SIMD2<Float>(
            Constants.meshCenter + drift * Float(sin(phase)),
            Constants.meshCenter + drift * Float(cos(phase * Constants.meshVerticalRate))
        )
        return MeshGradient(
            width: Constants.meshWidth,
            height: Constants.meshHeight,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], center, [1, 0.5],
                [0, 1], [0.5, 1], [1, 1]
            ],
            colors: [
                YearInReviewPalette.grape.top, YearInReviewPalette.rose.top, YearInReviewPalette.sunset.top,
                YearInReviewPalette.grape.bottom, YearInReviewPalette.ember.top, YearInReviewPalette.rose.bottom,
                YearInReviewPalette.midnight.bottom, YearInReviewPalette.grape.bottom, YearInReviewPalette.ember.bottom
            ]
        )
    }

    private func floatingSymbols(time: TimeInterval) -> some View {
        GeometryReader { proxy in
            ForEach(Self.floatingSymbols) { symbol in
                Image(systemName: symbol.name)
                    .font(.system(size: Constants.floatingSymbolSize, weight: .bold))
                    .foregroundStyle(.white.opacity(Constants.floatingSymbolOpacity))
                    .position(
                        x: proxy.size.width * symbol.horizontal,
                        y: proxy.size.height * symbol.vertical
                            + Constants.floatAmplitude * CGFloat(sin(time / Constants.floatPeriod + symbol.phase))
                    )
                    .scaleEffect(hasAppeared ? 1 : Constants.floatingSymbolInitialScale)
                    .opacity(hasAppeared ? 1 : 0)
            }
        }
        .accessibilityHidden(true)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: YearInReviewLayout.blockSpacing) {
            Spacer()

            Text("Your year in Heavier", comment: "Year in Review - title card, shown above the year in large type")
                .sfDisplay(.bold, size: YearInReviewLayout.titleSize)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(Arrival(hasAppeared: hasAppeared, delay: 0))

            // A year is a label, not a quantity: no grouping separator.
            Text(verbatim: String(year))
                .sfDisplay(.black, size: Constants.titleYearSize)
                .lineLimit(1)
                .minimumScaleFactor(YearInReviewLayout.heroMinimumScale)
                .modifier(Arrival(hasAppeared: hasAppeared, delay: Constants.titleStagger))

            Group {
                if isAlreadyBuilt {
                    Text("Your year is ready. Swipe up to relive it.",
                         comment: "Year in Review - title card, review already built")
                } else {
                    // One literal on purpose: `Text` localizes only a string
                    // literal (joining with `+` makes it a plain `String`, which
                    // doesn't compile here), and it must match the catalog key.
                    // swiftlint:disable:next line_length
                    Text("A look back at every rep you logged this year. To build it, Heavier sends this year's lifts to our server. They're deleted as soon as your review is ready.",
                         comment: "Year in Review - consent copy shown before uploading the year's lifts")
                }
            }
            .yearInReviewBody()
            .frame(maxWidth: Constants.consentMaxWidth, alignment: .leading)
            .padding(.top, YearInReviewLayout.blockSpacing)
            .modifier(Arrival(hasAppeared: hasAppeared, delay: Constants.titleStagger * 2))

            Spacer()
            Spacer()
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, YearInReviewLayout.horizontalInset)
        .overlay(alignment: .bottom) {
            continueArrow
        }
    }

    private var continueArrow: some View {
        Button(action: onContinue) {
            Image(systemName: "chevron.down")
                .font(.system(size: Constants.arrowSize, weight: .heavy))
                .foregroundStyle(.white)
                .padding(Constants.arrowPadding)
                .background(.white.opacity(Constants.arrowBackgroundOpacity), in: Circle())
                .symbolEffect(.bounce.down, options: reduceMotion ? .nonRepeating : .repeating, value: hasAppeared)
        }
        .padding(.bottom, Constants.arrowBottomInset)
        .accessibilityLabel(arrowAccessibilityLabel)
        .modifier(Arrival(hasAppeared: hasAppeared, delay: Constants.titleStagger * 3))
    }
}

extension YearInReviewConsentView {
    private var arrowAccessibilityLabel: Text {
        if isAlreadyBuilt {
            return Text("See my Year in Review",
                        comment: "Year in Review - accessibility label of the continue arrow, review already built")
        }
        return Text(
            "Agree and build my Year in Review",
            comment: "Year in Review - accessibility label of the continue arrow; tapping it consents to the upload"
        )
    }
}

/// Fades and lifts a line into place, after `delay`.
private struct Arrival: ViewModifier {
    let hasAppeared: Bool
    let delay: TimeInterval

    func body(content: Content) -> some View {
        content
            .opacity(hasAppeared ? 1 : 0)
            .offset(y: hasAppeared ? 0 : YearInReviewLayout.entranceOffset)
            .animation(.spring(duration: YearInReviewLayout.entranceDuration).delay(delay), value: hasAppeared)
    }
}

#Preview("Consent") {
    YearInReviewConsentView(year: 2026, isAlreadyBuilt: false) {}
}

#Preview("Already built") {
    YearInReviewConsentView(year: 2026, isAlreadyBuilt: true) {}
}
