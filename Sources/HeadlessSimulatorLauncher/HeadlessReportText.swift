//
//  HeadlessReportText.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessScenario

/// How `headless test` prints report messages.
enum HeadlessReportText {

	/// How `test` marks a step: `✓` passed, `–` skipped because its `unless` held (not a warning), `⚠︎`
	/// a best-effort failure (a warning), `✗` a failure. Skipped is decided first: a skipped step
	/// has no failures, so it would otherwise print as passed.
	static func mark(for step: StepReport) -> String {
		if step.skipped { return "–" }
		if step.passed { return "✓" }
		return step.bestEffort ? "⚠︎" : "✗"
	}

	/// `  ✓ steps[1] perform increment: counter → counter` — what a step did: its mark, where it is,
	/// its command as `scenario` writes it (`${…}` unresolved), then where the handler that ran
	/// started and where the app was after. A `goto` names the action that took it when that is
	/// not the route's own name (`goto drawer via open-drawer: home → drawer`). When no handler ran
	/// only the route after is shown (`→ home`), and nothing when the app did not answer. A step that
	/// passed because the app answered with the error it expects says so, with the code:
	/// `perform open-country: countries → country (actionFailed, as expected)`.
	static func line(for step: StepReport, in scenario: Scenario) -> String {
		let skipped = step.skipped ? " (\(StepReport.skippedNote))" : ""
		var command = step.command
		if let declared = declaredStep(for: step, in: scenario) {
			command = described(declared)
			if let route = declared.goto, let action = step.execution?.action, action != route.rawValue {
				command += " via \(action)"
			}
		}
		let outcome: String
		switch (step.execution, step.route) {
		case (let execution?, let route?):
			outcome = ": \(execution.origin) → \(route)"
		case (nil, let route?):
			outcome = " → \(route)"
		case (_, nil):
			outcome = ""
		}
		// An error fails a step unless the step expects it: one that passed with a code expected it.
		let expectedError = step.passed && step.skipped == false ? step.errorCode.map { " (\($0), as expected)" } ?? "" : ""
		return "  \(mark(for: step)) \(step.location) \(command)\(skipped)\(outcome)\(expectedError)"
	}

	/// The scenario step `report` is for. `nil` for a report no step wrote: the run's own
	/// `terminate` is numbered after the teardown steps that ran, so its index can name a declared
	/// step that was not sent; the command name tells the two apart.
	private static func declaredStep(for report: StepReport, in scenario: Scenario) -> Step? {
		let steps = report.phase == "teardown" ? scenario.teardown : scenario.steps
		guard steps.indices.contains(report.index) else { return nil }
		let step = steps[report.index]
		return described(step).prefix { $0 != " " } == report.command ? step : nil
	}

	/// `perform <action>`, `goto <route>`, `wait <condition>`, `relaunch`, `openURL <url>` (its query
	/// values and fragment left out), or `state` for a step that only observes: the command as the
	/// scenario writes it.
	private static func described(_ step: Step) -> String {
		if let route = step.goto { return "goto \(route)" }
		if let perform = step.perform { return "perform \(perform.action)" }
		if let wait = step.wait { return "wait \(wait.condition)" }
		if let url = step.openURL { return "openURL \(HeadlessOpenURL.redacted(url))" }
		return step.relaunch ? "relaunch" : "state"
	}

	/// How long a step must take before the timing line names it as the slowest.
	static let slowestStepThreshold = 1.0

	/// `time: launch a 25.9 s (boot 12.1, install 3.4, launch 4.2 after 1 retry, connect 6.2); steps
	/// 14.3 s; teardown 0.1 s; slowest steps[2] 12.0 s` — where a scenario's time went: each launch
	/// with the phases its driver reported, a relaunch among them (its time is its step's too), then
	/// the steps and the teardown, and the slowest step of either when it took a second or more.
	/// `nil` for a report without timings.
	static func timing(for report: ScenarioReport) -> String? {
		func seconds(_ value: Double) -> String { String(format: "%.1f", value) }
		var parts = (report.launches ?? []).map { launch -> String in
			let phases = launch.phases.map { phase in
				let retried = phase.name == "launch" && launch.retries > 0
					? " after \(launch.retries) retr\(launch.retries == 1 ? "y" : "ies")" : ""
				return "\(phase.name) \(seconds(phase.seconds))\(retried)"
			}
			return "\(launch.relaunch ? "relaunch" : "launch") \(launch.installation) \(seconds(launch.seconds)) s"
				+ (phases.isEmpty ? "" : " (\(phases.joined(separator: ", ")))")
		}
		for (name, steps) in [("steps", report.steps), ("teardown", report.teardown)] {
			let timed = steps.compactMap(\.durationSeconds)
			if timed.isEmpty == false {
				parts.append("\(name) \(seconds(timed.reduce(0, +))) s")
			}
		}
		let slowest = (report.steps + report.teardown)
			.compactMap { step in step.durationSeconds.map { (step, $0) } }
			.max { $0.1 < $1.1 }
		// Named only when it is worth a look: among steps that each take a moment, none is.
		if let slowest, slowest.1 >= slowestStepThreshold {
			parts.append("slowest \(slowest.0.location) \(seconds(slowest.1)) s")
		}
		return parts.isEmpty ? nil : "time: " + parts.joined(separator: "; ")
	}

	/// Every line of every message, indented: the first by `indent`, a message's continuation lines
	/// two spaces deeper, so a multi-line failure still reads as one.
	static func indented(_ messages: [String], by indent: String) -> [String] {
		messages.flatMap { message in
			message.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
				(index == 0 ? indent : indent + "  ") + line
			}
		}
	}
}

#endif
#endif
