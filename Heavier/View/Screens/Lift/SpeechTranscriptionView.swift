//
//  SpeechTranscriptionView.swift
//  Heavier
//

import SwiftUI
import Lottie

struct SpeechTranscriptionView: View {
    @StateObject private var service = SpeechTranscriptionService()

    let onConfirm: ([TranscribedLift]) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            switch service.state {
            case .idle:
                SpeechRecordingView(transcription: "", audioLevel: 0, onStop: {})
                    .transition(.opacity)
            case .recording(let transcription):
                SpeechRecordingView(transcription: transcription, audioLevel: service.audioLevel) {
                    service.stopRecording()
                }
                .transition(.opacity)
            case .processing(let transcription):
                SpeechResultsView(
                    transcription: transcription,
                    lifts: [],
                    isProcessing: true,
                    onRetry: {
                        service.reset()
                        Task {
                            await service.requestPermissionsAndStart()
                        }
                    },
                    onConfirm: {}
                )
                .transition(.opacity)
            case .results(let lifts):
                SpeechResultsView(
                    transcription: "",
                    lifts: lifts,
                    isProcessing: false,
                    onRetry: {
                        service.reset()
                        Task {
                            await service.requestPermissionsAndStart()
                        }
                    },
                    onConfirm: {
                        onConfirm(lifts)
                        onDismiss()
                    }
                )
                .transition(.opacity)
            case .error(let message):
                SpeechErrorView(message: message) {
                    service.reset()
                    Task {
                        await service.requestPermissionsAndStart()
                    }
                }
                .transition(.opacity)
            }
            Spacer()
            HStack {
                Spacer()
                Button(action: {
                    service.reset()
                    onDismiss()
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: Constants.dismissButtonSize))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .animation(.easeInOut(duration: Constants.transitionDuration), value: service.state.caseIndex)
        .padding(Theme.Spacing.large)
        .task { await service.requestPermissionsAndStart() }
    }

    private enum Constants {
        static let dismissButtonSize: CGFloat = 28
        static let transitionDuration: Double = 0.2
    }
}

private struct SpeechRecordingView: View {
    let transcription: String
    let audioLevel: Float
    let onStop: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var words: [String] {
        transcription.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
    }
    
    struct Constants {
        static let lottieSize: CGFloat = 440
        static let wordFlowViewMaxWidth = 300
    }

    private var recordingAnimationname: String {
        colorScheme == .dark ? "Voice_dark" : "Voice"
    }
    
    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()
            ZStack(alignment: .center) {
                LottieView(animation: .named(recordingAnimationname))
                    .playing(loopMode: .loop)
                    .frame(width: Constants.lottieSize, height: Constants.lottieSize)
                    .opacity(transcription.isEmpty ? 0.7 : 0.3)
                    .animation(.easeInOut, value: transcription.isEmpty)
                if !transcription.isEmpty {
                    WordFlowView(words: words)
                        .frame(maxWidth: 300)
                }
            }
            Spacer()
        }
    }
}

/// Animated Siri-like bar waveform that reacts to audio input level.
private struct VoiceWaveformView: View {
    let level: Float

    var body: some View {
        TimelineView(.animation(minimumInterval: Constants.updateInterval)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: Constants.barSpacing) {
                ForEach(0..<Constants.barCount, id: \.self) { index in
                    Capsule()
                        .fill(LinearGradient(
                            colors: [.blue, .indigo],
                            startPoint: .bottom,
                            endPoint: .top
                        ))
                        .frame(width: Constants.barWidth, height: barHeight(index: index, time: t))
                }
            }
        }
        .frame(height: Constants.maxBarHeight)
    }

    private func barHeight(index: Int, time: TimeInterval) -> CGFloat {
        let pos = Double(index) / Double(Constants.barCount - 1)
        // Two overlapping sine waves at different frequencies for an organic idle ripple
        let wave = sin(time * Constants.idleFreq + pos * .pi * 2.0)
                 + sin(time * Constants.idleFreq * 1.6 + pos * .pi * 1.2) * 0.5
        let idleHeight = Constants.minBarHeight + Constants.idleAmplitude * CGFloat((wave / 1.5 + 1) / 2)
        let activeHeight = (Constants.maxBarHeight - Constants.minBarHeight) * CGFloat(level)
        return idleHeight + activeHeight
    }

    private enum Constants {
        static let barCount = 7
        static let barWidth: CGFloat = 4
        static let barSpacing: CGFloat = 4
        static let minBarHeight: CGFloat = 2
        static let maxBarHeight: CGFloat = 130
        /// Amplitude of the idle sine ripple in points
        static let idleAmplitude: CGFloat = 3
        /// Base frequency (Hz) of the idle animation
        static let idleFreq: Double = 2.0
        /// Target frame rate for the TimelineView update
        static let updateInterval: Double = 1.0 / 30.0
    }
}

