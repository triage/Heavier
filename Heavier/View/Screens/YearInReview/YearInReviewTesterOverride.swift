//
//  YearInReviewTesterOverride.swift
//  Heavier
//
//  Created by Claude on 2026-11-30.
//

import Foundation
import StoreKit

/// Whether this build may offer testers a way to open the Year in Review
/// outside its season.
///
/// TestFlight and Xcode builds only: App Store users must never see it, so it
/// is gated on how the app was installed rather than on a setting that could
/// leak into a release.
enum YearInReviewTesterOverride {

    /// True for TestFlight installs (the sandbox environment), apps run from
    /// Xcode, and debug builds. False for the App Store, and whenever the
    /// install can't be verified.
    static func isAvailable() async -> Bool {
#if DEBUG
        return true
#else
        guard let result = try? await AppTransaction.shared,
              case .verified(let transaction) = result else {
            return false
        }
        switch transaction.environment {
        case .sandbox, .xcode:
            return true
        default:
            return false
        }
#endif
    }
}
