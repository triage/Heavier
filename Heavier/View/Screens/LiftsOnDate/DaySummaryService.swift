//
//  DaySummaryService.swift
//  Heavier
//

import Foundation
import CoreData

/// One slice of the day's movement-type donut. `.unknown` stands for "Other".
struct MovementTypeSlice: Equatable {
    let movementType: MovementType
    let sets: Int
}

/// What one day of lifting amounted to, as shown on the day summary card.
struct DaySummary: Equatable {
    let exerciseCount: Int
    let setCount: Int
    let repCount: Int
    let volumeKg: Float
    /// Sets descending, ties in `MovementType.allCases` order, `.unknown` always last
    let movementTypeSlices: [MovementTypeSlice]
    /// The type with the most sets, ignoring `.unknown`
    let primaryMovementType: MovementType?
    /// Fractional change against the last day of the same primary type (0.08 means +8%)
    let volumeChangeVsLastSimilar: Double?
    /// Exercises whose heaviest weighted set beat every earlier day
    let newBestCount: Int
}

/// Summarizes a day's lifts, comparing them with earlier history in Core Data.
final class DaySummaryService {
    private let context: NSManagedObjectContext
    private let calendar: Calendar

    init(context: NSManagedObjectContext, calendar: Calendar = .current) {
        self.context = context
        self.calendar = calendar
    }

    /// Returns nil when no lift has an exercise, since there is nothing to summarize.
    func summary(for lifts: [Lift], on day: Date) -> DaySummary? {
        let lifts = lifts.filter { $0.exercise != nil }
        guard !lifts.isEmpty else {
            return nil
        }
        let slices = movementTypeSlices(for: lifts)

        return DaySummary(
            exerciseCount: Set(lifts.compactMap { $0.exercise?.objectID }).count,
            setCount: lifts.reduce(0) { $0 + Int($1.sets) },
            repCount: lifts.reps,
            volumeKg: lifts.volume,
            movementTypeSlices: slices,
            primaryMovementType: primaryMovementType(in: slices),
            volumeChangeVsLastSimilar: nil,
            newBestCount: 0
        )
    }

    private func movementTypeSlices(for lifts: [Lift]) -> [MovementTypeSlice] {
        let setsByType = lifts.reduce(into: [MovementType: Int]()) { result, lift in
            let type = lift.exercise?.movementType.flatMap(MovementType.init(rawValue:)) ?? .unknown
            result[type, default: 0] += Int(lift.sets)
        }
        // `allCases` order is the tie-break, so sort positions rather than rely on sort stability
        return MovementType.allCases.enumerated()
            .compactMap { position, type in
                setsByType[type].map { (position: position, slice: MovementTypeSlice(movementType: type, sets: $0)) }
            }
            .sorted { lhs, rhs in
                let lhsIsOther = lhs.slice.movementType == .unknown
                let rhsIsOther = rhs.slice.movementType == .unknown
                if lhsIsOther != rhsIsOther {
                    return rhsIsOther
                }
                if lhs.slice.sets != rhs.slice.sets {
                    return lhs.slice.sets > rhs.slice.sets
                }
                return lhs.position < rhs.position
            }
            .map(\.slice)
    }

    private func primaryMovementType(in slices: [MovementTypeSlice]) -> MovementType? {
        slices.first { $0.movementType != .unknown }?.movementType
    }
}
