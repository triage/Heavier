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
        let fetchRequest = Exercise.fetchRequest()
        let list = try context.fetch(fetchRequest)
        if let result = Heavier.fuzzyMatch(query: name, list: list) as? Exercise {
            return result
        }
        return nil
    }

    /// Returns up to `limit` local exercise names whose tokens overlap with the query.
    /// Used to build a short candidate list that can be sent to the cloud LLM for
    /// disambiguation without shipping the entire on-device vocabulary.
    static func tokenFilteredCandidateNames(query: String, context: NSManagedObjectContext, limit: Int = 20) -> [String] {
        let queryTokens = Set(ExerciseNameTokens.tokenize(query))
        guard !queryTokens.isEmpty else { return [] }

        let fetchRequest = Exercise.fetchRequest()
        fetchRequest.sortDescriptors = [
            NSSortDescriptor(keyPath: \Exercise.relevance, ascending: false),
            NSSortDescriptor(keyPath: \Exercise.name, ascending: true)
        ]
        guard let all = try? context.fetch(fetchRequest) else { return [] }

        var picked: [String] = []
        for exercise in all {
            guard let name = exercise.name else { continue }
            let nameTokens = Set(ExerciseNameTokens.tokenize(name))
            if !queryTokens.isDisjoint(with: nameTokens) {
                picked.append(name)
                if picked.count >= limit { break }
            }
        }
        return picked
    }
}

protocol AnyExercise {
    var name: String? { get }
}

extension Exercise: AnyExercise {}

/// Tokenization and the discriminating-token gate used by `fuzzyMatch`.
/// Mirrors the cloud-side rule in `API/functions/vocabulary.py` so that
/// "calf extensions" does not snap to "leg extensions" locally either.
/// Language-neutral: relies on Unicode letter classification and a minimum
/// token length rather than per-language stopword sets.
enum ExerciseNameTokens {
    /// Tokens shorter than this are dropped before applying the gate. Filters
    /// out language-agnostic function words ("of", "de", "の") without needing
    /// a per-language stopword list — discriminating exercise words across
    /// English / Spanish / German / Japanese are at least 3 characters.
    static let minTokenLength = 3

    /// Lowercase, split on any non-letter (Unicode), drop short tokens.
    /// `Character.isLetter` matches Latin, Cyrillic, Greek, Han, Kana, etc.
    static func tokenize(_ text: String) -> [String] {
        let lower = text.lowercased()
        var tokens: [String] = []
        var current = ""
        for char in lower {
            if char.isLetter {
                current.append(char)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens.filter { $0.count >= minTokenLength }
    }

    /// Every query token must be covered by some candidate token:
    /// equal, substring (when the longer is ≥4 chars), or Levenshtein within
    /// a length-scaled tolerance. Substring handles inflection across
    /// languages (extension ⊂ extensions, Übung ⊂ Übungen, press ⊂ presses)
    /// without language-specific stemming.
    static func hasTokenCoverage(query: String, candidate: String) -> Bool {
        let queryTokens = tokenize(query)
        let candidateTokens = tokenize(candidate)
        guard !queryTokens.isEmpty else { return true }
        guard !candidateTokens.isEmpty else { return false }

        for qt in queryTokens {
            var covered = false
            for ct in candidateTokens {
                if qt == ct {
                    covered = true; break
                }
                if qt.count >= 4 && ct.contains(qt) {
                    covered = true; break
                }
                if ct.count >= 4 && qt.contains(ct) {
                    covered = true; break
                }
                let tolerance = max(1, min(qt.count, ct.count) / 4)
                if levenshteinDistance(qt, ct) <= tolerance {
                    covered = true; break
                }
            }
            if !covered { return false }
        }
        return true
    }
}

private func levenshteinDistance(_ a: String, _ b: String) -> Int {
    let aArr = Array(a)
    let bArr = Array(b)
    let aCount = aArr.count
    let bCount = bArr.count
    if aCount == 0 { return bCount }
    if bCount == 0 { return aCount }
    var matrix = Array(repeating: Array(repeating: 0, count: bCount + 1), count: aCount + 1)
    for i in 0...aCount { matrix[i][0] = i }
    for j in 0...bCount { matrix[0][j] = j }
    for i in 1...aCount {
        for j in 1...bCount {
            if aArr[i - 1] == bArr[j - 1] {
                matrix[i][j] = matrix[i - 1][j - 1]
            } else {
                matrix[i][j] = min(
                    matrix[i - 1][j] + 1,
                    matrix[i][j - 1] + 1,
                    matrix[i - 1][j - 1] + 1
                )
            }
        }
    }
    return matrix[aCount][bCount]
}

func fuzzyMatch(query: String, list: [AnyExercise]) -> AnyExercise? {
    guard !list.isEmpty else { return nil }

    var bestMatch: AnyExercise? = nil
    var bestDistance = Int.max
    let queryLower = query.lowercased()

    for item in list {
        guard let name = item.name?.lowercased() else { continue }
        // Discriminating-token gate first — blocks "calf" snapping to "leg".
        guard ExerciseNameTokens.hasTokenCoverage(query: query, candidate: name) else {
            continue
        }
        let distance = levenshteinDistance(queryLower, name)
        if distance < bestDistance {
            bestDistance = distance
            bestMatch = item
        }
    }

    return bestMatch
}
