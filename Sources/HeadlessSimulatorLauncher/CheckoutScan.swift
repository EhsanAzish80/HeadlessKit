//
//  CheckoutScan.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Darwin
import Foundation

/// The look, before a `headless.json` build, for package checkouts something rewrote. Advisory: it
/// never blocks or fails the build. All of it shares one time budget; a `git` still running when
/// the budget is spent is terminated, the checkouts not yet looked at are left, and one line says
/// so.
struct CheckoutScan: Sendable {
	/// The `git` to run; a test may name a stand-in.
	var git = "/usr/bin/git"
	/// The whole scan's time, every checkout's `git` included.
	var budget: Duration = .seconds(2)

	/// What one checkout's look found.
	enum Finding: Equatable {
		/// `git status` listed this many tracked files as changed (0: none).
		case modified(Int)
		/// Not a checkout of its own, or `git` failed: nothing to say.
		case unknown
		/// The budget was spent first.
		case overdue
	}

	/// Looks at each checkout in turn, in order, until the budget is spent; a checkout not reached
	/// is not in the result.
	func findings(_ checkouts: [URL]) -> [(checkout: URL, finding: Finding)] {
		let clock = ContinuousClock()
		let deadline = clock.now.advanced(by: budget)
		var results: [(checkout: URL, finding: Finding)] = []
		for checkout in checkouts {
			// Without its own `.git`, git would read an enclosing repository: the app's, say.
			guard FileManager.default.fileExists(atPath: checkout.appendingPathComponent(".git").path) else {
				results.append((checkout, .unknown))
				continue
			}
			let remaining = deadline - clock.now
			guard remaining > .zero else {
				results.append((checkout, .overdue))
				return results
			}
			let finding = status(of: checkout, within: remaining)
			results.append((checkout, finding))
			if finding == .overdue { return results }
		}
		return results
	}

	/// `git --no-optional-locks status --porcelain --untracked-files=no` in `checkout`, terminated
	/// when it outlasts `limit`. `--no-optional-locks`: the look must not refresh the checkout's
	/// index, nor contend with a build for its lock.
	private func status(of checkout: URL, within limit: Duration) -> Finding {
		let task = Process()
		task.executableURL = URL(fileURLWithPath: git)
		task.arguments = ["--no-optional-locks", "-C", checkout.path, "status", "--porcelain", "--untracked-files=no"]
		task.standardInput = FileHandle.nullDevice
		task.standardError = FileHandle.nullDevice
		let output = Pipe()
		task.standardOutput = output
		let collected = Collected()
		// Read as it comes: a full pipe would stall `git` until the deadline.
		output.fileHandleForReading.readabilityHandler = { handle in collected.append(handle.availableData) }
		let exited = DispatchSemaphore(value: 0)
		task.terminationHandler = { _ in exited.signal() }
		do {
			try task.run()
		} catch {
			output.fileHandleForReading.readabilityHandler = nil
			return .unknown
		}
		let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
		guard exited.wait(timeout: .now() + seconds) == .success else {
			task.terminate()
			// One that ignores SIGTERM is killed; either way it is not waited on any longer.
			if exited.wait(timeout: .now() + 0.2) != .success { kill(task.processIdentifier, SIGKILL) }
			output.fileHandleForReading.readabilityHandler = nil
			return .overdue
		}
		output.fileHandleForReading.readabilityHandler = nil
		collected.append(output.fileHandleForReading.readDataToEndOfFile())
		guard task.terminationStatus == 0 else { return .unknown }
		return .modified(String(decoding: collected.data, as: UTF8.self).split(whereSeparator: \.isNewline).count)
	}

	/// Output gathered on the pipe's queue, read once the process has exited.
	private final class Collected: @unchecked Sendable {
		// @unchecked: every access holds `lock`.
		private let lock = NSLock()
		private var stored = Data()

		func append(_ data: Data) { lock.withLock { stored.append(data) } }
		var data: Data { lock.withLock { stored } }
	}
}

#endif
#endif
