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
///
/// Looked for and not found (iOS 27.0 runtime, AIA-1026): a first launch fails on about half of
/// freshly erased devices, and the device's log shows SpringBoard accepting the request and
/// starting the app a moment later, after `simctl` has been told there is no process. Waiting
/// first for SpringBoard's `com.apple.springboard.finishedstartup` state left 4 failures in 10
/// launches, against 6 in 10 without; neither that state nor the processes `launchctl list` showed
/// told a launch that would fail from one that would not.
enum SimulatorSettling {

	/// Whether `error` is one a settling device gives: `simctl launch` fails with `NSPOSIXErrorDomain`
	/// 3, `simctl install` with `IXErrorDomain` 2, each matched as `domain=…, code=…`. Read from the failure's text, which is all
	/// `simctl` gives; anything else has another cause.
	static func isSettlingError(_ error: any Error) -> Bool {
		let text = "\(error)"
		// The domain and its code together: another code from the same domain is another failure.
		return text.range(of: #"domain=NSPOSIXErrorDomain, code=3(?![0-9])"#, options: .regularExpression) != nil
			|| text.range(of: #"domain=IXErrorDomain, code=2(?![0-9])"#, options: .regularExpression) != nil
	}

	/// Why an attempt failed, short enough for one line: that the device is still settling, or else
	/// the first line of the failure, cut. The whole text is thrown if the last attempt fails too.
	static func reason(of error: any Error) -> String {
		guard isSettlingError(error) == false else { return "the device is still settling" }
		let line = "\(error)".split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
		return line.count > 160 ? line.prefix(160) + "…" : line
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
