//
//  SpeechTranscriptionView.swift
//  Heavier
//

import SwiftUI

struct SpeechTranscriptionView: View {
    @StateObject private var service = SpeechTranscriptionService()

    let onConfirm: ([TranscribedLift]) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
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
            }

            switch service.state {
            case .idle:
                SpeechProcessingView(transcription: "")
            case .recording(let transcription):
                SpeechRecordingView(transcription: transcription) {
                    service.stopRecording()
                }
            case .processing(let transcription):
                SpeechProcessingView(transcription: transcription)
            case .results(let lifts):
                SpeechResultsView(
                    lifts: lifts,
                    onRetry: { service.reset() },
                    onConfirm: {
                        onConfirm(lifts)
                        onDismiss()
                    }
                )
            case .error(let message):
                SpeechErrorView(message: message) {
                    service.reset()
                }
            }
            Spacer()
        }
        .padding(Theme.Spacing.large)
        .task { await service.requestPermissionsAndStart() }
    }

    private enum Constants {
        static let dismissButtonSize: CGFloat = 28
    }
}

private struct SpeechRecordingView: View {
    let transcription: String
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()
            Image(systemName: "waveform")
                .font(.system(size: Constants.waveformSize))
                .foregroundColor(.red)
                .symbolEffect(.variableColor.iterative)

            Group {
                if transcription.isEmpty {
                    Text("Listening...")
                        .foregroundColor(.secondary)
                } else {
                    Text(transcription)
                        .multilineTextAlignment(.center)
                }
            }
            .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
            .padding(.horizontal)

            Button(action: onStop) {
                Text("Done")
                    .padding(Theme.Spacing.medium)
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.white)
                    .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
            }
            .background(Color.red)
            .cornerRadius(Theme.Spacing.medium * Constants.cornerRadiusMultiplier)
            Spacer()
        }
    }

    private enum Constants {
        static let waveformSize: CGFloat = 48
        /// Multiplied by Theme.Spacing.medium to produce corner radius
        static let cornerRadiusMultiplier: CGFloat = 2
    }
}

private struct SpeechProcessingView: View {
    let transcription: String

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()
            ProgressView()
                .scaleEffect(Constants.spinnerScale)
            Text("Parsing: \"\(transcription)\"")
                .sfCompactDisplay(.medium, size: Theme.Font.Size.medium)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Spacer()
        }
    }

    private enum Constants {
        static let spinnerScale: CGFloat = 1.5
    }
}

private struct SpeechResultsView: View {
    let lifts: [TranscribedLift]
    let onRetry: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Text("Parsed Lifts")
                .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)

            ForEach(lifts) { lift in
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                        Text("\(lift.sets) sets × \(lift.reps) reps")
                            .sfCompactDisplay(.medium, size: Theme.Font.Size.mediumPlus)
                        Text("\(Lift.weightsFormatter.string(from: NSNumber(value: lift.weight))!) \(Settings.shared.units.label)")
                            .sfCompactDisplay(.medium, size: Theme.Font.Size.medium)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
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
    }

    private enum Constants {
        /// Multiplied by Theme.Spacing.medium to produce corner radius
        static let cornerRadiusMultiplier: CGFloat = 2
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
    SpeechRecordingView(transcription: "") {
        print("Stop recording")
    }
}

#Preview("Recording - With Transcription") {
    SpeechRecordingView(transcription: "3 sets of 10 reps at 135 pounds") {
        print("Stop recording")
    }
}

#Preview("Recording - Long Transcription") {
    SpeechRecordingView(transcription: "I did 4 sets of 8 reps at 225 pounds for bench press and then 3 sets of 12 reps at 185 pounds") {
        print("Stop recording")
    }
}

#Preview("Recording - Dark Mode") {
    SpeechRecordingView(transcription: "5 sets of 5 reps at 315 pounds") {
        print("Stop recording")
    }
    .preferredColorScheme(.dark)
}

