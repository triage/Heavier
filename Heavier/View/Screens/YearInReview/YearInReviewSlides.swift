//
//  YearInReviewSlides.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import SwiftUI

// This file intentionally keeps the slide-specific drawing primitives together.
// swiftlint:disable file_length

// One fact per slide. Every slide takes `isActive` — whether it's the page on
// screen — so its entrance and counting animations play when the user arrives
// rather than while it's still off screen below.

// MARK: - Building / failed

/// The page after the title card while the review is being built, or when
/// building it failed.
struct YearInReviewBuildingSlide: View {

    let errorMessage: String?
    /// Whether a push will announce the finished review — notifications are
    /// allowed — so the copy can promise one rather than just a return visit.
    let willNotify: Bool
    let onRetry: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSpinning = false

    private enum Constants {
        static let ringSize: CGFloat = 150
        static let ringWidth: CGFloat = 10
        /// The visible arc of the spinning ring, as a fraction of a full turn.
        static let ringArc: CGFloat = 0.7
        static let spinDuration: TimeInterval = 1.1
        static let symbolSize: CGFloat = 54
    }

    var body: some View {
        ZStack {
            YearInReviewPalette.midnight.linear

            VStack(spacing: YearInReviewLayout.blockSpacing * 2) {
                Spacer()
                if let errorMessage {
                    failed(message: errorMessage)
                } else {
                    building
                }
                Spacer()
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, YearInReviewLayout.horizontalInset)
        }
    }

    private var building: some View {
        VStack(spacing: YearInReviewLayout.blockSpacing * 2) {
            ZStack {
                Circle()
                    .trim(from: 0, to: Constants.ringArc)
                    .stroke(
                        YearInReviewPalette.accent,
                        style: StrokeStyle(lineWidth: Constants.ringWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(isSpinning ? 360 : 0))
                    .animation(
                        reduceMotion ? nil : .linear(duration: Constants.spinDuration)
                            .repeatForever(autoreverses: false),
                        value: isSpinning
                    )
                Image(systemName: "dumbbell.fill")
                    .font(.system(size: Constants.symbolSize, weight: .bold))
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            }
            .frame(width: Constants.ringSize, height: Constants.ringSize)
            .accessibilityHidden(true)
            .onAppear { isSpinning = true }

            Text("Crunching a whole year of lifts…", comment: "Year in Review - shown while the review is being built")
                .yearInReviewEyebrow()

            closeTheAppHint
                .yearInReviewBody()
        }
    }

    /// Like the analysis's progress screen: there's no need to wait here.
    @ViewBuilder
    private var closeTheAppHint: some View {
        if willNotify {
            Label {
                Text(
                    "Feel free to close the app. We'll send you a notification when your year is ready.",
                    comment: "Year in Review - building screen, notifications allowed"
                )
            } icon: {
                Image(systemName: "bell.badge.fill")
            }
            .labelStyle(.titleAndIcon)
        } else {
            Text(
                "Feel free to close the app. Your year will be waiting when you come back.",
                comment: "Year in Review - building screen, notifications not allowed"
            )
        }
    }

    private func failed(message: String) -> some View {
        VStack(spacing: YearInReviewLayout.blockSpacing * 2) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: Constants.symbolSize, weight: .bold))
                .accessibilityHidden(true)
            Text(message)
                .yearInReviewBody()
            Button(action: onRetry) {
                Text("Try Again", comment: "Year in Review - retry button after a failure")
                    .sfDisplay(.bold, size: YearInReviewLayout.bodySize)
                    .padding(.horizontal, YearInReviewLayout.horizontalInset)
                    .padding(.vertical, YearInReviewLayout.blockSpacing)
                    .background(.white, in: Capsule())
                    .foregroundStyle(YearInReviewPalette.midnight.bottom)
            }
        }
    }
}

// MARK: - Stat slides

/// A single headline figure: eyebrow, the number counting up, a caption, and
/// optional supporting detail.
struct YearInReviewStatSlide: View {

    let gradient: YearInReviewPalette.Gradient
    let symbol: String
    let isActive: Bool
    let eyebrow: Text
    let value: Double
    let format: (Double) -> String
    let caption: Text
    var detail: Text?

    var body: some View {
        YearInReviewSlide(gradient: gradient, symbol: symbol, isActive: isActive) {
            eyebrow.yearInReviewEyebrow()
            CountingFigure(value: value, isActive: isActive, format: format)
            caption
                .sfDisplay(.bold, size: YearInReviewLayout.titleSize)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                detail
                    .yearInReviewBody()
                    .padding(.top, YearInReviewLayout.blockSpacing)
            }
        }
    }
}

// MARK: - Lists

/// A ranked list of up to three exercises, each arriving in turn.
struct YearInReviewRankedSlide<Row: Identifiable, Trailing: View>: View {

    let gradient: YearInReviewPalette.Gradient
    let symbol: String
    let isActive: Bool
    let title: Text
    var footnote: Text?
    let rows: [Row]
    let name: (Row) -> String
    @ViewBuilder let trailing: (Row) -> Trailing

