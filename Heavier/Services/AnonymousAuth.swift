//
//  AnonymousAuth.swift
//  Heavier
//

import Foundation
import FirebaseAuth
import os

/// Anonymous Firebase sign-in, shared by features whose cloud calls need a uid.
///
/// Anonymous is enough: it is per-install, and no lifter has to make an account.
enum AnonymousAuth {
    private static let logger = Logger(subsystem: "Heavier", category: "AnonymousAuth")

    /// The current user's uid, signing in anonymously first if there is no user yet.
    static func uid() async throws -> String {
        if let uid = Auth.auth().currentUser?.uid, !uid.isEmpty {
            return uid
        }
        logger.info("No cached user, calling signInAnonymously()")
        return try await Auth.auth().signInAnonymously().user.uid
    }
}
