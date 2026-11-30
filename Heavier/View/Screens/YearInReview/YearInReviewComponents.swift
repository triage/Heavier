//
//  YearInReviewComponents.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import SwiftUI

// MARK: - Palette

/// Each slide gets its own bold two-color gradient, in the spirit of a
/// music-streaming recap. White text sits on all of them, so every pair is dark
/// enough at its lighter end to keep contrast.
enum YearInReviewPalette {

    struct Gradient {
        let top: Color
        let bottom: Color

        var linear: LinearGradient {
            LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    static let ember = Gradient(
        top: Color(red: 0.94, green: 0.33, blue: 0.20), bottom: Color(red: 0.55, green: 0.06, blue: 0.27))
    static let ocean = Gradient(
        top: Color(red: 0.10, green: 0.45, blue: 0.85), bottom: Color(red: 0.06, green: 0.12, blue: 0.40))
    static let forest = Gradient(
        top: Color(red: 0.11, green: 0.62, blue: 0.42), bottom: Color(red: 0.03, green: 0.24, blue: 0.22))
    static let grape = Gradient(
        top: Color(red: 0.55, green: 0.27, blue: 0.90), bottom: Color(red: 0.20, green: 0.07, blue: 0.45))
    static let sunset = Gradient(
        top: Color(red: 0.96, green: 0.55, blue: 0.13), bottom: Color(red: 0.78, green: 0.16, blue: 0.36))
    static let midnight = Gradient(
        top: Color(red: 0.18, green: 0.20, blue: 0.32), bottom: Color(red: 0.04, green: 0.04, blue: 0.10))
    static let lagoon = Gradient(
        top: Color(red: 0.04, green: 0.66, blue: 0.72), bottom: Color(red: 0.05, green: 0.25, blue: 0.47))
    static let gold = Gradient(
        top: Color(red: 0.85, green: 0.62, blue: 0.10), bottom: Color(red: 0.47, green: 0.25, blue: 0.05))
    static let indigo = Gradient(
        top: Color(red: 0.33, green: 0.30, blue: 0.95), bottom: Color(red: 0.10, green: 0.06, blue: 0.38))
    static let rose = Gradient(
        top: Color(red: 0.93, green: 0.29, blue: 0.56), bottom: Color(red: 0.38, green: 0.08, blue: 0.40))

    /// Bars and accents that need to stand out against any of the gradients.
    static let accent = Color(red: 0.80, green: 1.00, blue: 0.35)
}

// MARK: - Layout

enum YearInReviewLayout {
    /// The pager ignores the safe area so gradients run edge to edge; content
    /// is kept clear of the status bar, close button, and home indicator by this.
    static let verticalInset: CGFloat = 110
    static let horizontalInset: CGFloat = 28
    /// The headline figure on a stat slide.
    static let heroSize: CGFloat = 96
    static let titleSize: CGFloat = 40
    /// Supporting text beside a headline, on a gradient.
    static let secondaryTextOpacity: Double = 0.85
    /// Persona title and the final headline: bigger than a title, smaller than a figure.
    static let displaySize: CGFloat = 52
    static let subtitleSize: CGFloat = 28
    static let buttonHorizontalPadding: CGFloat = 42
    static let eyebrowSize: CGFloat = 20
    static let bodySize: CGFloat = 18
    /// Smallest the hero figure may shrink to fit one line, as a fraction of
    /// `heroSize`. Large volumes in pounds run to eight or nine digits.
    static let heroMinimumScale: CGFloat = 0.35
    /// Smallest a one-line headline may shrink to, as a fraction of its size.
    /// Lower than the figures' because translations run much longer than the
    /// English: "Congratulations!" is "Herzlichen Glückwunsch!" in German.
    static let headlineMinimumScale: CGFloat = 0.3
    static let blockSpacing: CGFloat = 14
    /// How long a slide's contents take to arrive once it's on screen.
    static let entranceDuration: TimeInterval = 0.7
    /// How long a counting figure takes to reach its value.
    static let countDuration: TimeInterval = 1.4
    /// Delay between successive rows arriving in a list slide.
    static let rowStagger: TimeInterval = 0.12
    /// How far content travels upward as it fades in.
    static let entranceOffset: CGFloat = 24
}

// MARK: - Slide scaffold

/// The shared frame of every slide: gradient, a large decorative symbol, and
/// content that slides up into place the first time the slide is on screen.
struct YearInReviewSlide<Content: View>: View {

    let gradient: YearInReviewPalette.Gradient
    let symbol: String
    let isActive: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    private enum Constants {
        /// The decorative symbol, bleeding off the bottom-trailing corner.
        static var symbolSize: CGFloat { 260 }
        static var symbolOpacity: Double { 0.12 }
        static var symbolOffset: CGSize { CGSize(width: 70, height: 40) }
        static var symbolRotation: Angle { .degrees(-12) }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            gradient.linear

            Image(systemName: symbol)
                .font(.system(size: Constants.symbolSize, weight: .black))
                .foregroundStyle(.white.opacity(Constants.symbolOpacity))
                .rotationEffect(hasAppeared ? Constants.symbolRotation : .zero)
                .offset(Constants.symbolOffset)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: YearInReviewLayout.blockSpacing) {
                Spacer(minLength: 0)
                content()
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, YearInReviewLayout.horizontalInset)
            .padding(.vertical, YearInReviewLayout.verticalInset)
            .opacity(hasAppeared ? 1 : 0)
            .offset(y: hasAppeared ? 0 : YearInReviewLayout.entranceOffset)
        }
        .clipped()
        .onAppear(perform: arriveIfActive)
        .onChange(of: isActive) { _, _ in arriveIfActive() }
    }

    private func arriveIfActive() {
        guard isActive, !hasAppeared else {
            return
        }
        withAnimation(reduceMotion ? nil : .spring(duration: YearInReviewLayout.entranceDuration)) {
            hasAppeared = true
        }
    }
}

// MARK: - Text

extension View {
    /// The small line above a slide's figure: "This year you trained on".
    func yearInReviewEyebrow() -> some View {
        self.sfDisplay(.bold, size: YearInReviewLayout.eyebrowSize)
            .opacity(0.85)
    }

    /// Supporting copy under a figure.
    func yearInReviewBody() -> some View {
        self.sfDisplay(.medium, size: YearInReviewLayout.bodySize)
            .opacity(0.9)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Counting figure

/// A figure that counts up from zero the first time its slide is on screen.
///
/// An `Animatable` modifier rather than a `.numericText` content transition,
/// so the number genuinely passes through every value on the way rather than
/// rolling straight from "0" to the result.
struct CountingFigure: View {

    let value: Double
    let isActive: Bool
    let format: (Double) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed: Double = 0

    var body: some View {
        CountingText(value: displayed, format: format)
            .accessibilityElement()
            .accessibilityLabel(format(value))
            .onAppear(perform: countIfActive)
            .onChange(of: isActive) { _, _ in countIfActive() }
    }

    private func countIfActive() {
        guard isActive, displayed != value else {
            return
        }
        if reduceMotion {
            displayed = value
            return
        }
        withAnimation(.easeOut(duration: YearInReviewLayout.countDuration)) {
            displayed = value
        }
    }
}

/// SwiftUI interpolates `animatableData` frame by frame, so the text is
/// re-rendered with every intermediate value.
private struct CountingText: View, Animatable {

    var value: Double
    let format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(format(value))
            .sfDisplay(.black, size: YearInReviewLayout.heroSize)
            .lineLimit(1)
            .minimumScaleFactor(YearInReviewLayout.heroMinimumScale)
            .monospacedDigit()
    }
}
