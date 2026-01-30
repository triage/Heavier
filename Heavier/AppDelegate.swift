//
//  AppDelegate.swift
//  Heavier
//
//  Created by Eric Schulte on 12/27/24.
//

import Foundation
import UIKit
import Firebase
import UserNotifications

/// Coordinates notification-related deep linking events
@MainActor
class NotificationCoordinator: ObservableObject {
    static let shared = NotificationCoordinator()

    @Published var showWorkoutSummary: Bool = false

    private init() {}

    func handleWorkoutSummaryNotification() {
        showWorkoutSummary = true
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        print("Colors application is starting up. ApplicationDelegate didFinishLaunchingWithOptions.")
        FirebaseApp.configure()

        // Set up notification delegate
        UNUserNotificationCenter.current().delegate = self

        return true
    }
}

// MARK: - UNUserNotificationCenterDelegate
extension AppDelegate: UNUserNotificationCenterDelegate {
    // Handle notification when app is in foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show the notification even when app is in foreground
        completionHandler([.banner, .sound])
    }

    // Handle notification tap
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo

        // Check if this is a workout summary notification
        if let notificationType = userInfo["type"] as? String, notificationType == "workout_summary" {
            Task { @MainActor in
                NotificationCoordinator.shared.handleWorkoutSummaryNotification()
            }
        }

        completionHandler()
    }
}
