//
//  AppDelegate.swift
//  Heavier
//
//  Created by Eric Schulte on 12/27/24.
//

import Foundation
import UIKit
import UserNotifications
#if !APPCLIP
// Full app only: the App Clip has no FirebaseMessaging product, and nothing in
// a clip can start an analysis to be notified about.
import FirebaseMessaging
#endif

/// Coordinates notification-related deep linking events
@MainActor
class NotificationCoordinator: ObservableObject {
    static let shared = NotificationCoordinator()

    @Published var showWorkoutSummary: Bool = false

    /// The job named by an analysis-complete push the user tapped. Consumed by
    /// `RootView`, which switches to the analysis tab.
    @Published var pendingAnalysisJobId: String?

    /// The year named by a Year-in-Review-ready push the user tapped. Consumed
    /// by `RootView`, which opens that year's review.
    @Published var pendingYearReviewYear: Int?

    private init() {}

    func handleWorkoutSummaryNotification() {
        showWorkoutSummary = true
    }

    func handleAnalysisCompleteNotification(jobId: String) {
        pendingAnalysisJobId = jobId
    }

    func handleYearReviewCompleteNotification(year: Int) {
        pendingYearReviewYear = year
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        print("Colors application is starting up. ApplicationDelegate didFinishLaunchingWithOptions.")

        // Set up notification delegate
        UNUserNotificationCenter.current().delegate = self
#if !APPCLIP
        Messaging.messaging().delegate = self
#endif

        return true
    }

    // MARK: - Remote notifications

#if !APPCLIP
    /// FCM wraps the APNs token, and the APNs token only ever arrives here.
    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Messaging.messaging().apnsToken = deviceToken
    }
#endif

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // Expected on a simulator, and survivable everywhere else: without a
        // token the analysis simply reports itself in-app instead.
        print("Remote notification registration failed: \(error.localizedDescription)")
    }
}

#if !APPCLIP
// MARK: - MessagingDelegate
extension AppDelegate: MessagingDelegate {
    /// FCM rotates tokens on its own schedule. Nothing is done with a rotated
    /// token here: a token is only ever registered against a specific job, at
    /// the moment that job starts.
    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        print("FCM registration token refreshed")
    }
}
#endif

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

#if !APPCLIP
        // The analysis-complete push, sent by `history_analysis_push.py`.
        if let notificationType = userInfo["type"] as? String,
           notificationType == "analysis_complete",
           let jobId = userInfo["jobId"] as? String {
            Task { @MainActor in
                NotificationCoordinator.shared.handleAnalysisCompleteNotification(jobId: jobId)
            }
        }

        // The Year-in-Review-ready push, sent by `year_review_worker.py`. FCM
        // data values are strings, so the year arrives as one.
        if let notificationType = userInfo["type"] as? String,
           notificationType == "year_review_complete",
           let yearString = userInfo["year"] as? String,
           let year = Int(yearString) {
            Task { @MainActor in
                NotificationCoordinator.shared.handleYearReviewCompleteNotification(year: year)
            }
        }
#endif

        completionHandler()
    }
}
