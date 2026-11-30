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

    /// A request to open a Year in Review — from its push being tapped, or
    /// from the Analysis screen's banner. Consumed by `RootView`, the one
    /// place the review is presented from.
    @Published var pendingYearInReview: YearInReviewRequest?

    /// Whether the Year in Review is actually on screen. Set by the view
    /// itself, so it stays true only while the presentation really happened.
    var isYearInReviewOnScreen = false

    private init() {}

    func handleWorkoutSummaryNotification() {
        showWorkoutSummary = true
    }

    func handleAnalysisCompleteNotification(jobId: String) {
        pendingAnalysisJobId = jobId
    }

    /// The review is ready, so the tap skips the title card.
    func handleYearReviewCompleteNotification(year: Int) {
        pendingYearInReview = YearInReviewRequest(year: year, opensOnContent: true)
    }

    func requestYearInReview(year: Int) {
        pendingYearInReview = YearInReviewRequest(year: year, opensOnContent: false)
    }

    /// The TestFlight override: open it whatever the season, without using up
    /// the real automatic presentation.
    func requestYearInReviewForTesting(year: Int) {
        pendingYearInReview = YearInReviewRequest(year: year, opensOnContent: false, countsAsPresentation: false)
    }
}

/// Which year's review to open, and whether to skip straight past the title
/// card to the slides.
struct YearInReviewRequest: Equatable {
    let year: Int
    let opensOnContent: Bool
    /// Whether opening it counts as the year's one automatic presentation.
    /// False only for the TestFlight override.
    var countsAsPresentation = true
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
#if !APPCLIP
        // Someone watching their Year in Review build doesn't need a banner
        // telling them it's ready — it would only cover the reveal.
        if notification.request.content.userInfo["type"] as? String == "year_review_complete" {
            Task { @MainActor in
                let isWatching = NotificationCoordinator.shared.isYearInReviewOnScreen
                completionHandler(isWatching ? [] : [.banner, .sound])
            }
            return
        }
#endif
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
