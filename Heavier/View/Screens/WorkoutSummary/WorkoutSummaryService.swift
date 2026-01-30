//
//  WorkoutSummaryService.swift
//  Heavier
//
//  Created by Claude on 2026-01-30.
//

import Foundation
import CoreData
import Combine
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

public enum WorkoutSummaryServiceState {
    case idle
    case loading
    case ready
    case error(String)
}

@MainActor
public class WorkoutSummaryService: ObservableObject {

    @Published public var summary: String?
    @Published public var state: WorkoutSummaryServiceState = .idle

    public init() {}

#if canImport(FirebaseFunctions)
    /// Fetch today's lifts and generate a summary via the cloud function
    public func fetchSummary() async {
        state = .loading

        let ymdFormatter = DateFormatter()
        ymdFormatter.dateFormat = "yyyy-MM-dd"

        do {
            let summary: String? = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
                PersistenceController.shared.container.performBackgroundTask { moc in
                    do {
                        // Get start of today
                        let calendar = Calendar.current
                        let startOfToday = calendar.startOfDay(for: Date())

                        // Fetch lifts from today
                        let request: NSFetchRequest<Lift> = Lift.fetchRequest()
                        request.predicate = NSPredicate(format: "timestamp >= %@", startOfToday as CVarArg)
                        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]

                        let lifts: [Lift] = try moc.fetch(request)

                        guard !lifts.isEmpty else {
                            continuation.resume(returning: nil)
                            return
                        }

                        let liftData = lifts.filter {
                            $0.exercise?.name != nil
                        }.map { lift in
                            return [
                                "timestamp": ISO8601DateFormatter().string(from: lift.timestamp!),
                                "weight": lift.weightLocalized.weight,
                                "reps": lift.reps as Any,
                                "sets": lift.sets as Any,
                                "exercise": lift.exercise!.name! as Any,
                                "units": Settings.shared.units.label
                            ]
                        }

                        guard !liftData.isEmpty else {
                            continuation.resume(returning: nil)
                            return
                        }

                        #if canImport(FirebaseFunctions)
                        Task {
                            do {
                                let userNotes = Settings.shared.userNotes
                                var params: [String: Any] = ["lifts": liftData]
                                if !userNotes.isEmpty {
                                    params["userNotes"] = userNotes
                                }

                                let response = try await Functions.functions().httpsCallable("workout_summary").call(params)
                                if let str = response.data as? String {
                                    continuation.resume(returning: str)
                                } else {
                                    continuation.resume(returning: nil)
                                }
                            } catch {
                                print("Error fetching workout summary: \(error)")
                                continuation.resume(throwing: error)
                            }
                        }
                        #else
                        continuation.resume(returning: nil)
                        #endif
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }

            if let summary = summary {
                self.summary = summary
                state = .ready
            } else {
                state = .error("No lifts found for today")
            }
        } catch {
            state = .error(error.localizedDescription)
        }
    }
#endif
}
