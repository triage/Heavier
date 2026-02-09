//
//  RecordLiftShortcutPhrases.swift
//  Heavier
//

import AppIntents

/// Shared phrases for RecordLiftIntent that can be used by both
/// AppShortcut and SiriTip to keep invocation phrases in sync.
enum RecordLiftShortcutPhrases {
    /// App shortcut phrases with applicationName interpolation
    static let appShortcutPhrases: [AppShortcutPhrase<RecordLiftIntent>] = [
        "Record in \(.applicationName)"
    ]
    
    /// Get the localized app display name from InfoPlist.xcstrings
    private static var appDisplayName: String {
        // The bundle automatically reads CFBundleDisplayName from InfoPlist.xcstrings
        // Use the localized value directly from the app's info dictionary
        Bundle.main.localizedInfoDictionary?["CFBundleDisplayName"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Heavier"
    }
    
    /// String versions for SiriTip invocation phrases
    /// These use localizable strings that mirror the AppShortcutPhrase templates
    static var strings: [String] {
        [
            String(localized: "Record in \(appDisplayName)"),
        ]
    }
}
