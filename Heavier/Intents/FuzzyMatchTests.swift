//
//  FuzzyMatchTests.swift
//  Heavier
//
//  Created by Eric Schulte on 12/13/25.
//

import XCTest
import CoreData
@testable import Heavier

final class FuzzyMatchTests: XCTestCase {
    
    // Mock exercise for testing
    struct MockExercise: AnyExercise {
        var name: String?
    }
    
    func testLatPullDownHyphenNormalization() {
        // The "Let's" → "lat" voice misrecognition is handled by the LLM
        // upstream now; fuzzyMatch sees the cleaned form. This test covers
        // the still-useful local responsibility: matching across hyphen vs
        // whitespace.
        let exercises: [AnyExercise] = [
            MockExercise(name: "Lat pull-down"),
            MockExercise(name: "Pullups"),
        ]

        let result = fuzzyMatch(query: "lat pull down", list: exercises)

        XCTAssertEqual(result?.name, "Lat pull-down")
    }
    
    func testFuzzyMatchExactMatch() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Bench Press"),
            MockExercise(name: "Deadlift"),
            MockExercise(name: "Back Squat")
        ]
        
        // When
        let result = fuzzyMatch(query: "deadlift", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Deadlift")
    }
    
    func testFuzzyMatchCloseSpelling() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Bench Press"),
            MockExercise(name: "Deadlift"),
            MockExercise(name: "Back Squat")
        ]
        
        // When - "deadlift" with typo
        let result = fuzzyMatch(query: "dedlift", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Deadlift")
    }
    
    func testFuzzyMatchPartialMatch() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Romanian Deadlift"),
            MockExercise(name: "Deadlift"),
            MockExercise(name: "Sumo Deadlift")
        ]
        
        // When - searching for "deadlift" should match closest
        let result = fuzzyMatch(query: "deadlift", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Deadlift")
    }
    
    func testFuzzyMatchCaseInsensitive() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "BENCH PRESS"),
            MockExercise(name: "deadlift"),
            MockExercise(name: "Back Squat")
        ]
        
        // When
        let result1 = fuzzyMatch(query: "bench press", list: exercises)
        let result2 = fuzzyMatch(query: "DEADLIFT", list: exercises)
        
        // Then
        XCTAssertNotNil(result1)
        XCTAssertEqual(result1?.name, "BENCH PRESS")
        XCTAssertNotNil(result2)
        XCTAssertEqual(result2?.name, "deadlift")
    }
    
    func testFuzzyMatchEmptyList() {
        // Given
        let exercises: [AnyExercise] = []
        
        // When
        let result = fuzzyMatch(query: "deadlift", list: exercises)
        
        // Then
        XCTAssertNil(result)
    }
    
    func testFuzzyMatchWithNilNames() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: nil),
            MockExercise(name: "Deadlift"),
            MockExercise(name: nil)
        ]
        
        // When
        let result = fuzzyMatch(query: "deadlift", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Deadlift")
    }
    
    func testFuzzyMatchMultipleTypos() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Romanian Deadlift"),
            MockExercise(name: "Bench Press"),
            MockExercise(name: "Lat Pull-down")
        ]
        
        // When - "lat pull-down" with multiple typos
        let result = fuzzyMatch(query: "lat pul don", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Lat Pull-down")
    }
    
    func testFuzzyMatchSimilarNames() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Squat"),
            MockExercise(name: "Front Squat"),
            MockExercise(name: "Back Squat"),
            MockExercise(name: "Sumo Squat")
        ]
        
        // When
        let result = fuzzyMatch(query: "squat", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Squat") // Exact match should win
    }
    
    func testFuzzyMatchWithSpaces() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Bench Press"),
            MockExercise(name: "Leg Press"),
            MockExercise(name: "Shoulder Press")
        ]
        
        // When
        let result = fuzzyMatch(query: "benchpress", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Bench Press")
    }
    
    func testFuzzyMatchLevenshteinDistance() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "abc"),      // distance 3 from "def"
            MockExercise(name: "def"),      // distance 0 from "def"
            MockExercise(name: "deg"),      // distance 1 from "def"
            MockExercise(name: "deff")      // distance 1 from "def"
        ]
        
        // When
        let result = fuzzyMatch(query: "def", list: exercises)
        
        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "def") // Exact match has distance 0
    }
    
    func testFuzzyMatchPrefersCloserMatch() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Romanian Deadlift"),  // distance > 10
            MockExercise(name: "Deadlift"),           // distance ~2
            MockExercise(name: "Dead Lift")           // distance ~2
        ]

        // When - typo in "deadlift"
        let result = fuzzyMatch(query: "daedlift", list: exercises)

        // Then - should match one of the closer ones
        XCTAssertNotNil(result)
        XCTAssertTrue(result?.name == "Deadlift" || result?.name == "Dead Lift")
    }

    func testFuzzyMatchRejectsUnrelatedQuery() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Side Leg Raises"),
            MockExercise(name: "Bench Press"),
            MockExercise(name: "Deadlift"),
            MockExercise(name: "Back Squat")
        ]

        // When - "joke exercise" is completely unrelated to any exercise
        let result = fuzzyMatch(query: "joke exercise", list: exercises)

        // Then - should return nil, not a false match
        XCTAssertNil(result)
    }

    func testFuzzyMatchRejectsGibberish() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Bench Press"),
            MockExercise(name: "Deadlift"),
            MockExercise(name: "Back Squat")
        ]

        // When - random words that don't resemble any exercise
        let result = fuzzyMatch(query: "banana smoothie recipe", list: exercises)

        // Then
        XCTAssertNil(result)
    }

    func testFuzzyMatchAcceptsReasonableTypos() {
        // Given
        let exercises: [AnyExercise] = [
            MockExercise(name: "Bench Press"),
            MockExercise(name: "Deadlift"),
            MockExercise(name: "Back Squat")
        ]

        // When - reasonable voice-recognition errors should still match
        let result = fuzzyMatch(query: "bench pres", list: exercises)

        // Then
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.name, "Bench Press")
    }

    // MARK: - Discriminating-token gate

    func testFuzzyMatchRejectsCalfExtensionsAgainstLegExtension() {
        // The original bug: "calf extensions" was snapped to "leg extension"
        // because Levenshtein distance was within the 0.5 ratio. The
        // discriminating-token gate must reject this.
        let exercises: [AnyExercise] = [
            MockExercise(name: "Leg Extension"),
            MockExercise(name: "Hamstring Curl")
        ]

        let result = fuzzyMatch(query: "calf extensions", list: exercises)

        XCTAssertNil(result)
    }

    func testFuzzyMatchAcceptsBenchPressAgainstBarbellBenchPress() {
        // The user says "bench press" but locally has "Barbell Bench Press".
        // Token coverage is satisfied: every query token appears in the candidate.
        let exercises: [AnyExercise] = [
            MockExercise(name: "Barbell Bench Press"),
            MockExercise(name: "Leg Extension")
        ]

        let result = fuzzyMatch(query: "bench press", list: exercises)

        XCTAssertEqual(result?.name, "Barbell Bench Press")
    }

    func testFuzzyMatchRejectsFrontSquatAgainstBackSquat() {
        let exercises: [AnyExercise] = [
            MockExercise(name: "Back Squat"),
            MockExercise(name: "Goblet Squat")
        ]

        let result = fuzzyMatch(query: "front squat", list: exercises)

        XCTAssertNil(result)
    }

    func testTokenCoverageHandlesPlurals() {
        XCTAssertTrue(ExerciseNameTokens.hasTokenCoverage(
            query: "calf extensions",
            candidate: "calf extension"
        ))
    }

    func testTokenCoverageRejectsDisjointAnatomy() {
        XCTAssertFalse(ExerciseNameTokens.hasTokenCoverage(
            query: "calf extensions",
            candidate: "leg extension"
        ))
    }

    func testTokenCoverageDistinguishesPushUpFromPushPress() {
        // "up" is a meaningful short token; dropping it would let "push up"
        // incorrectly snap to "push press".
        XCTAssertFalse(ExerciseNameTokens.hasTokenCoverage(
            query: "push up",
            candidate: "push press"
        ))
        XCTAssertTrue(ExerciseNameTokens.hasTokenCoverage(
            query: "push up",
            candidate: "push-up"
        ))
    }

    func testTokenCoverageHandlesShortCJKNames() {
        // 懸垂 (pull-up), 深蹲 (Chinese squat), and single-kana names like ス
        // are all preserved because there is no minimum length filter.
        XCTAssertTrue(ExerciseNameTokens.hasTokenCoverage(
            query: "懸垂",
            candidate: "懸垂"
        ))
        XCTAssertFalse(ExerciseNameTokens.hasTokenCoverage(
            query: "懸垂",
            candidate: "深蹲"
        ))
        XCTAssertTrue(ExerciseNameTokens.hasTokenCoverage(
            query: "ス",
            candidate: "ス"
        ))
    }

    func testTokenizeStripsApostrophes() {
        // "let's" becomes one token "lets" (not ["let", "s"]) so contractions
        // don't leave a stray single-letter token the gate cannot cover.
        XCTAssertEqual(ExerciseNameTokens.tokenize("let's"), ["lets"])
        XCTAssertEqual(ExerciseNameTokens.tokenize("don\u{2019}t"), ["dont"])
    }
}