    private enum Constants {
        static var rankSize: CGFloat { 44 }
        static var nameSize: CGFloat { 26 }
        static var rankWidth: CGFloat { 44 }
        /// The footnote recedes behind the list it explains.
        static var footnoteOpacity: Double { 0.7 }
    }

    var body: some View {
        YearInReviewSlide(gradient: gradient, symbol: symbol, isActive: isActive) {
            title
                .sfDisplay(.black, size: YearInReviewLayout.titleSize)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, YearInReviewLayout.blockSpacing)

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                HStack(alignment: .firstTextBaseline, spacing: YearInReviewLayout.blockSpacing) {
                    Text(verbatim: YearInReviewFormatter().integer(Double(index + 1)))
                        .sfDisplay(.black, size: Constants.rankSize)
                        .foregroundStyle(YearInReviewPalette.accent)
                        .frame(width: Constants.rankWidth, alignment: .leading)
                    VStack(alignment: .leading, spacing: YearInReviewLayout.blockSpacing / 3) {
                        // The user's own exercise name, in whatever language they typed it.
                        Text(verbatim: name(row))
                            .sfDisplay(.bold, size: Constants.nameSize)
                            .lineLimit(2)
                        trailing(row)
                            .yearInReviewBody()
                    }
                }
                .modifier(StaggeredArrival(isActive: isActive, index: index))
            }

            if let footnote {
                footnote
                    .yearInReviewBody()
                    .opacity(Constants.footnoteOpacity)
                    .padding(.top, YearInReviewLayout.blockSpacing)
            }
        }
    }
}

/// Rows of a list slide arrive one after another once the slide is on screen.
private struct StaggeredArrival: ViewModifier {
    let isActive: Bool
    let index: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasArrived = false

    func body(content: Content) -> some View {
        content
            .opacity(hasArrived ? 1 : 0)
            .offset(x: hasArrived ? 0 : YearInReviewLayout.entranceOffset)
            .onAppear(perform: arrive)
            .onChange(of: isActive) { _, _ in arrive() }
    }

    private func arrive() {
        guard isActive, !hasArrived else {
            return
        }
        let delay = YearInReviewLayout.entranceDuration / 2 + YearInReviewLayout.rowStagger * Double(index)
        withAnimation(reduceMotion ? nil : .spring(duration: YearInReviewLayout.entranceDuration).delay(delay)) {
            hasArrived = true
        }
    }
}

// MARK: - Muscle groups

/// Share of the year's sets by muscle group, as bars that grow into place.
struct YearInReviewMuscleGroupSlide: View {

    let shares: [YearInReviewReport.MuscleGroupShare]
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasGrown = false

    private enum Constants {
        static let barHeight: CGFloat = 14
        static let rowSpacing: CGFloat = 16
        static let labelSize: CGFloat = 20
        /// The bars share one scale, set by the largest group, so the biggest
        /// fills the row and the rest read relative to it.
        static let minimumBarFraction: CGFloat = 0.02
        static let growDuration: TimeInterval = 1.0
        static let trackOpacity: Double = 0.18
    }

    private let formatter = YearInReviewFormatter()

    private var largestFraction: Double {
        shares.map(\.fraction).max() ?? 1
    }

    var body: some View {
        YearInReviewSlide(gradient: YearInReviewPalette.forest, symbol: "figure.arms.open", isActive: isActive) {
            Text("Where your sets went", comment: "Year in Review - muscle group breakdown title")
                .sfDisplay(.black, size: YearInReviewLayout.titleSize)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, YearInReviewLayout.blockSpacing)

            VStack(alignment: .leading, spacing: Constants.rowSpacing) {
                ForEach(shares) { share in
                    row(share)
                }
            }
        }
        .onAppear(perform: growIfActive)
        .onChange(of: isActive) { _, _ in growIfActive() }
    }

    private func row(_ share: YearInReviewReport.MuscleGroupShare) -> some View {
        VStack(alignment: .leading, spacing: YearInReviewLayout.blockSpacing / 2) {
            HStack {
                Text(verbatim: share.muscleGroup.localizedName)
                Spacer()
                Text(verbatim: formatter.percent(share.fraction))
                    .monospacedDigit()
            }
            .sfDisplay(.bold, size: Constants.labelSize)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(Constants.trackOpacity))
                    Capsule()
                        .fill(YearInReviewPalette.accent)
                        .frame(width: proxy.size.width * barFraction(share))
                }
            }
            .frame(height: Constants.barHeight)
        }
        .accessibilityElement(children: .combine)
    }

    private func barFraction(_ share: YearInReviewReport.MuscleGroupShare) -> CGFloat {
        guard hasGrown, largestFraction > 0 else {
            return 0
        }
        return max(Constants.minimumBarFraction, CGFloat(share.fraction / largestFraction))
    }

    private func growIfActive() {
        guard isActive, !hasGrown else {
            return
        }
        withAnimation(
            reduceMotion ? nil : .spring(duration: Constants.growDuration)
                .delay(YearInReviewLayout.entranceDuration / 2)
        ) {
            hasGrown = true
        }
    }
}

