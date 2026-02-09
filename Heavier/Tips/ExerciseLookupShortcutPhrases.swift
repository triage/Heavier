//
//  ExerciseLookupShortcutPhrases.swift
//  Heavier
//

import AppIntents

/// Shared phrases for ExerciseLookupIntent that can be used by both
/// AppShortcut and SiriTip to keep invocation phrases in sync.
enum ExerciseLookupShortcutPhrases {
    /// App shortcut phrases with applicationName interpolation
    static let appShortcutPhrases: [AppShortcutPhrase<ExerciseLookupIntent>] = [
        "Lookup in \(.applicationName)",
        "What should I lift in \(.applicationName)",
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
            String(localized: "Lookup in \(appDisplayName)"),
            String(localized: "What should I lift in \(appDisplayName)"),
        ]
    }
}
