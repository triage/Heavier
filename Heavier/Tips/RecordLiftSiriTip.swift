//
//  RecordLiftSiriTip.swift
//  Heavier
//
 
import TipKit
 
/// Tip that becomes eligible after the user saves their first lift,
/// prompting them to try recording a lift with Siri.
struct RecordLiftSiriTip: SiriTip {
 
    static let liftRecorded = Tips.Event(id: "liftRecorded")
 
    var title: Text {
        Text("Record a lift with Siri")
    }
    
    var image: Image? {
        Image("tip")
    }
    
    private let reasons = [
        String(localized: "Barbell deadlift, 3 sets of 10, 225 pounds"),
        String(localized: "6 reps of leg press at 400 pounds"),
        String(localized: "Back squat, 3 sets of 6 reps, 185 pounds"),
    ]
    
    var message: Text {
        Text(reasons.joined(separator: ".\n"))
    }
 
    var invocationPhrases: [String] {
        [
            String(localized: "Record a lift in Heavier"),
            String(localized: "Heavier lift"),
        ]
    }

    var actions: [Action] {
        [Action(id: "learn-more", title: "Try These")]
    }

    var rules: [Rule] {
        [
            #Rule(Self.liftRecorded) { event in
                event.donations.count > 2
            },
            #Rule(Self.liftRecorded) { event in
                event.donations.count < 20
            }
        ]
    }
}

