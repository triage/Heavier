//
//  RecommendedLiftServiceTests.swift
//  Heavier
//
//  Created by Eric Schulte on 12/14/25.
//

import XCTest
@testable import Heavier

final class RecommendedLiftServiceTests: XCTestCase {
    
    // Mock lift for testing
    struct MockLift: AnyLift {
        var sets: Int16
        var reps: Int16
        var weight: Float
        var timestamp: Date?
    }
    
    var service: RecommendedLiftService!
    
    override func setUp() {
        super.setUp()
        // We need a minimal Exercise object; using nil for testing grouping logic only
        // In real tests, you'd want to use a proper Core Data test context
    }
    
    // MARK: - groupLiftsByDateCombinedByWeightAndReps Tests
    
    @MainActor func testEmptyLiftsArray() {
        // Given
        let lifts: [AnyLift] = []
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertTrue(result.isEmpty, "Empty lifts array should return empty result")
    }
    
    @MainActor func testSingleLift() {
        // Given
        let date = Date()
        let lifts: [AnyLift] = [
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: date)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 1, "Should have one date entry")
        
        let entry = result[0]
        XCTAssertNotNil(entry["date"])
        
        guard let liftsArray = entry["lifts"] as? [[String: Any]] else {
            XCTFail("lifts should be an array of dictionaries")
            return
        }
        
        XCTAssertEqual(liftsArray.count, 1, "Should have one lift entry")
        
