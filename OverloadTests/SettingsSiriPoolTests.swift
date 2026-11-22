//
//  SettingsSiriPoolTests.swift
//  HeavierTests
//

import Testing
import Foundation
@testable import Heavier

/// The "Help improve Siri recognition" opt-in.
struct SettingsSiriPoolTests {
    private func freshDefaults(_ name: String = #function) -> UserDefaults {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func contributeSiriCorrectionsDefaultsOff() {
        #expect(Settings(defaults: freshDefaults()).contributeSiriCorrections == false)
    }

    @Test func contributeSiriCorrectionsPersists() {
        let defaults = freshDefaults()
        Settings(defaults: defaults).contributeSiriCorrections = true
        #expect(Settings(defaults: defaults).contributeSiriCorrections == true)
    }

    @Test func otherSettingsUseTheSameDefaults() {
        let defaults = freshDefaults()
        Settings(defaults: defaults).goal = .strength
        #expect(Settings(defaults: defaults).goal == .strength)
    }
}
