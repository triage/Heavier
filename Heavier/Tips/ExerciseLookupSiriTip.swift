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
    
    var message: Text {
        Text(exercises.map {
            String(localized: LocalizedStringResource(String.LocalizationValue($0), table: "Exercises"))
        }.joined(separator: ",\n"))
//        Text("Foobar")
    }
    
    let exercises = ["leg press", "glute kickback", "dumbbell shoulder press"]

    var invocationPhrases: [String] {
        [
            String(localized: "Lookup in Heavier"),
            String(localized: "Look up in Heavier"),
            String(localized: "Check Heavier"),
            String(localized: "Heavier lookup"),
            String(localized: "What should I lift in Heavier"),
        ]
    }

    var actions: [Action] {
        [Action(id: "learn-more", title: "Try These")]
    }

    var rules: [Rule] { [] }
//    var rules: [Rule] {
//        var rules: [Rule] {
//            [
//                #Rule(Self.appForegrounded) { event in
//                    event.donations.count < 10
//                }
//            ]
//        }
//    }
}
