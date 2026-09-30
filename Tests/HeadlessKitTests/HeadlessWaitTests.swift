//
//  HeadlessWaitTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit

/// `HeadlessWait.until`: a condition that holds at once, one that holds after a few polls, one
/// that never holds, and one that throws.
@MainActor
final class HeadlessWaitTests: XCTestCase {

	private struct Failure: Error, Equatable {}

	func testAConditionThatHoldsAtOnceIsEvaluatedOnce() async throws {
		var evaluations = 0
		let satisfied = try await HeadlessWait.until(timeout: .seconds(5)) {
			evaluations += 1
			return true
		}
		XCTAssertTrue(satisfied)
		XCTAssertEqual(evaluations, 1)
	}

	func testAConditionThatHoldsLaterIsPolledUntilItDoes() async throws {
		var evaluations = 0
		let satisfied = try await HeadlessWait.until(timeout: .seconds(5), pollInterval: .milliseconds(1)) {
			evaluations += 1
			return evaluations == 3
		}
		XCTAssertTrue(satisfied)
		XCTAssertEqual(evaluations, 3, "it stops polling once the condition holds")
	}

	func testAConditionThatNeverHoldsReturnsFalseAtTheTimeout() async throws {
		let clock = ContinuousClock()
		let start = clock.now
		var evaluations = 0
		let satisfied = try await HeadlessWait.until(timeout: .milliseconds(50), pollInterval: .milliseconds(5)) {
			evaluations += 1
			return false
		}
		XCTAssertFalse(satisfied, "a timeout is an answer, not an error")
		XCTAssertGreaterThanOrEqual(clock.now - start, .milliseconds(50))
		XCTAssertGreaterThan(evaluations, 1)
	}

	func testAnErrorTheConditionThrowsEndsTheWait() async {
		var evaluations = 0
		do {
			_ = try await HeadlessWait.until(timeout: .seconds(5), pollInterval: .milliseconds(1)) {
				evaluations += 1
				if evaluations == 2 { throw Failure() }
				return false
			}
			XCTFail("expected the condition's error")
		} catch {
			XCTAssertEqual(error as? Failure, Failure())
		}
		XCTAssertEqual(evaluations, 2)
	}
}
