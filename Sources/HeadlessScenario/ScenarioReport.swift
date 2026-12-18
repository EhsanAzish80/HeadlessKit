//
//  ScenarioReport.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// The outcome of one scenario run.
public struct ScenarioReport: Codable, Sendable, Equatable {

	public let scenario: String
	/// Why the run could not start: an invalid scenario or a failed launch.
	public let setupFailure: String?
	public let steps: [StepReport]
	public let teardown: [StepReport]
	/// Whether every declared step ran. A run that stopped early has not passed even when the
	/// steps it ran did.
	public let completedAllSteps: Bool
	public let durationSeconds: Double
	/// Every launch that succeeded, in order, relaunches included, with how long each took; absent
	/// in a report written before launches were timed.
	public let launches: [LaunchReport]?

	public init(
		scenario: String,
		setupFailure: String?,
		steps: [StepReport],
		teardown: [StepReport],
		completedAllSteps: Bool,
		durationSeconds: Double
	) {
		self.init(
			scenario: scenario, setupFailure: setupFailure, steps: steps, teardown: teardown,
			completedAllSteps: completedAllSteps, durationSeconds: durationSeconds, launches: nil
		)
	}

	/// A report that says how long its launches took; see ``launches``.
	public init(
		scenario: String,
		setupFailure: String?,
		steps: [StepReport],
		teardown: [StepReport],
		completedAllSteps: Bool,
		durationSeconds: Double,
		launches: [LaunchReport]?
	) {
		self.scenario = scenario
		self.setupFailure = setupFailure
		self.steps = steps
		self.teardown = teardown
		self.completedAllSteps = completedAllSteps
		self.durationSeconds = durationSeconds
		self.launches = launches
	}

	public var passed: Bool {
		setupFailure == nil
			&& completedAllSteps
			&& steps.allSatisfy(\.passed)
			// Only a teardown step can be best effort; a step's flag would be ignored, not honoured.
			&& teardown.allSatisfy { $0.passed || $0.bestEffort }
	}

	/// Every failure that fails the run, in order, prefixed with where it happened.
	public var failures: [String] {
		var messages: [String] = []
		if let setupFailure { messages.append("setup: \(setupFailure)") }
		let fatal = steps.filter { $0.passed == false } + teardown.filter { $0.passed == false && $0.bestEffort == false }
		for step in fatal {
			for failure in step.failures {
				messages.append("\(step.location): \(failure)")
			}
		}
		return messages
	}

	/// Failures of best-effort teardown steps: reported, never silently passed, but not fatal.
	public var warnings: [String] {
		teardown.filter { $0.passed == false && $0.bestEffort }.flatMap { step in
			step.failures.map { "\(step.location) (best effort): \($0)" }
		}
	}

	/// Teardown steps not sent because their `unless` held: they had nothing to do. Listed apart
	/// from passes and warnings, so a skip is visible without being mistaken for either.
	public var skipped: [String] {
		teardown.filter(\.skipped).map { "\($0.location) (\(StepReport.skippedNote))" }
	}
}

/// How long one launch of an installation took: the whole of it, as the runner measured it, and
/// its phases, when the driver the launcher returned reports them (``HeadlessLaunchTimed``).
public struct LaunchReport: Codable, Sendable, Equatable {

	/// One phase of a launch. The tool's are `boot` (erase, boot), `install` (install, privacy
	/// grants, staged files), `launch` (`simctl launch`, its retries included) and `connect` (until
	/// the app answers the handshake).
	public struct Phase: Codable, Sendable, Equatable {
		public let name: String
		public let seconds: Double

		public init(name: String, seconds: Double) {
			self.name = name
			self.seconds = seconds
		}
	}

	public let installation: String
	/// Whether it was a `relaunch` step's launch: the installation kept its data.
	public let relaunch: Bool
	public let seconds: Double
	/// Empty when the launcher's driver reports none.
	public let phases: [Phase]
	/// How many attempts to start the app failed before the one that succeeded.
	public let retries: Int

