//
//  HeadlessWaitTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit

/// `HeadlessWait.until`: a condition that holds at once, one that holds after a few polls, one
/// that never holds, and one that throws. `HeadlessWait.untilChanged`: the stale condition `until`
/// passes on, and what it reads when.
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

	// MARK: - untilChanged

	/// A model whose `submit` starts work that finishes later, as a control that starts a `Task`.
	@MainActor
	private final class LoginModel {
		var attempts = 0
		var isLoading = false
		var error: String? = "wrong password"
		/// Nil: `submit` starts nothing, as a button that is disabled.
		var work: Task<Void, Never>?

		func submit(startsWork: Bool) {
			guard startsWork else { return }
			isLoading = true
			work = Task { @MainActor in
				try? await Task.sleep(for: .milliseconds(20))
				attempts += 1
				error = "account locked"
				isLoading = false
			}
		}
	}

	/// The trap: after an earlier attempt, "not loading, and an error is shown" already holds, so
	/// `until` passes on it though the trigger did nothing. `untilChanged` does not.
	func testUntilPassesOnAStaleConditionAndUntilChangedDoesNot() async throws {
		let model = LoginModel()
		let finished: @MainActor () -> Bool = { model.isLoading == false && model.error != nil }

		model.submit(startsWork: false)
		let stale = try await HeadlessWait.until(timeout: .milliseconds(50), pollInterval: .milliseconds(5), finished)
		XCTAssertTrue(stale, "until cannot tell the last attempt's result from this one's")

		let changed = try await HeadlessWait.untilChanged(
			timeout: .milliseconds(50), pollInterval: .milliseconds(5),
			{ model.attempts },
			after: { model.submit(startsWork: false) },
			until: finished
		)
		XCTAssertFalse(changed, "nothing started, so nothing is reported as finished")
		XCTAssertEqual(model.error, "wrong password")
	}

	func testUntilChangedReturnsOnceTheValueDiffersAndTheWorkIsDone() async throws {
		let model = LoginModel()
		let changed = try await HeadlessWait.untilChanged(
			timeout: .seconds(5), pollInterval: .milliseconds(1),
			{ model.attempts },
			after: { model.submit(startsWork: true) },
			until: { model.isLoading == false }
		)
		XCTAssertTrue(changed)
		XCTAssertEqual(model.attempts, 1)
		XCTAssertEqual(model.error, "account locked", "this attempt's result, not the one before it")
	}

	/// The value is read once before the trigger; `done` is not asked until it differs.
	func testUntilChangedReadsBeforeTheTriggerAndAsksDoneOnlyAfterTheChange() async throws {
		var events: [String] = []
		var value = 0
		var polls = 0
		let changed = try await HeadlessWait.untilChanged(
			timeout: .seconds(5), pollInterval: .milliseconds(1),
			{
				events.append("read \(value)")
				polls += 1
				if polls == 4 { value = 1 }
				return value
			},
			after: { events.append("trigger") },
			until: {
				events.append("done")
				return true
			}
		)
		XCTAssertTrue(changed)
		XCTAssertEqual(events, ["read 0", "trigger", "read 0", "read 0", "read 0", "done"])
	}

	/// Without `until`, the change alone ends the wait; a value that never changes is a timeout.
	func testUntilChangedWithoutACompletionWaitsForTheChangeAlone() async throws {
		var value = "a"
		let changed = try await HeadlessWait.untilChanged(timeout: .seconds(5), { value }, after: { value = "b" })
		XCTAssertTrue(changed, "a trigger that changes the value at once is seen on the first poll")
		let unchanged = try await HeadlessWait.untilChanged(timeout: .milliseconds(30), pollInterval: .milliseconds(5), { value }, after: {})
		XCTAssertFalse(unchanged)
	}

	/// Compile-only, for the forms docs/API.md names: the parameters are `@MainActor` function
	/// types, which are `@Sendable`, so a closure stored as `() -> Void` is passed through a
	/// literal that calls it; one stored as `@MainActor () -> Void` and a method reference convert
	/// as they are in the Swift 6 language mode, which this package builds in.
	func testUntilChangedTakesAStoredClosureThroughALiteral() async throws {
		@MainActor final class Model {
			var attempts = 0
			var onTap: () -> Void = {}
			var onMainTap: @MainActor () -> Void = {}
			func tap() { attempts += 1 }
		}
		let model = Model()
		model.onTap = { model.attempts += 1 }
		model.onMainTap = { model.attempts += 1 }
		let throughALiteral = try await HeadlessWait.untilChanged(timeout: .seconds(5), { model.attempts }, after: { model.onTap() })
		let isolated = try await HeadlessWait.untilChanged(timeout: .seconds(5), { model.attempts }, after: model.onMainTap)
		let method = try await HeadlessWait.untilChanged(timeout: .seconds(5), { model.attempts }, after: model.tap)
		XCTAssertEqual([throughALiteral, isolated, method], [true, true, true])
		XCTAssertEqual(model.attempts, 3)
	}

	/// A task already cancelled runs no trigger: the side effect is not started for nobody.
	func testUntilChangedInACancelledTaskDoesNotRunTheTrigger() async {
		var value = 0
		var reads = 0
		let task = Task { @MainActor in
			withUnsafeCurrentTask { $0?.cancel() }
			return try await HeadlessWait.untilChanged(timeout: .seconds(5), { reads += 1; return value }, after: { value += 1 })
		}
		do {
			let changed = try await task.value
			XCTFail("expected a cancellation, got \(changed)")
		} catch {
			XCTAssertTrue(error is CancellationError, "\(error)")
		}
		XCTAssertEqual(value, 0, "the trigger did not run")
		XCTAssertEqual(reads, 0)
	}

	/// Cancelled while the trigger runs, with the value already changed and nothing left to wait
	/// for: the wait throws, where the first poll would otherwise report success.
	func testUntilChangedCancelledDuringTheTriggerThrowsInsteadOfReportingSuccess() async {
		var value = 0
		var asked = 0
		let task = Task { @MainActor in
			try await HeadlessWait.untilChanged(
				timeout: .seconds(5),
				{ value },
				after: {
					value += 1
					withUnsafeCurrentTask { $0?.cancel() }
				},
				until: { asked += 1; return true }
			)
		}
		do {
			let changed = try await task.value
			XCTFail("expected a cancellation, got \(changed)")
		} catch {
			XCTAssertTrue(error is CancellationError, "\(error)")
		}
		XCTAssertEqual(value, 1, "the trigger ran: it was not cancelled before it")
		XCTAssertEqual(asked, 0, "the completion is not asked once the task is cancelled")
	}

	func testUntilChangedRethrowsTheTriggersErrorWithoutWaiting() async {
		var reads = 0
		do {
			_ = try await HeadlessWait.untilChanged(timeout: .seconds(5), { reads += 1; return reads }, after: { throw Failure() })
			XCTFail("expected the trigger's error")
		} catch {
			XCTAssertEqual(error as? Failure, Failure())
		}
		XCTAssertEqual(reads, 1, "read once, before the trigger")
	}
}
