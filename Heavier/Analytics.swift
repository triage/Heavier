//
//  Analytics.swift
//  Heavier
//
//  Created by Eric Schulte on 12/15/24.
//

import Foundation
import FirebaseAnalytics

final class HeavierAnalytics {
    static func sendEvent(_ name: String, properties: [String: Any]? = nil) {
        Task {
            Analytics.logEvent(name, parameters: properties)
        }
    }
}
