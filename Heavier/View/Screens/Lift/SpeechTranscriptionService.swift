//
//  SpeechTranscriptionService.swift
//  Heavier
//

import Foundation
import Speech
import AVFoundation
import Accelerate
import UIKit
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

struct TranscribedLift: Identifiable {
    let id = UUID()
    var reps: Int
    var sets: Int
    var weight: Float
}

enum SpeechTranscriptionState {
    case idle
    case recording(transcription: String)
    case processing(transcription: String)
    case results([TranscribedLift])
    case error(String)

    /// Stable integer per case — used as animation value for cross-state fades.
    var caseIndex: Int {
        switch self {
        case .idle: return 0
        case .recording: return 1
        case .processing: return 2
        case .results: return 3
        case .error: return 4
        }
    }
}

@MainActor
class SpeechTranscriptionService: ObservableObject {
    @Published var state: SpeechTranscriptionState = .idle
    @Published var audioLevel: Float = 0

    private let speechRecognizer = SFSpeechRecognizer()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private var silenceTimer: Task<Void, Never>?

    private enum Constants {
        static let functionName = "speech_parse_lifts"
        /// Nanoseconds of silence after the last partial result before auto-stopping
        static let silenceTimeoutNanoseconds: UInt64 = 2_000_000_000
        /// Noise floor in dB for normalizing audio level (0 dB = full scale, -silenceFloorDB = silence)
        static let silenceFloorDB: Float = 50
    }

    func requestPermissionsAndStart() async {
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            state = .error("Speech recognition permission denied. Please enable it in Settings.")
            return
        }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else {
            state = .error("Microphone access denied. Please enable it in Settings.")
            return
        }

        startRecording()
    }

    private func startRecording() {
#if targetEnvironment(simulator)
        state = .error("Speech recording is not supported on the iOS Simulator. Please test on a real device.")
        return
#endif
        recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        guard let recognitionRequest else {
            state = .error("Unable to create recognition request.")
            return
        }

        recognitionRequest.shouldReportPartialResults = true

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            state = .error("Could not configure audio session: \(error.localizedDescription)")
            return
        }

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.recognitionRequest?.append(buffer)
            let frameCount = vDSP_Length(buffer.frameLength)
            guard frameCount > 0, let channelData = buffer.floatChannelData?[0] else { return }
            var meanSquare: Float = 0
            vDSP_measqv(channelData, 1, &meanSquare, frameCount)
            let db = 20 * log10(max(sqrt(meanSquare), 1e-7))
            let normalized = max(0, min(1, (db + Constants.silenceFloorDB) / Constants.silenceFloorDB))
            Task { @MainActor [weak self] in self?.audioLevel = normalized }
        }

        recognitionTask = speechRecognizer?.recognitionTask(with: recognitionRequest) { [weak self] result, _ in
            guard let self, let result else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let transcription = result.bestTranscription.formattedString
                if case .recording = self.state {
                    self.state = .recording(transcription: transcription)
                    if !transcription.isEmpty {
                        self.resetSilenceTimer()
                    }
                }
                if result.isFinal {
                    self.cancelSilenceTimer()
                    self.stopRecording()
                }
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            audioEngine.inputNode.removeTap(onBus: 0)
            state = .error("Could not start audio engine: \(error.localizedDescription)")
            return
        }

        state = .recording(transcription: "")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func stopRecording() {
        guard case .recording(let transcription) = state else { return }

        cancelSilenceTimer()
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        audioLevel = 0
        state = .processing(transcription: transcription)
        Task { await parseTranscription(transcription) }
    }

    func reset() {
        cancelSilenceTimer()
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        audioLevel = 0
        state = .idle
    }

    private func resetSilenceTimer() {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Constants.silenceTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            await self?.stopRecording()
        }
    }

    private func cancelSilenceTimer() {
        silenceTimer?.cancel()
        silenceTimer = nil
    }

    private func parseTranscription(_ transcription: String) async {
        guard !transcription.trimmingCharacters(in: .whitespaces).isEmpty else {
            state = .error("No speech detected. Please try again.")
            return
        }

#if canImport(FirebaseFunctions)
        do {
            let result = try await Functions.functions().httpsCallable(Constants.functionName).call([
                "transcription": transcription,
                "units": Settings.shared.units.label
            ])
            guard let data = result.data as? [[String: Any]] else {
                state = .error("Unexpected response format from server.")
                return
            }
            let lifts: [TranscribedLift] = data.compactMap { dict in
                guard
                    let reps = dict["reps"] as? Int,
                    let sets = dict["sets"] as? Int,
                    let weight = (dict["weight"] as? Double) ?? (dict["weight"] as? Int).map(Double.init)
                else { return nil }
                return TranscribedLift(reps: reps, sets: sets, weight: Float(weight))
            }
            if lifts.isEmpty {
                state = .error("Could not parse any lifts. Please try again.")
            } else {
                state = .results(lifts)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        } catch {
            state = .error(error.localizedDescription)
        }
#else
        state = .error("Cloud parsing unavailable in this build.")
#endif
    }
}
