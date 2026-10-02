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
import HeadlessScenario

/// The tool's driver for one installation's app: its client, with the step timeout on every
/// command, and a command the app does not answer reported as what it is.
///
/// The transport's `timeout` says only that a wait did not end. Here more is known: which wait it
/// was, that the connection stayed open (an app that exits closes it, and the client then reports
/// a closed or failed connection, at once), and where the process runs. The failure says so, and
/// how to look.
final class SimulatorAppDriver: HeadlessDriving, HeadlessLaunchTimed {

	let client: HeadlessClient
	let app: SilentApp
	/// How the launch that made this driver went; empty for an app `up` left running.
	let launchPhases: [LaunchReport.Phase]
	let launchRetries: Int

	init(client: HeadlessClient, app: SilentApp, launchPhases: [LaunchReport.Phase] = [], launchRetries: Int = 0) {
		self.client = client
		self.app = app
		self.launchPhases = launchPhases
		self.launchRetries = launchRetries
	}

	/// How long the app has to answer the state read that follows an unanswered command, the new
	/// connection and its handshake included: short, since a main thread that is blocked will not
	/// answer it either.
	static let afterTimeoutRead: Duration = .seconds(5)

	func send(_ command: Command) async throws -> Response {
		do {
			return try await client.send(command, timeout: app.stepTimeout)
		} catch let error as HeadlessTransportError where error.kind == .timeout {
			let phase = error.phase ?? .response
			var description = app.description(of: command, stoppedWhile: phase)
			// The command was sent and not answered. The timeout dropped the connection, so this
			// read is on a new one, and it waits in the app behind the command if that still runs.
			// An answer says where the app is; none says the app is still busy or blocked. One
			// deadline for all of it: the connection, the hello, the request and its answer.
			if phase == .response {
				let limit = min(app.stepTimeout, Self.afterTimeoutRead)
				if let later = try? await client.send(.state, deadline: ContinuousClock.now + limit) {
					// This answer is in no report: the text is all there is of it.
					description += "\nasked for its state after the timeout, the app answered: it was \(ScenarioText.whereabouts(in: later, keptInReport: false))"
				} else {
					description += "\nasked for its state after the timeout, the app did not answer within \(HeadlessProjectDefaults.seconds(limit)) either"
				}
			}
			throw HeadlessSimulator.Failure(description: description)
		}
	}

	func declaredRoutes() async -> [Route]? {
		await client.declaredRoutes()
	}
}

/// What the tool knows about an app that went silent, for the failure's text.
struct SilentApp: Sendable {
	let deviceName: String
	let udid: String
	/// The app's process, when the launch that started it reported one: `exec` did not launch it.
	let pid: Int32?
	/// The app's executable, from its Info.plist, by which its process is found without a `pid`.
	let executable: String?
	let stepTimeout: Duration
	/// How users run the tool, for the commands the text names.
	let invocation: String

	/// What may hold a main thread, for every text that names the possibility.
	private static let blockers = "a deadlock, a synchronous wait, a loop that does not end"

	/// The command that samples the app's process, when the process can be named without doubt:
	/// by its `pid` when the tool launched it, else by its command line, which is the executable's
	/// path, holding the device's UDID, and then the launch arguments. Nil when neither is known:
	/// a pattern without the executable would match any app on the device.
	///
	/// A simulator app is a process of the host, so the host's `sample` reads it.
	var sampleCommand: String? {
		if let pid { return "sample \(pid) 3" }
		guard let executable else { return nil }
		return "sample $(pgrep -f '\(udid)/.*\\.app/\(Self.pattern(for: executable))( |$)') 3"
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

	/// How to see what a silent process is doing; none when `sampleCommand` is.
	private var howToLook: [String] {
		let keep = "`\(invocation) test` terminates the app when the scenario ends: to keep it, run `\(invocation) up`, send the command with `\(invocation) exec`, then sample"
		guard let sampleCommand else {
			return ["to see which, find the app's process on \(deviceName) (`pgrep -fl \(udid)` lists the device's) and run `sample <pid> 3` while it is still running; a blocked main thread shows in `com.apple.main-thread`, the first in the call graph. \(keep)"]
		}
		return [
			"to see which, sample the process while it is still running: \(sampleCommand)",
			"a blocked main thread shows in `com.apple.main-thread`, the first in the call graph; one that is idle there means something else is being waited for. \(keep)"
		]
	}

	/// Why `command` failed when the step timeout passed in `phase`: what did not happen, what
	/// that may mean, and how to look.
	func description(of command: Command, stoppedWhile phase: HeadlessTransportError.Phase) -> String {
		let words = Self.words(of: command)
		let limit = HeadlessProjectDefaults.seconds(stepTimeout)
		var lines: [String]
		switch phase {
		case .connecting:
			// Nothing is known about the process: no sampling advice.
			return "no connection to the app on \(deviceName) was made within \(limit), so `\(words)` was not sent: nothing refused the connection and nothing accepted it; if the app is not running, `\(invocation) up` starts it"
		case .handshake:
			lines = ["the app on \(deviceName) accepted a connection but did not answer the hello within \(limit), so `\(words)` was not sent: the process is running, and its main thread may be blocked (\(Self.blockers)), since the app answers the hello there"]
		case .sending:
			lines = ["the app on \(deviceName) stopped reading: `\(words)` could not be sent whole within \(limit), and the connection stayed open: the process is running, and its main thread may be blocked (\(Self.blockers))"]
		case .response:
			lines = ["the app on \(deviceName) did not answer `\(words)` within \(limit), and the connection stayed open: the process is running. Either its main thread is blocked (\(Self.blockers)), or the command is still waiting in the app for something that has not happened (a handler's `await` that does not return)"]
		}
		lines += howToLook
		if phase == .response, case .wait(_, _, let timeout) = command, Self.mayOutlast(timeout, stepTimeout) {
			lines.append("a `wait` that lasts longer than the step timeout ends this way too: raise --step-timeout, or \"stepTimeout\" in \(HeadlessProjectFile.fileName), above its timeout")
		}
		return lines.joined(separator: "\n")
	}

	/// Why a launch failed when the app published its endpoint and accepted a connection, and the
	/// launch's deadline passed before it answered the hello.
	func launchDescription(within limit: Duration) -> String {
		let summary = "the app on \(deviceName) published its endpoint and accepted a connection, but did not answer the hello within the \(HeadlessProjectDefaults.seconds(limit)) a launch has: the process is running, and its main thread may be blocked since it started (\(Self.blockers)), since the app answers the hello there"
		// The failed launch leaves the app running, so it can still be sampled.
		let look = sampleCommand.map { "to see where, sample the process, which the failed launch left running: \($0)" }
			?? "to see where, find the app's process on \(deviceName) (`pgrep -fl \(udid)` lists the device's) and run `sample <pid> 3`"
		return [summary, "  " + look, "  a blocked main thread shows in `com.apple.main-thread`, the first in the call graph"].joined(separator: "\n")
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
