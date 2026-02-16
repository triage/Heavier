//
//  Exercise+ExactMatch.swift
//  Heavier
//
//  Created by Eric Schulte on 11/24/24.
//

import Foundation
import CoreData
import AppIntents

extension Exercise.CoreData {
    static func findExactMatch(name: String, caseSensitive: Bool, context: NSManagedObjectContext) throws -> Exercise? {
        do {
            guard let query = Exercise.CoreData.exactMatch(name, caseSensitive: caseSensitive),
                  let exactMatches = try? context.fetch(query) else {
                throw AppIntentError.Unrecoverable.entityNotFound
            }
            // look for exact match
            if let found = exactMatches.first, exactMatches.count == 1 {
                return found
            }
            return nil
        } catch (let error) {
            throw error
        }
    }
    
    static func fuzzyMatch(name: String, context: NSManagedObjectContext) throws -> Exercise? {
        do {
            let fetchRequest = Exercise.fetchRequest()
            let list = try context.fetch(fetchRequest)
            if let result = Heavier.fuzzyMatch(query: name, list: list) as? Exercise {
                print("Closest match: \(result)") // Output: "lat pull-down"
                return result
            } else {
                print("No matches found.")
                return nil
            }
        }
    }
}

protocol AnyExercise {
    var name: String? { get }
}

extension Exercise: AnyExercise {}

/// Maximum allowed Levenshtein distance as a fraction of the longer string's length.
/// Matches with a distance exceeding this ratio are rejected as too dissimilar.
/// A value of 0.5 allows up to 50% of characters to differ, accommodating typos
/// and voice-recognition errors while rejecting unrelated queries.
private let maximumDistanceRatio = 0.5

func fuzzyMatch(query: String, list: [AnyExercise]) -> AnyExercise? {
    guard !list.isEmpty else { return nil }

    // Function to calculate Levenshtein Distance
    func levenshtein(_ a: String, _ b: String) -> Int {
        let aCount = a.count
        let bCount = b.count
        let aArray = Array(a)
        let bArray = Array(b)

        var matrix = Array(repeating: Array(repeating: 0, count: bCount + 1), count: aCount + 1)

        for i in 0...aCount {
            matrix[i][0] = i
        }
        for j in 0...bCount {
            matrix[0][j] = j
        }

        for i in 1...aCount {
            for j in 1...bCount {
                if aArray[i - 1] == bArray[j - 1] {
                    matrix[i][j] = matrix[i - 1][j - 1]
                } else {
                    matrix[i][j] = min(
                        matrix[i - 1][j] + 1, // Deletion
                        matrix[i][j - 1] + 1, // Insertion
                        matrix[i - 1][j - 1] + 1 // Substitution
                    )
                }
            }
        }

        return matrix[aCount][bCount]
    }

    // Find the closest match
    var closestMatch: AnyExercise? = nil
    var smallestDistance = Int.max

    for item in list {
        guard let name = item.name?.lowercased() else {
            continue
        }
        let distance = levenshtein(query.lowercased(), name)
        if distance < smallestDistance {
            smallestDistance = distance
            closestMatch = item
        }
    }

    // Reject matches that are too dissimilar based on the distance ratio
    guard let match = closestMatch, let matchName = match.name else {
        return nil
    }
    let maxLength = max(query.count, matchName.count)
    let threshold = Int(Double(maxLength) * maximumDistanceRatio)
    guard smallestDistance <= threshold else {
        return nil
    }

    return closestMatch
}