// MARK: - Persona

/// The model-written "lifter persona", the review's climax.
struct YearInReviewPersonaSlide: View {

    let persona: YearInReviewReport.Persona
    let isActive: Bool

    var body: some View {
        YearInReviewSlide(gradient: YearInReviewPalette.rose, symbol: "sparkles", isActive: isActive) {
            Text("Your lifter persona", comment: "Year in Review - persona slide eyebrow")
                .yearInReviewEyebrow()
            // Written by the server in the user's language.
            Text(verbatim: persona.title)
                .sfDisplay(.black, size: YearInReviewLayout.displaySize)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: persona.description)
                .yearInReviewBody()
                .padding(.top, YearInReviewLayout.blockSpacing)
        }
    }
}

// MARK: - Finale

/// "Congratulations! Keep up the hard work!" — with confetti.
struct YearInReviewFinaleSlide: View {

    let isActive: Bool
    let onDone: () -> Void

    var body: some View {
        ZStack {
            YearInReviewSlide(gradient: YearInReviewPalette.sunset, symbol: "trophy.fill", isActive: isActive) {
                // One line, shrinking to fit rather than wrapping.
                Text("Congratulations!", comment: "Year in Review - final slide headline")
                    .sfDisplay(.black, size: YearInReviewLayout.displaySize)
                    .lineLimit(1)
                    .minimumScaleFactor(YearInReviewLayout.headlineMinimumScale)
                Text("Keep up the hard work!", comment: "Year in Review - final slide subheadline")
                    .sfDisplay(.bold, size: YearInReviewLayout.subtitleSize)
                    .fixedSize(horizontal: false, vertical: true)
                Text("See you next year, stronger.", comment: "Year in Review - final slide sign-off")
                    .yearInReviewBody()
                    .padding(.top, YearInReviewLayout.blockSpacing)

                Button(action: onDone) {
                    Text("Done", comment: "Year in Review - closes the review from the final slide")
                        .sfDisplay(.bold, size: YearInReviewLayout.bodySize)
                        .padding(.horizontal, YearInReviewLayout.buttonHorizontalPadding)
                        .padding(.vertical, YearInReviewLayout.blockSpacing)
                        .background(.white, in: Capsule())
                        .foregroundStyle(YearInReviewPalette.sunset.bottom)
                }
                .padding(.top, YearInReviewLayout.blockSpacing * 2)
            }

            if isActive {
                ConfettiView()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Confetti falling from the top edge, drawn in a `Canvas`. Each piece's path
/// is a pure function of time and its seed, so there is no state to step.
private struct ConfettiView: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()

    private enum Constants {
        static let pieceCount = 70
        static let pieceSize = CGSize(width: 9, height: 14)
        /// Seconds for a piece to fall the full height of the screen.
        static let fallDuration: Double = 3.2
        /// Pieces start spread over this many seconds, so they don't fall as a sheet.
        static let launchSpread: Double = 1.6
        /// Side-to-side sway, in points.
        static let swayAmplitude: Double = 28
        /// Radians per second of sway and of spin.
        static let swayRate: Double = 2
        static let spinRate: Double = 3
        /// The classic `fract(sin(x) * k)` shader hash: spreads consecutive
        /// indices across [0, 1) with no visible pattern.
        static let hashMultiplier: Double = 12.9898
        static let hashScale: Double = 43758.5453
        static let colors: [Color] = [
            YearInReviewPalette.accent, .white, YearInReviewPalette.ocean.top,
            YearInReviewPalette.rose.top, YearInReviewPalette.grape.top
        ]
    }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(startDate)
            Canvas { context, size in
                for index in 0..<Constants.pieceCount {
                    draw(piece: index, elapsed: elapsed, in: size, context: &context)
                }
            }
        }
        .onAppear { startDate = Date() }
    }

    private func draw(piece index: Int, elapsed: Double, in size: CGSize, context: inout GraphicsContext) {
        // Cheap deterministic pseudo-randoms from the piece index.
        let seed = Double(index)
        let horizontal = (sin(seed * Constants.hashMultiplier) * Constants.hashScale)
            .truncatingRemainder(dividingBy: 1).magnitude
        let launch = horizontal * Constants.launchSpread
        let progress = (elapsed - launch) / Constants.fallDuration
        guard progress > 0, progress < 1 else {
            return
        }
        let horizontalPosition = horizontal * size.width
            + sin(elapsed * Constants.swayRate + seed) * Constants.swayAmplitude
        let verticalPosition = progress * (size.height + Constants.pieceSize.height)
            - Constants.pieceSize.height
        let rect = CGRect(origin: .zero, size: Constants.pieceSize)

        var piece = context
        piece.translateBy(x: horizontalPosition, y: verticalPosition)
        piece.rotate(by: .radians(elapsed * Constants.spinRate + seed))
        piece.fill(Path(rect), with: .color(Constants.colors[index % Constants.colors.count]))
    }
}

// swiftlint:enable file_length
