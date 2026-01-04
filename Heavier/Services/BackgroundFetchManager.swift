import Foundation
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Manages scheduling and handling of app refresh background tasks to prefetch workout trends.
final class BackgroundFetchManager {
    static let shared = BackgroundFetchManager()
    private init() {}

    private let taskIdentifier = "com.heavier.workout_trends.refresh"

    /// Register the background task handler. Call early in app lifecycle (e.g., App init).
    func register() {
        #if canImport(BackgroundTasks)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let appRefreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleAppRefreshTask(task: appRefreshTask)
        }
        #endif
    }

    /// Schedule the next app refresh. Call when the app moves to the background.
    func scheduleAppRefresh(earliestBeginDate: Date? = nil) {
        #if canImport(BackgroundTasks)
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = earliestBeginDate ?? Date(timeIntervalSinceNow: 6 * 60 * 60) // default: 6 hours
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("BackgroundFetchManager: Could not schedule app refresh: \(error)")
        }
        #endif
    }

    private func handleAppRefreshTask(task: BGAppRefreshTask) {
        // Schedule next refresh immediately
        scheduleAppRefresh()

        // Use an async Task to perform our work; ensure we mark the task complete on finish or if we expire
        let workItem = Task(priority: .background) { @MainActor in
            do {
                let service = WorkoutTrendsService()
                try await service.fetchTrends()
                task.setTaskCompleted(success: true)
            } catch {
                task.setTaskCompleted(success: false)
            }
        }

        task.expirationHandler = {
            // Cancel the running task if we get terminated by the system
            workItem.cancel()
            task.setTaskCompleted(success: false)
        }
    }
}