	public init(installation: String, relaunch: Bool, seconds: Double, phases: [Phase] = [], retries: Int = 0) {
		self.installation = installation
		self.relaunch = relaunch
		self.seconds = seconds
		self.phases = phases
		self.retries = retries
	}
}

/// A driver that knows how the launch that made it went. An `InstallationLauncher` returns one
/// to have its phases in the report; any other driver's launch is timed as a whole.
public protocol HeadlessLaunchTimed {
	var launchPhases: [LaunchReport.Phase] { get }
	var launchRetries: Int { get }
}

public struct StepReport: Codable, Sendable, Equatable {

	public let phase: String
	public let index: Int
	public let name: String?
	public let installation: String?
	public let command: String
	/// Where the app was after the step, when it answered.
	public let route: Route?
	public let failures: [String]
	/// The full response of a failed step, for diagnosis. Omitted for passing steps to keep
	/// reports small.
	public let response: JSONValue?
	/// A best-effort teardown step: its failures are warnings, not a failed run.
	public let bestEffort: Bool
	/// A teardown step whose `unless` held, so it was not sent. It has no failures.
	public let skipped: Bool
	/// The handler the app ran for the step, from its response — passing or failing; absent when
	/// no handler ran or the step was not sent.
	public let execution: HeadlessExecution?
	/// A `perform`'s action name: substituted when its `${…}` resolved, else as written; absent for
	/// any other command.
	public let action: String?
	/// The code of the error the app answered with, when it answered with one.
	public let errorCode: String?
	/// Which check refused the step before any handler of the app ran, when one did: `unknownAction`
	/// (the screen does not offer it), a declared constraint of a parameter (`allowed`, `minLength`,
	/// `maxLength`, `minimum/maximum`, the type, a missing or an undeclared name), or else the
	/// error's code. Such a step shows what the declaration refuses, never what the app does.
	public let rejectedBy: String?
	/// How long the step took, a `relaunch`'s launch and an `unless` read included; absent in a
	/// report written before steps were timed.
	public let durationSeconds: Double?

	/// How a skipped step is described wherever it is listed.
	public static let skippedNote = "skipped: unless held"

	/// Whether the step itself did what it asserted. A best-effort step can fail without failing
	/// the run; ``ScenarioReport/passed`` makes that distinction, not this. A skipped step has no
	/// failures, so it counts as passed here; `skipped` tells the two apart.
	public var passed: Bool { failures.isEmpty }

	/// `steps[3] "enable the model"` — how a failure message says where it happened.
	public var location: String {
		Self.location(phase: phase, index: index, name: name)
	}

	/// The same form for a step that has not run, as a check before the run reports it.
	static func location(phase: String, index: Int, name: String?) -> String {
		"\(phase)[\(index)]" + (name.map { " \"\($0)\"" } ?? "")
	}

	private enum CodingKeys: String, CodingKey {
		case phase, index, name, installation, command, route, failures, response, bestEffort, skipped, execution, action, errorCode
		case rejectedBy, durationSeconds
	}