/// Renders words in a wrapping flow, animating each new word in as it arrives.
private struct WordFlowView: View {
    let words: [String]

    var body: some View {
        WordFlowLayout(spacing: Constants.wordSpacing) {
            ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                Text(word)
                    .sfDisplay(.bold, size: Constants.wordFontSize)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 0, y: Constants.insertionOffsetY)),
                        removal: .opacity
                    ))
            }
        }
        .animation(.spring(duration: 0.25, bounce: 0.2), value: words.count)
    }

    private enum Constants {
        static let wordSpacing: CGFloat = 6
        static let wordFontSize: CGFloat = 25
        /// Vertical offset words slide up from when appearing
        static let insertionOffsetY: CGFloat = 12
    }
}

/// A custom Layout that wraps its children like words in a paragraph.
private struct WordFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = makeRows(proposal: proposal, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + max(0, CGFloat(rows.count - 1)) * spacing
        return CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = makeRows(proposal: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let rowWidth = row.subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width } +
                           max(0, CGFloat(row.subviews.count - 1)) * spacing
            var x = bounds.minX + (bounds.width - rowWidth) / 2  // centre each row
            for subview in row.subviews {
                let size = subview.sizeThatFits(.unspecified)
                subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var subviews: [LayoutSubview] = []
        var height: CGFloat = 0
    }

    private func makeRows(proposal: ProposedViewSize, subviews: Subviews) -> [Row] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [Row] = []
        var current = Row()
        var currentWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let neededWidth = currentWidth == 0 ? size.width : currentWidth + spacing + size.width
            if neededWidth > maxWidth, !current.subviews.isEmpty {
                rows.append(current)
                current = Row()
                currentWidth = 0
            }
            current.subviews.append(subview)
            current.height = max(current.height, size.height)
            currentWidth = currentWidth == 0 ? size.width : currentWidth + spacing + size.width
        }
        if !current.subviews.isEmpty { rows.append(current) }
        return rows
    }
}

struct SpeechResultsView: View {
    let transcription: String
    let lifts: [TranscribedLift]
    let isProcessing: Bool
    let onRetry: () -> Void
    let onConfirm: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var words: [String] {
        transcription.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
    }

