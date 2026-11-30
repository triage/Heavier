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

/// The sets that worked one muscle
struct MuscleSets: Equatable {
    let muscle: Muscle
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
    /// Muscles hit, sets descending, ties in `Muscle.allCases` order
    let muscleSets: [MuscleSets]
    /// Muscles the day's movement types usually cover but nothing hit, in `Muscle.allCases`
    /// order. Empty while any exercise is untagged.
    let missedMuscles: [Muscle]
}

/// Summarizes a day's lifts, comparing them with earlier history in Core Data.
final class DaySummaryService {
    private enum Constants {
        /// How far back to look for a previous day of the same type; keeps the history fetch small
        static let similarDayLookbackDays = 90
    }

    private let context: NSManagedObjectContext
    private let calendar: Calendar

    init(context: NSManagedObjectContext, calendar: Calendar = .current) {
        self.context = context
        self.calendar = calendar
    }

    /// Summarizes the lifts that fall on `day`, up to but not including the next midnight.
    /// Returns nil when none of them has an exercise, since there is nothing to summarize.
    func summary(for lifts: [Lift], on day: Date) -> DaySummary? {
        let startOfDay = calendar.startOfDay(for: day)
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            return nil
        }
        // The day's fetch also returns a lift at exactly the next midnight
        let lifts = lifts.filter { lift in
            lift.exercise != nil && lift.timestamp.map((startOfDay..<nextDay).contains) == true
        }
        guard !lifts.isEmpty else {
            return nil
        }
        let slices = movementTypeSlices(for: lifts)
        let primaryType = primaryMovementType(in: slices)
        let muscleSets = muscleSets(for: lifts)

        return DaySummary(
            exerciseCount: Set(lifts.compactMap { $0.exercise?.objectID }).count,
            setCount: lifts.reduce(0) { $0 + Int($1.sets) },
            repCount: lifts.reps,
            volumeKg: lifts.volume,
            movementTypeSlices: slices,
            primaryMovementType: primaryType,
            volumeChangeVsLastSimilar: primaryType.flatMap {
                volumeChange(from: lifts.volume, on: startOfDay, vsLastDayOf: $0)
            },
            newBestCount: newBestCount(for: lifts, before: startOfDay),
            muscleSets: muscleSets,
            missedMuscles: missedMuscles(for: lifts, types: slices.map(\.movementType), hit: muscleSets.map(\.muscle))
        )
    }

    /// Nil when there is no such day within the lookback, or either day has no volume
    private func volumeChange(
        from volume: Float,
        on startOfDay: Date,
        vsLastDayOf movementType: MovementType
    ) -> Double? {
        guard volume > 0,
              let previous = lastDay(of: movementType, before: startOfDay)?.volume,
              previous > 0 else {
            return nil
        }
        return Double((volume - previous) / previous)
    }

    /// The lifts of the most recent earlier day whose primary type is `movementType`
    private func lastDay(of movementType: MovementType, before startOfDay: Date) -> [Lift]? {
        guard let earliest = calendar.date(
            byAdding: .day, value: -Constants.similarDayLookbackDays, to: startOfDay
        ) else {
            return nil
        }
        let request: NSFetchRequest<Lift> = Lift.fetchRequest()
        request.predicate = Lift.CoreData.Predicate.timestampRange(earliest..<startOfDay)
        request.relationshipKeyPathsForPrefetching = [#keyPath(Lift.exercise)]
        let history = ((try? context.fetch(request)) ?? []).filter { $0.exercise != nil }
        let days = Dictionary(grouping: history) {
            calendar.startOfDay(for: $0.timestamp ?? .distantPast)
        }

        return days.keys.sorted(by: >).lazy
            .compactMap { days[$0] }
            .first { primaryMovementType(in: movementTypeSlices(for: $0)) == movementType }
    }

    /// A first time isn't a best, and neither is matching the old max. No lookback limit:
    /// a best means best ever.
    private func newBestCount(for lifts: [Lift], before startOfDay: Date) -> Int {
        let weighted = lifts.filter { $0.weight > 0 }
        return Dictionary(grouping: weighted) { $0.exercise! }
            .filter { exercise, lifts in
                guard let previousMax = heaviestWeight(of: exercise, before: startOfDay) else {
                    return false
                }
                return lifts.contains { $0.weight > previousMax }
            }
            .count
    }

    private func heaviestWeight(of exercise: Exercise, before date: Date) -> Float? {
        let request: NSFetchRequest<Lift> = Lift.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            Lift.CoreData.Predicate.exercise(exercise),
            Lift.CoreData.Predicate.timestampRange(Date.distantPast..<date)
        ])
        request.sortDescriptors = [NSSortDescriptor(key: #keyPath(Lift.weight), ascending: false)]
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first?.weight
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

    /// A lift's sets count toward each muscle its exercise works
    private func muscleSets(for lifts: [Lift]) -> [MuscleSets] {
        let sets = lifts.reduce(into: [Muscle: Int]()) { result, lift in
            for muscle in Muscle.list(from: lift.exercise?.muscles) {
                result[muscle, default: 0] += Int(lift.sets)
            }
        }
        return Muscle.allCases.enumerated()
            .compactMap { position, muscle in
                sets[muscle].map { (position: position, entry: MuscleSets(muscle: muscle, sets: $0)) }
            }
            .sorted { ($1.entry.sets, $0.position) < ($0.entry.sets, $1.position) }
            .map(\.entry)
    }

    /// One untagged exercise could be the one that hit a "missed" muscle, so claim nothing
    private func missedMuscles(for lifts: [Lift], types: [MovementType], hit: [Muscle]) -> [Muscle] {
        guard lifts.allSatisfy({ !Muscle.list(from: $0.exercise?.muscles).isEmpty }) else {
            return []
        }
        let expected = Set(types.flatMap(Muscle.expected(for:))).subtracting(hit)
        return Muscle.allCases.filter(expected.contains)
    }

    private func primaryMovementType(in slices: [MovementTypeSlice]) -> MovementType? {
        slices.first { $0.movementType != .unknown }?.movementType
    }
}
