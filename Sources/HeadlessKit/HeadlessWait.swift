//
//  HeadlessWait.swift
//  HeadlessKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation

/// Waiting for a condition, for sessions and for action handlers that must return only once their
/// effect has landed.
public enum HeadlessWait {

	/// Re-evaluates `condition` until it holds or `timeout` passes.
	///
	/// - Returns: `true` when the condition held, `false` on timeout. The timeout is an upper bound
	///   on a named condition, never the thing waited for.
	/// - Throws: whatever `condition` throws, and `CancellationError` when the task is cancelled.
	@MainActor
	public static func until(
		timeout: Duration,
		pollInterval: Duration = .milliseconds(50),
		_ condition: @MainActor () throws -> Bool
	) async throws -> Bool {
		let clock = ContinuousClock()
		let deadline = clock.now.advanced(by: timeout)
		while true {
			if try condition() { return true }
			guard clock.now < deadline else { return false }
			try await Task.sleep(for: min(pollInterval, deadline - clock.now))
		}
	}

	/// Runs `trigger`, then waits until the value `read` returns differs from what it returned just
	/// before the trigger and `done` holds.
	///
	/// For a trigger whose work is not awaited — a control that starts a `Task`, a publisher that
	/// delivers later — and whose finished state looks like the state before it: "not loading, and
	/// an error shown" is as true of the last attempt as of this one, so ``until(timeout:pollInterval:_:)``
	/// on it returns at once with the old result. The changed value proves this attempt started;
	/// `done` proves it ended.
	///
	/// `read` must return something only this operation changes, and keeps changed: an attempt
	/// counter, a result's identity, a list's revision. A flag that goes `false → true → false`
	/// between two polls is never seen, and a value something else also changes proves nothing
	/// about this trigger. `read` is evaluated once before the trigger and on every poll, `done`
	/// only once the value differs.
	///
	/// - Returns: `true` when the value differed and `done` held, `false` on timeout.
	/// - Throws: whatever `trigger` or `done` throws, and `CancellationError` when the task is
	///   cancelled. When `trigger` throws, nothing is waited for. A task already cancelled does not
	///   run `trigger`; one cancelled later, by the trigger itself included, throws instead of
	///   returning `true`, so a cancelled wait never reports the work as done.
	@MainActor
	public static func untilChanged<V: Equatable>(
		timeout: Duration,
		pollInterval: Duration = .milliseconds(50),
		_ read: @MainActor () -> V,
		after trigger: @MainActor () throws -> Void,
		until done: @MainActor () throws -> Bool = { true }
	) async throws -> Bool {
		// Before the side effect: a cancelled handler must not start work nobody will wait for.
		try Task.checkCancellation()
		let before = read()
		try trigger()
		return try await until(timeout: timeout, pollInterval: pollInterval) {
			// `until` notices a cancellation only in its sleep, after a poll that did not hold.
			try Task.checkCancellation()
			guard read() != before else { return false }
			return try done()
		}
	}

	/// One turn of the main queue: returns once everything already enqueued on it has run.
	///
	/// For a handler, or a session's `settle`, whose effect is dispatched to the main queue rather
	/// than awaited. It catches only the work enqueued before the call: a block that enqueues another
	/// is a chain of hops, and the second one may still be pending — wait for a named condition with
	/// ``until(timeout:pollInterval:_:)`` instead. Work on a background queue or behind a timer is
	/// not waited for at all.
	@MainActor
	public static func mainQueueDrained() async {
		await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
			DispatchQueue.main.async { continuation.resume() }
		}
	}
}

#endif