	/// Reads reports written before `bestEffort`, `skipped`, `execution`, `action`, `errorCode`,
	/// `rejectedBy` or `durationSeconds` existed as neither, like `Step` does.
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		phase = try container.decode(String.self, forKey: .phase)
		index = try container.decode(Int.self, forKey: .index)
		name = try container.decodeIfPresent(String.self, forKey: .name)
		installation = try container.decodeIfPresent(String.self, forKey: .installation)
		command = try container.decode(String.self, forKey: .command)
		route = try container.decodeIfPresent(Route.self, forKey: .route)
		failures = try container.decode([String].self, forKey: .failures)
		response = try container.decodeIfPresent(JSONValue.self, forKey: .response)
		bestEffort = try container.decodeIfPresent(Bool.self, forKey: .bestEffort) ?? false
		skipped = try container.decodeIfPresent(Bool.self, forKey: .skipped) ?? false
		execution = try container.decodeIfPresent(HeadlessExecution.self, forKey: .execution)
		action = try container.decodeIfPresent(String.self, forKey: .action)
		errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
		rejectedBy = try container.decodeIfPresent(String.self, forKey: .rejectedBy)
		durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
	}

	public init(
		phase: String,
		index: Int,
		name: String?,
		installation: String?,
		command: String,
		route: Route?,
		failures: [String],
		response: JSONValue? = nil,
		bestEffort: Bool = false,
		skipped: Bool = false,
		execution: HeadlessExecution? = nil,
		action: String? = nil,
		errorCode: String? = nil
	) {
		self.init(
			phase: phase, index: index, name: name, installation: installation, command: command, route: route,
			failures: failures, response: response, bestEffort: bestEffort, skipped: skipped, execution: execution,
			action: action, errorCode: errorCode, rejectedBy: nil, durationSeconds: nil
		)
	}

	/// A report that says which check refused the step and how long it took; see ``rejectedBy``
	/// and ``durationSeconds``.
	public init(
		phase: String,
		index: Int,
		name: String?,
		installation: String?,
		command: String,
		route: Route?,
		failures: [String],
		response: JSONValue? = nil,
		bestEffort: Bool = false,
		skipped: Bool = false,
		execution: HeadlessExecution? = nil,
		action: String? = nil,
		errorCode: String? = nil,
		rejectedBy: String?,
		durationSeconds: Double?
	) {
		self.phase = phase
		self.index = index
		self.name = name
		self.installation = installation
		self.command = command
		self.route = route
		self.failures = failures
		self.response = response
		self.bestEffort = bestEffort
		self.skipped = skipped
		self.execution = execution
		self.action = action
		self.errorCode = errorCode
		self.rejectedBy = rejectedBy
		self.durationSeconds = durationSeconds
	}

	/// Redact only after assertions and captures have used the original response.
	func finalized(seconds: Double, redaction: ReportRedaction) -> StepReport {
		StepReport(
			phase: phase, index: index, name: name, installation: installation, command: command, route: route,
			failures: failures.map(redaction.text), response: response.map(redaction.document),
			bestEffort: bestEffort, skipped: skipped, execution: execution,
			action: action, errorCode: errorCode, rejectedBy: rejectedBy, durationSeconds: seconds
		)
	}
}

/// Only values referenced by the scenario can be substituted. Include their diagnostic
/// spellings because a failure can quote JSON or text with invisible characters escaped.
struct ReportRedaction {
	private let spellings: [String]

	init(scenario: Scenario, environment: [String: String]) {
		var values = Set<String>()
		let substitution = Substitution(variables: [:], environment: environment)
		for step in scenario.steps + scenario.teardown {
			for name in ScenarioLint.placeholders(in: step, dataFor: substitution) where name.hasPrefix("env:") {
				guard let value = environment[String(name.dropFirst(4))], !value.isEmpty else { continue }
				values.insert(value)
			}
		}
		var forms = values
		for value in values {
			let json = String(JSONValue.string(value).jsonString.dropFirst().dropLast())
			forms.insert(json)
			forms.insert(ScenarioText.visible(json: json))
			forms.insert(ScenarioText.visible(raw: value))
		}
		spellings = forms.sorted { $0.count > $1.count }
	}

	func text(_ input: String) -> String {
		spellings.reduce(input) { $0.replacingOccurrences(of: $1, with: "[redacted]", options: .literal) }
	}

	func document(_ value: JSONValue) -> JSONValue {
		guard !spellings.isEmpty else { return value }
		switch value {
		case .string(let string): return .string(text(string))
		case .array(let array): return .array(array.map(document))
		case .object(let object): return .object(object.mapValues(document))
		case .number, .bool, .null: return value
		}
	}
}

#endif
