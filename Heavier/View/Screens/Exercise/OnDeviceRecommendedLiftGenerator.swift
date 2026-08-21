//
//  OnDeviceRecommendedLiftGenerator.swift
//  Heavier
//
//  Created by Eric Schulte on 8/21/26.
//

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Everything the recommender needs to produce a daily goal, gathered on the
/// main actor and then handed to a generator that may run anywhere.
struct RecommendedLiftInput: Sendable {
    let exerciseName: String?
    /// Recent training days, newest first.
    let history: [RecommendedLiftHistoryDay]
    let goal: Settings.Goal
    let units: Settings.Units
    let preferredLanguage: String
}

/// A source of daily goal recommendations. Implemented by the on-device model;
/// also the seam that lets tests drive ``RecommendedLiftService`` without
/// Apple Intelligence or a network.
protocol RecommendedLiftGenerating: Sendable {
    /// Whether this generator can serve a request right now. Checked before
    /// building a prompt so an unavailable generator costs nothing.
    var isAvailable: Bool { get }
    func recommendation(for input: RecommendedLiftInput) async throws -> RecommendedLiftResponse
}

/// Why an on-device recommendation could not be produced.
enum OnDeviceRecommendationError: Error, Equatable {
    /// The framework, OS, device, or user settings rule out on-device inference.
    /// The caller should fall back to the cloud without treating this as a
    /// failure — it is the expected state on most hardware.
    case unavailable(Reason)
    /// The model answered, but with numbers we are not willing to show.
    case unusableOutput

    enum Reason: Equatable {
        /// Built against an SDK without FoundationModels.
        case frameworkMissing
        /// Running on an OS older than the framework requires.
        case osTooOld
        /// Hardware does not support Apple Intelligence.
        case deviceNotEligible
        /// Supported hardware, but the user has not turned Apple Intelligence on.
        case appleIntelligenceNotEnabled
        /// Assets are still downloading.
        case modelNotReady
        case unknown
    }
}

/// Recommends a daily goal using Apple's on-device foundation model.
///
/// This is the cheap path: inference runs locally, so it costs nothing per
/// request and works offline. It is also the less capable path — the on-device
/// model is small — so its output is passed through
/// ``RecommendedLiftGuardrails`` before anyone sees it, and
/// ``RecommendedLiftService`` falls back to the cloud whenever this generator is
/// unavailable or returns something unusable.
struct OnDeviceRecommendedLiftGenerator: RecommendedLiftGenerating {

    private enum Constants {
        /// Low temperature: this is a numeric recommendation, not creative
        /// writing. Sampling variety here just produces weights the lifter
        /// cannot load.
        static let temperature = 0.3

        /// The response is three numbers and one sentence. Capping generation
        /// keeps latency down and stops the model from rambling in `reason`.
        static let maximumResponseTokens = 256
    }

    /// Whether the on-device model is ready to answer.
    var isAvailable: Bool {
        unavailableReason() == nil
    }

    /// `nil` when the model is available, otherwise why it is not.
    func unavailableReason() -> OnDeviceRecommendationError.Reason? {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else {
            return .osTooOld
        }
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .deviceNotEligible
            case .appleIntelligenceNotEnabled:
                return .appleIntelligenceNotEnabled
            case .modelNotReady:
                return .modelNotReady
            @unknown default:
                return .unknown
            }
        @unknown default:
            return .unknown
        }
        #else
        return .frameworkMissing
        #endif
    }

    func recommendation(for input: RecommendedLiftInput) async throws -> RecommendedLiftResponse {
        if let reason = unavailableReason() {
            throw OnDeviceRecommendationError.unavailable(reason)
        }

        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else {
            throw OnDeviceRecommendationError.unavailable(.osTooOld)
        }

        let instructions = RecommendedLiftPrompt.instructions(
            goal: input.goal,
            units: input.units,
            preferredLanguage: input.preferredLanguage
        )
        let prompt = RecommendedLiftPrompt.prompt(
            exerciseName: input.exerciseName,
            history: input.history,
            units: input.units
        )

        let session = LanguageModelSession(instructions: { instructions })
        let response = try await session.respond(
            to: prompt,
            generating: OnDeviceLiftProposal.self,
            options: GenerationOptions(
                temperature: Constants.temperature,
                maximumResponseTokens: Constants.maximumResponseTokens
            )
        )

        let proposal = response.content
        guard let sanitized = RecommendedLiftGuardrails.sanitize(
            weight: proposal.weight,
            reps: proposal.reps,
            sets: proposal.sets,
            reason: proposal.reason,
            goal: input.goal,
            units: input.units,
            history: input.history
        ) else {
            throw OnDeviceRecommendationError.unusableOutput
        }
        return sanitized
        #else
        throw OnDeviceRecommendationError.unavailable(.frameworkMissing)
        #endif
    }
}

#if canImport(FoundationModels)
/// The shape we ask the on-device model to fill in.
///
/// Deliberately smaller than ``RecommendedLiftResponse``: `change` is derived in
/// Swift by ``RecommendedLiftGuardrails/change(weight:reps:sets:history:)``
/// rather than generated, because comparing today's numbers to the last session
/// is arithmetic and the model has no business getting it wrong.
@available(iOS 26.0, *)
@Generable
struct OnDeviceLiftProposal {
    @Guide(description: "Weight for one rep in the lifter's units. Use 0 for bodyweight.")
    var weight: Double

    @Guide(description: "Reps to perform in each work set.")
    var reps: Int

    @Guide(description: "Number of work sets to perform.")
    var sets: Int

    @Guide(description: "One short sentence telling the lifter why this is today's goal.")
    var reason: String
}
#endif
