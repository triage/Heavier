//
//  NotificationManager.swift
//  Heavier
//
//  Created by Claude on 2026-01-30.
//

import Foundation
import UserNotifications
import UIKit

/// Protocol for notification management
@MainActor
protocol NotificationManaging: AnyObject, ObservableObject {
    var authorizationStatus: UNAuthorizationStatus { get }
    var isOptedIn: Bool { get set }
    
    func refreshAuthorizationStatus() async
    func requestPermission(optIn: Bool) async -> Bool
    func subscribe() async
    func unsubscribe()
    func openAppSettings()
    func scheduleWorkoutSummaryNotification()
    func cancelWorkoutSummaryNotification()
}

extension NotificationManaging {
    /// The common case: asking for permission *is* the opt-in. Protocol
    /// requirements cannot carry default arguments, so this supplies it.
    @discardableResult
    func requestPermission() async -> Bool {
        await requestPermission(optIn: true)
    }
}

/// Manages local notifications for workout summaries
@MainActor
final class NotificationManager: NSObject, ObservableObject, NotificationManaging {

    static let shared = NotificationManager()

    /// Notification category identifier for workout summary
    static let workoutSummaryCategory = "WORKOUT_SUMMARY"
    /// Category of the remote push sent when a history analysis finishes.
    /// Matches `CATEGORY` in `history_analysis_push.py`.
    static let analysisCompleteCategory = "ANALYSIS_COMPLETE"
    /// Category of the remote push sent when a Year in Review is ready.
    /// Matches `YEAR_REVIEW_PUSH.category` in `history_analysis_push.py`.
    static let yearReviewCompleteCategory = "YEAR_REVIEW_COMPLETE"
    /// Notification identifier for the scheduled workout summary
    static let workoutSummaryNotificationId = "workout_summary_notification"

    /// Published permission status for UI binding
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    /// Whether the user has opted in to notifications (stored in UserDefaults)
    var isOptedIn: Bool {
        get { UserDefaults.notificationOptedIn }
        set { UserDefaults.notificationOptedIn = newValue }
    }

    override init() {
        super.init()
        Task {
            await refreshAuthorizationStatus()
        }
    }

    /// Refresh the current authorization status
    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    /// Request notification permissions
    ///
    /// - Parameter optIn: Whether granting also subscribes the user to the
    ///   workout summary notification. True for the Settings toggle and the
    ///   summary prompt, which are asking for exactly that. False for the
    ///   analysis screen, which needs authorization for a push the user has
    ///   already requested by starting a job — enrolling them in an unrelated
    ///   recurring notification is not part of what they agreed to.
    /// - Returns: Whether permission was granted
    @discardableResult
    func requestPermission(optIn: Bool = true) async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            await refreshAuthorizationStatus()

            if granted {
                if optIn {
                    isOptedIn = true
                }
                setupNotificationCategories()
                // Remote pushes need an APNs registration; local notifications
                // do not. Harmless when nothing ever sends one.
                UIApplication.shared.registerForRemoteNotifications()
            }

            return granted
        } catch {
            print("Error requesting notification permission: \(error)")
            return false
        }
    }

    /// Setup notification categories for handling actions
    private func setupNotificationCategories() {
        let summary = UNNotificationCategory(
            identifier: Self.workoutSummaryCategory,
            actions: [],
            intentIdentifiers: [],
            options: .customDismissAction
        )
        let analysis = UNNotificationCategory(
            identifier: Self.analysisCompleteCategory,
            actions: [],
            intentIdentifiers: [],
            options: .customDismissAction
        )
        let yearReview = UNNotificationCategory(
            identifier: Self.yearReviewCompleteCategory,
            actions: [],
            intentIdentifiers: [],
            options: .customDismissAction
        )
        UNUserNotificationCenter.current().setNotificationCategories([summary, analysis, yearReview])
    }

    /// Schedule a workout summary notification for one hour from now
    /// This cancels any existing workout summary notification first
    func scheduleWorkoutSummaryNotification() {
        guard isOptedIn else { return }

        Task {
            await refreshAuthorizationStatus()
            guard authorizationStatus == .authorized else { return }

            // Cancel existing notification
            cancelWorkoutSummaryNotification()

            // Create content
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Great workout today!", comment: "Notification title")
            content.body = String(localized: "Tap to see your AI coach's summary of today's lifts.", comment: "Notification body")
            content.sound = .default
            content.categoryIdentifier = Self.workoutSummaryCategory
            content.userInfo = ["type": "workout_summary"]

            // Schedule for 1 hour from now
            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: 60 * 60, // 1 hour
                repeats: false
            )

            let request = UNNotificationRequest(
                identifier: Self.workoutSummaryNotificationId,
                content: content,
                trigger: trigger
            )

            do {
                try await UNUserNotificationCenter.current().add(request)
                print("Scheduled workout summary notification for 1 hour from now")
            } catch {
                print("Error scheduling notification: \(error)")
            }
        }
    }

    /// Cancel any pending workout summary notification
    func cancelWorkoutSummaryNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [Self.workoutSummaryNotificationId]
        )
    }

    /// Open system settings for this app
    func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// Subscribe to notifications (opt-in)
    func subscribe() async {
        if authorizationStatus == .authorized {
            isOptedIn = true
        } else if authorizationStatus == .notDetermined {
            await requestPermission()
        }
    }

    /// Unsubscribe from notifications (opt-out)
    func unsubscribe() {
        isOptedIn = false
        cancelWorkoutSummaryNotification()
    }
}
// MARK: - Mock for Previews and Testing

/// Mock notification manager for SwiftUI previews and testing
@MainActor
final class MockNotificationManager: ObservableObject, NotificationManaging {
    @Published var authorizationStatus: UNAuthorizationStatus
    @Published var isOptedIn: Bool
    
    init(authorizationStatus: UNAuthorizationStatus = .notDetermined, isOptedIn: Bool = false) {
        self.authorizationStatus = authorizationStatus
        self.isOptedIn = isOptedIn
    }
    
    func refreshAuthorizationStatus() async {
        // Mock implementation - no-op
    }
    
    @discardableResult
    func requestPermission(optIn: Bool = true) async -> Bool {
        authorizationStatus = .authorized
        if optIn {
            isOptedIn = true
        }
        return true
    }
    
    func subscribe() async {
        isOptedIn = true
    }
    
    func unsubscribe() {
        isOptedIn = false
    }
    
    func openAppSettings() {
        // Mock implementation - no-op
    }
    
    func scheduleWorkoutSummaryNotification() {
        // Mock implementation - no-op
    }
    
    func cancelWorkoutSummaryNotification() {
        // Mock implementation - no-op
    }
}

