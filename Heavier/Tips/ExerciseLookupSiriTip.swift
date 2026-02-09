//
//  RecordLiftSiriTip.swift
//  Heavier
//
 
import TipKit

/// Tip that becomes eligible after the user saves their first lift,
/// prompting them to try recording a lift with Siri.
struct ExerciseLookupSiriTip: SiriTip {
    static let appForegrounded = Tips.Event(id: "appForegrounded")
 
    var title: Text {
        Text("Lookup an exercise with Siri")
    }
    
    var image: Image? {
        Image("tip")
    }
    
    var examples: [String] {
        [
            String(localized: LocalizedStringResource("leg press", table: "Exercises")),
            String(localized: LocalizedStringResource("glute kickback", table: "Exercises")),
            String(localized: LocalizedStringResource("dumbbell shoulder press", table: "Exercises"))
        ]
    }

    var invocationPhrases: [String] {
        ExerciseLookupShortcutPhrases.strings
    }

    var actions: [Action] {
        [Action(id: "learn-more", title: String(localized: "Try These"))]
    }

    var rules: [Rule] {
        var rules: [Rule] {
            [
//                #Rule(Self.appForegrounded) { event in
//                    event.donations.count > 2
//                },
//                #Rule(Self.appForegrounded) { event in
//                    event.donations.count < 10
//                }
            ]
        }
    }
}
