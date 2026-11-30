//
//  HistoryPayloadBuilder.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import Foundation
import CoreData

enum HistoryPayloadError: LocalizedError {
    case noHistory
    case compressionFailed
    case tooLarge(bytes: Int)

    var errorDescription: String? {
        switch self {
        case .noHistory:
            return String(
                localized: "There's no training history to analyse yet.",
                comment: "Analysis - error - empty history"
            )
        case .compressionFailed:
            return String(
                localized: "Your history couldn't be prepared for analysis.",
                comment: "Analysis - error - compression failed"
            )
        case .tooLarge:
            return String(
                localized: "Your history is too large to analyse.",
                comment: "Analysis - error - payload too large"
            )
        }
    }
}

/// File-scope alias: the builder's own nested `Constants` shadows the global
/// one, and the conversion factor lives on the global.
private typealias MetricImperial = Constants.Measurement.Conversion.MetricImperialConversion

/// Builds the history payload the submit callable consumes.
///
/// A seam, so a fake can hand back a canned payload without touching Core Data
/// — see `MockHistoryExporter`.
protocol HistoryExporting: Sendable {
    /// The payload as `base64(gzip(json))`, ready to hand to the callable.
    func encodedPayload(context: NSManagedObjectContext) throws -> String
}

/// Exports the user's whole training history in the shape
/// `history_analysis_submit` consumes, documented in `docs/history-analysis-api.md`.
///
/// Four details here are load-bearing, and each one corrupts the report quietly
/// rather than failing loudly if it's wrong: weights go out in *display* units
/// (Core Data stores kilograms), one lift row is a set-group rather than a set,
/// `weight: 0` means bodyweight, and `day` is the local calendar day.
struct HistoryPayloadBuilder: HistoryExporting {

    private enum Constants {
        /// Server's `MAX_PAYLOAD_BYTES`, checked here so an oversized history
        /// fails on the phone instead of after an upload.
        static let maximumCompressedBytes = 900_000
        /// Faulting thousands of lifts one at a time is the difference between
        /// a snappy export and several seconds of stall.
        static let fetchBatchSize = 200
        /// Prefix that turns a Core Data UUID into the payload's exercise id.
        static let exerciseIdentifierPrefix = "ex-"
    }

    private let units: Settings.Units
    private let timeZone: TimeZone
    private let calendar: Calendar
    /// Only lifts in this interval (end exclusive) are exported; `nil` is the
    /// whole history. The Year in Review sends a single calendar year.
    private let dateInterval: DateInterval?

    init(
        units: Settings.Units = Settings.shared.units,
        timeZone: TimeZone = .current,
        calendar: Calendar = .current,
        dateInterval: DateInterval? = nil
    ) {
        self.units = units
        self.timeZone = timeZone
        self.calendar = calendar
        self.dateInterval = dateInterval
    }

    /// The payload as `base64(gzip(json))`, ready to hand to the callable.
    func encodedPayload(context: NSManagedObjectContext) throws -> String {
        let payload = try self.payload(context: context)
        let json = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        guard let compressed = json.gzipped() else {
            throw HistoryPayloadError.compressionFailed
        }
        guard compressed.count <= Constants.maximumCompressedBytes else {
            throw HistoryPayloadError.tooLarge(bytes: compressed.count)
        }
        return compressed.base64EncodedString()
    }

    /// The payload as a JSON object. Separated from the encoding so the shape
    /// can be asserted in tests without decompressing anything.
    func payload(context: NSManagedObjectContext) throws -> [String: Any] {
        let lifts = try fetchLifts(context: context)
        guard !lifts.isEmpty else {
            throw HistoryPayloadError.noHistory
        }

        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.timeZone = timeZone
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        let timestampFormatter = ISO8601DateFormatter()
        timestampFormatter.timeZone = TimeZone(identifier: "UTC")

        var exercisesUsed = [String: Exercise]()
        var liftRows = [[String: Any]]()

        for lift in lifts {
            // A lift with no exercise or no timestamp can't be placed in the
            // history; the server would drop it as an orphan anyway.
            guard let exercise = lift.exercise, let exerciseId = exercise.id, let timestamp = lift.timestamp else {
                continue
            }
            let identifier = Constants.exerciseIdentifierPrefix + exerciseId.uuidString
            exercisesUsed[identifier] = exercise

            liftRows.append([
                "id": (lift.id ?? UUID()).uuidString,
                "exerciseId": identifier,
                "day": dayFormatter.string(from: timestamp),
                "ts": timestampFormatter.string(from: timestamp),
                "sets": Int(lift.sets),
                "reps": Int(lift.reps),
                "weight": displayWeight(lift.weight),
                "notes": lift.notes ?? NSNull()
            ])
        }

        guard !liftRows.isEmpty else {
            throw HistoryPayloadError.noHistory
        }

        // Only exercises with lifts. The app seeds hundreds it has never
        // touched, and sending those presents a catalogue as training history.
        let exerciseRows: [[String: Any]] = exercisesUsed.map { identifier, exercise in
            [
                "id": identifier,
                "name": exercise.name ?? "",
                "movementType": exercise.movementType ?? NSNull()
            ]
        }

        return [
            "units": units.label,
            "timezone": timeZone.identifier,
            "exportedAt": timestampFormatter.string(from: Date()),
            "exercises": exerciseRows,
            "lifts": liftRows
        ]
    }

    private func fetchLifts(context: NSManagedObjectContext) throws -> [Lift] {
        let request: NSFetchRequest<Lift> = Lift.fetchRequest()
        request.sortDescriptors = [Lift.CoreData.SortDescriptor.timestamp(ascending: true)]
        if let dateInterval {
            request.predicate = NSPredicate(
                format: "%K >= %@ AND %K < %@",
                #keyPath(Lift.timestamp), dateInterval.start as NSDate,
                #keyPath(Lift.timestamp), dateInterval.end as NSDate
            )
        }
        request.fetchBatchSize = Constants.fetchBatchSize
        request.relationshipKeyPathsForPrefetching = [#keyPath(Lift.exercise)]
        return try context.fetch(request)
    }

    /// Core Data stores kilograms; the payload carries whatever the user reads.
    private func displayWeight(_ weight: Float) -> Float {
        guard units == .imperial else {
            return weight
        }
        return weight * MetricImperial.factor
    }
}
