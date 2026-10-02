//
//  SimulatorSettling.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation

/// A `simctl` step retried a bounded number of times while a freshly erased device settles.
///
/// On a device just erased and booted, `simctl install` and `simctl launch` sometimes fail for a
/// few seconds after `bootstatus -b` reports the device booted, and then succeed unchanged (seen on
/// Xcode 27.2 beta). There is no finer readiness signal to wait on, so the step itself is retried.
enum SimulatorSettling {

	/// Whether `error` is one a settling device gives: `simctl launch` fails with `NSPOSIXErrorDomain`
	/// 3, `simctl install` with `IXErrorDomain` 2. Read from the failure's text, which is all
	/// `simctl` gives; anything else has another cause.
	static func isSettlingError(_ error: any Error) -> Bool {
		let text = "\(error)"
		return text.contains("NSPOSIXErrorDomain") || text.contains("IXErrorDomain")
	}

	/// Runs `step` up to `attempts` times, `delay` apart, reporting each failure before a retry; the
	/// last attempt's error is thrown.
	static func retrying<T>(
		attempts: Int,
		delay: Duration,
		onRetry: (_ attempt: Int, _ error: any Error) -> Void,
		_ step: () async throws -> T
	) async throws -> T {
		precondition(attempts >= 1, "at least one attempt")
		for attempt in 1..<attempts {
			do {
				return try await step()
			} catch {
				onRetry(attempt, error)
				try await Task.sleep(for: delay)
			}
		}
		return try await step()
	}
}

#endif
#endif