    private var lottieAnimationName: String {
        colorScheme == .dark ? "circle_dark" : "circle"
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            if isProcessing {
                Spacer()
                ZStack {
                    LottieView(animation: .named(lottieAnimationName))
                        .playing(loopMode: .loop)
                        .frame(width: Constants.lottieSize, height: Constants.lottieSize)
                    WordFlowView(words: words)
                        .padding(.horizontal)
                        .opacity(Constants.processingOpacity)
                        .animation(.easeInOut, value: words.count)
                }
                .transition(.opacity)
                Spacer()
            } else {
                VStack(spacing: Theme.Spacing.large) {
                    ForEach(lifts) { lift in
                        HStack {
                            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                                Text("\(lift.sets) sets × \(lift.reps) reps")
                                    .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                                Text("\(Lift.weightsFormatter.string(from: NSNumber(value: lift.weight))!) \(Settings.shared.units.label)")
                                    .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        .padding(Theme.Spacing.medium)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(Theme.Spacing.medium)
                    }

                    Spacer()

                    HStack(spacing: Theme.Spacing.medium) {
                        Button(action: onRetry) {
                            Text("Retry")
                                .padding(Theme.Spacing.medium)
                                .frame(maxWidth: .infinity)
                                .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                        }
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(Theme.Spacing.medium * Constants.cornerRadiusMultiplier)

                        Button(action: onConfirm) {
                            Text("Confirm")
                                .padding(Theme.Spacing.medium)
                                .frame(maxWidth: .infinity)
                                .foregroundColor(.white)
                                .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                        }
                        .background(Color.blue)
                        .cornerRadius(Theme.Spacing.medium * Constants.cornerRadiusMultiplier)
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: Constants.transitionDuration), value: isProcessing)
    }

    private enum Constants {
        /// Multiplied by Theme.Spacing.medium to produce corner radius
        static let cornerRadiusMultiplier: CGFloat = 2
        /// Opacity of transcription words while processing
        static let processingOpacity: Double = 0.6
        static let transitionDuration: Double = 0.2
        /// Size of the Lottie animation shown behind the transcription words while processing
        static let lottieSize: CGFloat = 370
        static let wordFlowViewMaxWidth = 300
    }
}

private struct SpeechErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: Constants.iconSize))
                .foregroundColor(.orange)
            Text(message)
                .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
            Button(action: onRetry) {
                Text("Try Again")
                    .padding(Theme.Spacing.medium)
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.white)
                    .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
            }
            .background(Color.blue)
            .cornerRadius(Theme.Spacing.medium * Constants.cornerRadiusMultiplier)
            Spacer()
        }
    }

    private enum Constants {
        static let iconSize: CGFloat = 48
        /// Multiplied by Theme.Spacing.medium to produce corner radius
        static let cornerRadiusMultiplier: CGFloat = 2
    }
}
#Preview("Recording - Empty") {
    SpeechRecordingView(transcription: "", audioLevel: 0) {
        print("Stop recording")
    }
}

#Preview("Recording - With Transcription") {
    SpeechRecordingView(transcription: "3 sets of 10 reps at 135 pounds", audioLevel: 0.6) {
        print("Stop recording")
    }
}

#Preview("Recording - Long Transcription") {
    SpeechRecordingView(transcription: "I did 4 sets of 8 reps at 225 pounds for bench press and then 3 sets of 12 reps at 185 pounds", audioLevel: 0.4) {
        print("Stop recording")
    }
}

#Preview("Recording - Dark Mode") {
    SpeechRecordingView(transcription: "5 sets of 5 reps at 315 pounds", audioLevel: 0.8) {
        print("Stop recording")
    }
    .preferredColorScheme(.dark)
}

#Preview("Results - Single set") {
    SpeechResultsView(
        transcription: "",
        lifts: [
            TranscribedLift(reps: 10, sets: 3, weight: 145)
        ],
        isProcessing: false,
        onRetry: {},
        onConfirm: {}
    )
    .padding()
}

#Preview("Results - Drop set") {
    SpeechResultsView(
        transcription: "",
        lifts: [
            TranscribedLift(reps: 20, sets: 1, weight: 100),
            TranscribedLift(reps: 20, sets: 1, weight: 50),
            TranscribedLift(reps: 20, sets: 1, weight: 20)
        ],
        isProcessing: false,
        onRetry: {},
        onConfirm: {}
    )
    .padding()
}

#Preview("Results - Drop set (dark)") {
    SpeechResultsView(
        transcription: "",
        lifts: [
            TranscribedLift(reps: 20, sets: 1, weight: 100),
            TranscribedLift(reps: 20, sets: 1, weight: 50),
            TranscribedLift(reps: 20, sets: 1, weight: 20)
        ],
        isProcessing: false,
        onRetry: {},
        onConfirm: {}
    )
    .padding()
    .preferredColorScheme(.dark)
}

#Preview("Processing") {
    SpeechResultsView(
        transcription: "3 sets of 10 reps at 135 pounds",
        lifts: [],
        isProcessing: true,
        onRetry: {},
        onConfirm: {}
    )
    .padding()
}

#Preview("Processing - dark") {
    SpeechResultsView(
        transcription: "3 sets of 10 reps at 135 pounds",
        lifts: [],
        isProcessing: true,
        onRetry: {},
        onConfirm: {}
    )
    .padding()
    .preferredColorScheme(.dark)
}
