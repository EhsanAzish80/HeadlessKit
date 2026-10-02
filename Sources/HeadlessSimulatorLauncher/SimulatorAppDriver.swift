//
//  SimulatorAppDriver.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit
import HeadlessKitTransport

/// The tool's driver for one installation's app: its client, with the step timeout on every
/// command, and a command the app does not answer reported as what it is.
///
/// The transport's `timeout` says only that nothing arrived. Here more is known: the connection
/// stayed open (an app that exits closes it, and the client then reports a closed or failed
/// connection, at once), so the process is alive and silent, and where it runs. The failure says
/// so, and how to look.
final class SimulatorAppDriver: HeadlessDriving {

	let client: HeadlessClient
	let unanswered: UnansweredCommand

	init(client: HeadlessClient, unanswered: UnansweredCommand) {
		self.client = client
		self.unanswered = unanswered
	}

	func send(_ command: Command) async throws -> Response {
		do {
			return try await client.send(command, timeout: unanswered.stepTimeout)
		} catch let error as HeadlessTransportError where error.kind == .timeout {
			throw HeadlessSimulator.Failure(description: unanswered.description(of: command))
		}
	}

	func declaredRoutes() async -> [Route]? {
		await client.declaredRoutes()
	}
}

/// What the tool knows about an app that did not answer a command, for the failure's text.
struct UnansweredCommand: Sendable {
	let deviceName: String
	let udid: String
	/// The app's process, when the launch that started it reported one: `exec` did not launch it.
	let pid: Int32?
	/// The app's executable, from its Info.plist, by which its process is found without a `pid`.
	let executable: String?
	let stepTimeout: Duration
	/// How users run the tool, for the commands the text names.
	let invocation: String

	/// A simulator app is a process of the host, so the host's `sample` reads it. By its `pid` when
	/// the tool launched it; otherwise found by its command line, which is the executable's path
	/// and then the launch arguments. The path holds the device's UDID, so the same app on another
	/// installation's device is not the one sampled.
	var sampleCommand: String {
		if let pid { return "sample \(pid) 3" }
		return "sample $(pgrep -f '\(udid)/.*\\.app/\(executable.map { "\(Self.pattern(for: $0))( |$)" } ?? "")') 3"
	}

	/// `name` as a regular expression that matches it, inside single quotes in a shell: what a
	/// pattern reads as syntax is escaped, and a single quote, which would end the quoting, is any
	/// character.
	static func pattern(for name: String) -> String {
		name.map { character in
			if character == "'" { return "." }
			return #"\.[]{}()*+?^$|"#.contains(character) ? "\\\(character)" : String(character)
		}.joined()
	}

	func description(of command: Command) -> String {
		var lines = [
			"the app on \(deviceName) did not answer `\(Self.words(of: command))` within \(HeadlessProjectDefaults.seconds(stepTimeout)), and the connection stayed open: the app is still running, and its main thread is probably blocked (a deadlock, a synchronous wait, a loop that does not end), since the app answers every command on it",
			"to see where, sample the process while it is still running: \(sampleCommand)",
			"the main thread is `com.apple.main-thread`, the first in its call graph. `\(invocation) test` terminates the app when the scenario ends: to keep it, run `\(invocation) up`, send the command with `\(invocation) exec`, then sample"
		]
		if case .wait(_, _, let timeout) = command, Self.mayOutlast(timeout, stepTimeout) {
			lines.append("a `wait` that lasts longer than the step timeout ends this way too: raise --step-timeout, or \"stepTimeout\" in \(HeadlessProjectFile.fileName), above its timeout")
		}
		return lines.joined(separator: "\n")
	}

	/// Whether a `wait` with `timeout` seconds may still be waiting, in an app that works, when the
	/// step timeout passes. One without a timeout takes the session's default, which the tool does
	/// not know.
	private static func mayOutlast(_ timeout: Double?, _ stepTimeout: Duration) -> Bool {
		guard let timeout else { return true }
		return timeout >= HeadlessProjectDefaults.secondsValue(stepTimeout)
	}

	/// The command as a person types it after `exec`, without its arguments: an argument may be a
	/// credential.
	private static func words(of command: Command) -> String {
		switch command {
		case .help: "help"
		case .state: "state"
		case .map: "map"
		case .perform(let action, _): "perform \(action)"
		case .goto(let route): "goto \(route)"
		case .wait(let condition, _, _): "wait \(condition)"
		}
	}
}

#endif
#endif