        let lift = liftsArray[0]
        XCTAssertEqual(lift["sets"] as? Int, 3)
        XCTAssertEqual(lift["reps"] as? Int, 10)
        XCTAssertNotNil(lift["weight"])
    }
    
    @MainActor func testCombineSetsWithSameWeightAndReps() {
        // Given
        let date = Date()
        let lifts: [AnyLift] = [
            MockLift(sets: 1, reps: 10, weight: 135.0, timestamp: date),
            MockLift(sets: 2, reps: 10, weight: 135.0, timestamp: date)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 1, "Should have one date entry")
        
        let entry = result[0]
        guard let liftsArray = entry["lifts"] as? [[String: Any]] else {
            XCTFail("lifts should be an array of dictionaries")
            return
        }
        
        XCTAssertEqual(liftsArray.count, 1, "Should combine into one lift entry")
        
        let lift = liftsArray[0]
        XCTAssertEqual(lift["sets"] as? Int, 3, "Sets should be combined: 1 + 2 = 3")
        XCTAssertEqual(lift["reps"] as? Int, 10)
    }
    
    @MainActor func testDifferentWeightNotCombined() {
        // Given
        let date = Date()
        let lifts: [AnyLift] = [
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: date),
            MockLift(sets: 3, reps: 10, weight: 145.0, timestamp: date)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 1, "Should have one date entry")
        
        let entry = result[0]
        guard let liftsArray = entry["lifts"] as? [[String: Any]] else {
            XCTFail("lifts should be an array of dictionaries")
            return
        }
        
        XCTAssertEqual(liftsArray.count, 2, "Different weights should not be combined")
    }
    
    @MainActor func testDifferentRepsNotCombined() {
        // Given
        let date = Date()
        let lifts: [AnyLift] = [
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: date),
            MockLift(sets: 3, reps: 8, weight: 135.0, timestamp: date)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 1, "Should have one date entry")
        
        let entry = result[0]
        guard let liftsArray = entry["lifts"] as? [[String: Any]] else {
            XCTFail("lifts should be an array of dictionaries")
            return
        }
        
        XCTAssertEqual(liftsArray.count, 2, "Different reps should not be combined")
    }
    
    @MainActor func testMultipleDates() {
        // Given
        let calendar = Calendar.current
        let today = Date()
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        
        let lifts: [AnyLift] = [
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: today),
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: yesterday)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 2, "Should have two date entries")
        
        // Verify each date has its lifts
        for entry in result {
            XCTAssertNotNil(entry["date"])
            guard let liftsArray = entry["lifts"] as? [[String: Any]] else {
                XCTFail("lifts should be an array of dictionaries")
                return
            }
            XCTAssertEqual(liftsArray.count, 1, "Each date should have one lift entry")
        }
    }
    
    @MainActor func testComplexScenario() {
        // Given
        let date = Date()
        let lifts: [AnyLift] = [
            // Same weight and reps - should combine to 5 sets
            MockLift(sets: 2, reps: 10, weight: 135.0, timestamp: date),
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: date),
            
            // Different weight - separate entry
            MockLift(sets: 3, reps: 8, weight: 145.0, timestamp: date),
            
            // Different reps - separate entry
            MockLift(sets: 2, reps: 12, weight: 135.0, timestamp: date)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 1, "Should have one date entry")
        
        let entry = result[0]
        guard let liftsArray = entry["lifts"] as? [[String: Any]] else {
            XCTFail("lifts should be an array of dictionaries")
            return
        }
        
        XCTAssertEqual(liftsArray.count, 3, "Should have three distinct lift combinations")
        
        // Find the combined lift (135 lbs, 10 reps)
        let combinedLift = liftsArray.first { lift in
            (lift["reps"] as? Int) == 10 && (lift["sets"] as? Int) == 5
        }
        XCTAssertNotNil(combinedLift, "Should find the combined lift with 5 sets")
    }
    
    @MainActor func testLiftsWithoutTimestampAreIgnored() {
        // Given
        let date = Date()
        let lifts: [AnyLift] = [
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: date),
            MockLift(sets: 2, reps: 10, weight: 135.0, timestamp: nil) // No timestamp
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 1, "Should have one date entry")
        
        let entry = result[0]
        guard let liftsArray = entry["lifts"] as? [[String: Any]] else {
            XCTFail("lifts should be an array of dictionaries")
            return
        }
        
        XCTAssertEqual(liftsArray.count, 1, "Should only include lift with timestamp")
        
        let lift = liftsArray[0]
        XCTAssertEqual(lift["sets"] as? Int, 3, "Should only have the lift with timestamp (3 sets)")
    }
    
    @MainActor func testDateFormatting() {
        // Given
        let dateFormatter = DateFormatter()
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormatter.dateFormat = "yyyy-MM-dd"
        
        let dateString = "2025-12-14"
        let date = dateFormatter.date(from: dateString)!
        
        let lifts: [AnyLift] = [
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: date)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 1, "Should have one date entry")
        
        let entry = result[0]
        XCTAssertEqual(entry["date"] as? String, dateString, "Date should be in yyyy-MM-dd format")
    }
    
    @MainActor func testMultipleDatesWithCombinedLifts() {
        // Given
        let calendar = Calendar.current
        let today = Date()
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: today)!
        
        let lifts: [AnyLift] = [
            // Today: 3 lifts at 135lbs x 10 reps (should combine to 6 sets)
            MockLift(sets: 2, reps: 10, weight: 135.0, timestamp: today),
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: today),
            MockLift(sets: 1, reps: 10, weight: 135.0, timestamp: today),
            
            // Today: 2 lifts at 145lbs x 8 reps (should combine to 5 sets)
            MockLift(sets: 3, reps: 8, weight: 145.0, timestamp: today),
            MockLift(sets: 2, reps: 8, weight: 145.0, timestamp: today),
            
            // Yesterday: 2 lifts at 135lbs x 10 reps (should combine to 4 sets)
            MockLift(sets: 1, reps: 10, weight: 135.0, timestamp: yesterday),
            MockLift(sets: 3, reps: 10, weight: 135.0, timestamp: yesterday),
            
            // Yesterday: 1 lift at 140lbs x 12 reps (no combining)
            MockLift(sets: 3, reps: 12, weight: 140.0, timestamp: yesterday),
            
            // Two days ago: 3 lifts at 125lbs x 10 reps (should combine to 7 sets)
            MockLift(sets: 2, reps: 10, weight: 125.0, timestamp: twoDaysAgo),
            MockLift(sets: 3, reps: 10, weight: 125.0, timestamp: twoDaysAgo),
            MockLift(sets: 2, reps: 10, weight: 125.0, timestamp: twoDaysAgo)
        ]
        let service = RecommendedLiftService(exercise: Exercise(), recommendedLift: nil)
        
        // When
        let result = service.groupLiftsByDateCombinedByWeightAndReps(lifts: lifts)
        
        // Then
        XCTAssertEqual(result.count, 3, "Should have three date entries")
        
        // Verify structure and combinations for each date
        for entry in result {
            guard let dateString = entry["date"] as? String,
                  let liftsArray = entry["lifts"] as? [[String: Any]] else {
                XCTFail("Invalid entry structure")
                return
            }
            
            // Verify today's lifts
            if dateString == formatDate(today) {
                XCTAssertEqual(liftsArray.count, 2, "Today should have 2 distinct lift combinations")
                
                // Find 135lbs x 10 reps combination (should be 6 sets)
                let lift135 = liftsArray.first { lift in
                    (lift["reps"] as? Int) == 10 && (lift["sets"] as? Int) == 6
                }
                XCTAssertNotNil(lift135, "Should find 135lbs x 10 reps with 6 combined sets")
                
                // Find 145lbs x 8 reps combination (should be 5 sets)
                let lift145 = liftsArray.first { lift in
                    (lift["reps"] as? Int) == 8 && (lift["sets"] as? Int) == 5
                }
                XCTAssertNotNil(lift145, "Should find 145lbs x 8 reps with 5 combined sets")
            }
            
            // Verify yesterday's lifts
            if dateString == formatDate(yesterday) {
                XCTAssertEqual(liftsArray.count, 2, "Yesterday should have 2 distinct lift combinations")
                
                // Find 135lbs x 10 reps combination (should be 4 sets)
                let lift135 = liftsArray.first { lift in
                    (lift["reps"] as? Int) == 10 && (lift["sets"] as? Int) == 4
                }
                XCTAssertNotNil(lift135, "Should find 135lbs x 10 reps with 4 combined sets")
                
                // Find 140lbs x 12 reps (should be 3 sets, not combined)
                let lift140 = liftsArray.first { lift in
                    (lift["reps"] as? Int) == 12 && (lift["sets"] as? Int) == 3
                }
                XCTAssertNotNil(lift140, "Should find 140lbs x 12 reps with 3 sets")
            }
            
            // Verify two days ago lifts
            if dateString == formatDate(twoDaysAgo) {
                XCTAssertEqual(liftsArray.count, 1, "Two days ago should have 1 lift combination")
                
                // Find 125lbs x 10 reps combination (should be 7 sets)
                let lift125 = liftsArray.first { lift in
                    (lift["reps"] as? Int) == 10 && (lift["sets"] as? Int) == 7
                }
                XCTAssertNotNil(lift125, "Should find 125lbs x 10 reps with 7 combined sets")
            }
        }
    }
    
    // Helper method to format dates consistently with the service
    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
