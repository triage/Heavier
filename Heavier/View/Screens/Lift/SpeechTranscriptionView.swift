//
//  SpeechTranscriptionView.swift
//  Heavier
//

import SwiftUI

struct SpeechTranscriptionView: View {
    @StateObject private var service = SpeechTranscriptionService()
    @Environment(\.dismiss) private var dismiss

    let onConfirm: ([TranscribedLift]) -> Void

    var body: some View {
        NavigationView {
            VStack(spacing: Theme.Spacing.large) {
                switch service.state {
                case .idle:
                    SpeechIdleView {
                        Task { await service.requestPermissionsAndStart() }
                    }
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
                            dismiss()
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
            .navigationTitle("Record by Voice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        service.reset()
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct SpeechIdleView: View {
    let onStart: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()
            Text("Say something like:\n\"3 sets of 10 at 145 pounds\"\nor\n\"drop set, 20 reps at 100, 20 at 50, 20 at 20\"")
                .sfCompactDisplay(.medium, size: Theme.Font.Size.medium)
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)

            Button(action: onStart) {
                Image(systemName: "mic.circle.fill")
                    .font(.system(size: Constants.micButtonSize))
                    .foregroundColor(Color(.highlight))
            }
            Spacer()
        }
    }

    private enum Constants {
        static let micButtonSize: CGFloat = 80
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
