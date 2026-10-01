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
