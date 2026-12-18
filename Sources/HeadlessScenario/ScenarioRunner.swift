//
//  ScenarioRunner.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// Starts and stops installations of the adopter's app. The runner knows nothing about simulators,
/// processes or builds; this is where an adopter puts that knowledge.
public protocol InstallationLauncher: Sendable {
	/// Launches `installation` with its scenario `options` and returns a connected driver. A fresh
	/// run gets a fresh installation; a relaunch keeps its data.
	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving
	/// Quits the running app of `installation`, keeping its data.
	func terminate(installation: String) async throws
	/// Hands `url` to the running app of `installation` the way the system delivers a deep link, for
	/// a scenario's `openURL` step. It returns once the link is handed over, not once the app has
	/// acted on it. Default: throws, for a launcher that has no way to deliver one.
	func openURL(_ url: URL, installation: String) async throws
}

extension InstallationLauncher {

	public func openURL(_ url: URL, installation: String) async throws {
		throw ScenarioError("this launcher cannot open a URL in an installation: openURL is not supported")
	}
}

/// Runs scenarios: launches the installations, performs the steps in order, stops at the first
/// failure, always runs the teardown, always terminates what it launched.
public struct ScenarioRunner: Sendable {

	public let launcher: any InstallationLauncher
	public let environment: [String: String]

	public init(launcher: any InstallationLauncher, environment: [String: String] = ProcessInfo.processInfo.environment) {
		self.launcher = launcher
		self.environment = environment
	}

	public func run(_ scenario: Scenario) async -> ScenarioReport {
		let clock = ContinuousClock()
		let started = clock.now
		var run = Run(scenario: scenario, redaction: ReportRedaction(scenario: scenario, environment: environment))
		do {
			try scenario.validate()
		} catch {
			return run.report(setupFailure: "\(error)", duration: clock.now - started)
		}

		var setupFailure: String?
		for name in scenario.installations.keys.sorted() {
			do {
				let driver = try await launch(name, relaunch: false, run: &run)
				run.drivers[name] = driver
				run.declaredRoutes[name] = await driver.declaredRoutes()
			} catch {
				setupFailure = "launching '\(name)' failed: \(error)"
				break
			}
		}
		// Every route the scenario names is checked against what its installation declares before
		// any step is sent: a typo then fails at once, not after the steps before it and a timeout.
		// An installation that declares no routes is not checked, as before declarations existed.
		if setupFailure == nil {
			let undeclared = RouteCheck.failures(in: scenario, declared: run.declaredRoutes)
			if undeclared.isEmpty == false {
				setupFailure = "the scenario names routes the app does not declare:\n" + undeclared.joined(separator: "\n")
			}
		}

		// Only installations that never started have nothing to clean up. A failed relaunch
		// loses the driver, but the installation's cleanup must still be attempted and reported.
		let launched = Set(run.drivers.keys)
		if setupFailure == nil {
			for (index, step) in scenario.steps.enumerated() {
				let report = await execute(step, index: index, phase: "steps", run: &run)
				run.steps.append(report)
				if report.passed == false { break }
			}
		}
		// Teardown runs even after a failure — that is its purpose — and continues past its own
		// failures, so one broken cleanup does not leave the rest undone. A `bestEffort` step's
		// failure is reported as a warning rather than failing the run.
		for (index, step) in scenario.teardown.enumerated() {
			let installation = try? scenario.installation(for: step, label: "")
			if let installation, launched.contains(installation) == false { continue }
			run.teardown.append(await execute(step, index: index, phase: "teardown", run: &run))
		}
		for name in run.drivers.keys.sorted() {
			do {
				try await launcher.terminate(installation: name)
			} catch {
				run.teardown.append(StepReport(
					phase: "teardown",
					index: run.teardown.count,
					name: "terminate",
					installation: name,
					command: "terminate",
					route: nil,
					failures: ["terminating '\(name)' failed: \(error)"]
				))
			}
		}
		return run.report(setupFailure: setupFailure, duration: clock.now - started)
	}

	// MARK: - Steps

	/// Launches `installation` and records how long it took, with the phases its driver reports.
	private func launch(_ installation: String, relaunch: Bool, run: inout Run) async throws -> any HeadlessDriving {
		let clock = ContinuousClock()
		let started = clock.now
		let driver = try await launcher.launch(
			installation: installation,
			options: run.scenario.installations[installation]?.launch ?? .object([:]),
			relaunch: relaunch
		)
		let timed = driver as? any HeadlessLaunchTimed
		run.launches.append(LaunchReport(
			installation: installation,
			relaunch: relaunch,
			seconds: Self.seconds(clock.now - started),
			phases: timed?.launchPhases ?? [],
			retries: timed?.launchRetries ?? 0
		))
		return driver
	}

	package static func seconds(_ duration: Duration) -> Double {
		Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
	}

	private func execute(_ step: Step, index: Int, phase: String, run: inout Run) async -> StepReport {
		let clock = ContinuousClock()
		let started = clock.now
		let report = await ScenarioText.$redaction.withValue(run.redaction) {
			await perform(step, index: index, phase: phase, run: &run)
		}
		return report.finalized(seconds: Self.seconds(clock.now - started), redaction: run.redaction)
	}

	private func perform(_ step: Step, index: Int, phase: String, run: inout Run) async -> StepReport {
		let label = "\(phase)[\(index)]"
		var failures: [String] = []
		var response: Response?
		var installationName: String?
		// Why `unless` could not be evaluated, when it could not: kept only if the step then fails.
		var unlessDoubt: String?
		let command = Self.commandName(step)
		// As written until the command resolves: a step that fails before then still names it.
		var action = step.perform?.action
		var rejectedBy: String?
		do {
			let installation = try run.scenario.installation(for: step, label: label)
			installationName = installation
			if step.relaunch {
				try await launcher.terminate(installation: installation)
				run.drivers[installation] = nil
				run.declaredRoutes[installation] = nil
				let relaunched = try await launch(installation, relaunch: true, run: &run)
				run.drivers[installation] = relaunched
				// The new process may be a different build: its own handshake decides.
				run.declaredRoutes[installation] = await relaunched.declaredRoutes()
			}
			guard let driver = run.drivers[installation] else {
				throw ScenarioError("\(label): '\(installation)' is not running")
			}
			let substitution = Substitution(variables: run.variables, environment: environment)
			// Decided before the command is resolved: a step with nothing to do is skipped even when
			// its arguments name a value an earlier, failed step never captured.
			if let unless = step.unless {
				let evaluation = await Self.evaluate(
					unless,
					driver: driver,
					known: run.declaredRoutes[installation],
					substitution: substitution
				)
				if evaluation.holds {
					// Best effort: a variable an earlier, failed step never captured leaves it as written.
					let skippedAction = step.perform.map { perform in
						(try? substitution.apply(to: perform.action)) ?? perform.action
					}
					return StepReport(
						phase: phase,
						index: index,
						name: step.name,
						installation: installation,
						command: command,
						route: evaluation.route,
						failures: [],
						bestEffort: step.bestEffort,
						skipped: true,
						action: skippedAction
					)
				}
				unlessDoubt = evaluation.doubt
			}
			let request = try Self.command(for: step, substitution: substitution)
			if case .perform(let resolved, _) = request {
				action = resolved
			}
			// Resolved values — `${…}` included — are checked here, before anything is sent. An
			// `expect route` is compared locally and would otherwise never reach the app's check.
			let undeclared = try Self.undeclaredRoutes(
				in: step,
				phase: phase,
				index: index,
				known: run.declaredRoutes[installation],
				substitution: substitution
			)
			guard undeclared.isEmpty else { throw UndeclaredRoutes(failures: undeclared) }
			if let template = step.openURL {
				try await open(template, installation: installation, driver: driver, substitution: substitution)
			}
			let sent: Response
			do {
				sent = try await driver.send(request)
			} catch {
				// The same driver that answered before the link: one that fails now lost its process.
				guard let template = step.openURL else { throw error }
				throw ScenarioError("openURL \(HeadlessOpenURL.redacted(template)): '\(installation)' stopped answering after the link was handed over; if the app had exited, the link started it again without headless mode: \(error)")
			}
			response = sent
			rejectedBy = Self.rejection(of: request, in: sent)
			failures = try Self.check(step.expect, against: sent, substitution: substitution)
			// The response holds the screen as the wait left it: what the condition was waiting on.
			if failures.isEmpty == false, sent.error?.code == .timeout {
				failures.append("when the wait timed out the app was \(ScenarioText.whereabouts(in: sent, keptInReport: true))")
			}
			// Whatever the step expects, an error included: an offered action the app cannot use is the
			// adapter's bug, found by the first step that reaches its screen.
			failures += Self.undeclaredActions(in: sent)
			if failures.isEmpty {
				let document = sent.document
				for (variable, pointer) in step.capture.sorted(by: { $0.key < $1.key }) {
					guard let value = document.value(at: pointer) else {
						failures.append("capture '\(variable)': nothing at \(pointer)")
						continue
					}
					run.variables[variable] = value
				}
			}
		} catch let error as UndeclaredRoutes {
			failures.append(contentsOf: error.failures)
		} catch {
			failures.append("\(error)")
		}
		if let unlessDoubt, failures.isEmpty == false {
			failures.append("unless could not be evaluated, so the step ran: \(unlessDoubt)")
		}
		return StepReport(
			phase: phase,
			index: index,
			name: step.name,
			installation: installationName,
			command: command,
			route: response?.route,
			failures: failures,
			response: failures.isEmpty ? nil : response?.document,
			bestEffort: step.bestEffort,
			execution: response?.execution,
			action: action,
			errorCode: response?.error?.code.rawValue,
			rejectedBy: rejectedBy,
			durationSeconds: nil
		)
	}

	/// The codes with which the session refuses a command before any code of the app runs for it.
	private static let refusals: Set<HeadlessError.Code> = [
		.unknownAction, .invalidArgument, .invalidDeclaration, .unreachable
	]

	/// Which check refused `request` before a handler ran (``StepReport/rejectedBy``), or `nil` when
	/// none did: the app answered without an error, a handler ran, or the error is not a refusal.
	///
	/// A refused `perform` names the constraint when the response still offers the action: the
	/// arguments sent are checked here against its parameters, as the session checked them. The
	/// app's own message is not used: it may quote a value.
	static func rejection(of request: Command, in response: Response) -> String? {
		// A `wait` is left out: its predicate is the app's code, it may throw any of these codes,
		// and nothing records that it ran. A `perform` and a `goto` have `execution` when a handler did.
		switch request {
		case .perform, .goto: break
		case .help, .state, .map, .wait: return nil
		}
		guard let code = response.error?.code, response.execution == nil, refusals.contains(code) else { return nil }
		guard code == .invalidArgument, case .perform(let action, let arguments) = request,
			  let spec = response.actions.first(where: { $0.name == action }),
			  let check = Arguments.refusingCheck(arguments, against: spec.parameters) else {
			return code.rawValue
		}
		return check.rawValue
	}

	/// Hands a step's `openURL` to the launcher, once the app has answered: a link is delivered to
	/// a running app only, since one that starts the app would start it without headless mode.
	/// The check is not atomic with the delivery: an app that exits between the two is started by
	/// the link, and the step then fails on the read after it, which goes to the process that
	/// answered before.
	///
	/// Every failure names the link as the scenario writes it, `${…}` unresolved, with its query
	/// values and fragment left out: what a placeholder filled in is never printed, wherever in
	/// the link it stands. The launcher's own error is printed through `HeadlessOpenURL.sanitized`.
	private func open(_ template: String, installation: String, driver: any HeadlessDriving, substitution: Substitution) async throws {
		let shown = HeadlessOpenURL.redacted(template)
		guard let url = HeadlessOpenURL.url(try substitution.apply(to: template)) else {
			throw ScenarioError("openURL: \(shown) is not a URL with a scheme\(template.contains("${") ? " once its ${…} are filled in" : "")")
		}
		do {
			_ = try await driver.send(.state)
		} catch {
			throw ScenarioError("openURL \(shown): '\(installation)' did not answer, and a link is opened only in a running app: \(error)")
		}
		do {
			try await launcher.openURL(url, installation: installation)
		} catch {
			throw ScenarioError("openURL \(shown) failed: \(HeadlessOpenURL.sanitized("\(error)", url: url, display: shown))")
		}
	}

	/// One failure per action `response` offers with a `problem`: its declaration does not resolve,
	/// so the app refuses it.
	static func undeclaredActions(in response: Response) -> [String] {
		response.actions.compactMap { spec in
			spec.problem.map { "offered action '\(spec.name)' on '\(response.route)' is not declared: \($0)" }
		}
	}

	private static func commandName(_ step: Step) -> String {
		if step.goto != nil { return "goto" }
		if step.perform != nil { return "perform" }
		if step.wait != nil { return "wait" }
		if step.relaunch { return "relaunch" }
		if step.openURL != nil { return "openURL" }
		return "state"
	}

	private static func command(for step: Step, substitution: Substitution) throws -> Command {
		if let route = step.goto {
			return .goto(Route(try substitution.apply(to: route.rawValue)))
		}
		if let perform = step.perform {
			return .perform(
				action: try substitution.apply(to: perform.action),
				arguments: try substitution.apply(to: perform.arguments)
			)
		}
		if let wait = step.wait {
			return .wait(
				condition: try substitution.apply(to: wait.condition),
				arguments: try substitution.apply(to: wait.arguments),
				timeout: wait.timeout
			)
		}
		// A relaunch, an opened URL or a bare observation: report the screen as it now is.
		return .state
	}

	/// The routes `step` names — `RouteCheck`'s references, each resolved as the command sending it
	/// is — that `known` does not contain; none when the installation declared no routes.
	private static func undeclaredRoutes(
		in step: Step,
		phase: String,
		index: Int,
		known: [Route]?,
		substitution: Substitution
	) throws -> [String] {
		guard let known, known.isEmpty == false else { return [] }
		let references = try RouteCheck.references(in: step, phase: phase, index: index) { try substitution.apply(to: $0) }
		return try references.compactMap { reference in
			let resolved: String?
			switch reference.kind {
			case .unless:
				// Judged by `evaluate`, where an undeclared route means the step runs: a predicate must
				// never be the reason a cleanup was not attempted.
				return nil
			case .goto, .expect:
				resolved = try substitution.apply(to: reference.route)
			case .wait:
				// As the command's arguments are resolved: a whole `${name}` keeps its captured type,
				// and a route that is not a string is left to the app to reject.
				resolved = try substitution.apply(to: JSONValue.string(reference.route)).stringValue
			}
			return resolved.flatMap { RouteCheck.problem(kind: reference.kind, route: $0, known: known) }
		}
	}

	/// The outcome of a step's `unless`: whether every expectation held on a fresh read, the route
	/// read, and — when it could not be decided — why.
	private struct UnlessEvaluation {
		var holds = false
		var route: Route?
		var doubt: String?
	}

	/// Reads the installation's state and checks `unless` against it. Anything short of every
	/// expectation holding — a failed read, an error response, an unresolved `${…}`, a route the app
	/// does not declare — does not hold, so the step runs as written: a skipped cleanup is silent,
	/// a failed one is reported.
	private static func evaluate(
		_ unless: [Expectation],
		driver: any HeadlessDriving,
		known: [Route]?,
		substitution: Substitution
	) async -> UnlessEvaluation {
		var evaluation = UnlessEvaluation()
		do {
			for named in unless.compactMap(RouteCheck.namedRoute) {
				let resolved = try substitution.apply(to: named.rawValue)
				// Without a declaration a misspelt route cannot be told from a real one, and a
				// misspelt `notRoute` always holds: a route predicate then never skips the step.
				guard let known, known.isEmpty == false else {
					evaluation.doubt = "the app declares no routes, so route '\(resolved)' cannot be checked"
					return evaluation
				}
				if let problem = RouteCheck.problem(kind: .unless, route: resolved, known: known) {
					evaluation.doubt = problem
					return evaluation
				}
			}
			let read = try await driver.send(.state)
			evaluation.route = read.route
			let failures = try check(unless, against: read, substitution: substitution)
			evaluation.holds = failures.isEmpty
			if read.error != nil {
				evaluation.doubt = failures.joined(separator: "; ")
			}
		} catch {
			evaluation.holds = false
			evaluation.doubt = "\(error)"
		}
		return evaluation
	}

	/// Every failed expectation, not just the first: one run shows everything that is wrong.
	private static func check(_ expectations: [Expectation], against response: Response, substitution: Substitution) throws -> [String] {
		let document = response.document
		var failures: [String] = []
		let expectsError = expectations.contains { if case .error = $0 { true } else { false } }
		if let error = response.error, expectsError == false {
			failures.append("the app answered with an error: \(error)")
			return failures
		}
		for expectation in expectations {
			if let failure = try failure(of: expectation, response: response, document: document, substitution: substitution) {
				failures.append(failure)
			}
		}
		return failures
	}

	/// Why `expectation` does not hold, or `nil` when it does.
	private static func failure(
		of expectation: Expectation,
		response: Response,
		document: JSONValue,
		substitution: Substitution
	) throws -> String? {
		switch expectation {
		case .route(let route):
			let expected = Route(try substitution.apply(to: route.rawValue))
			return response.route == expected ? nil : "expected route '\(ScenarioText.visible(raw: expected.rawValue))', got '\(ScenarioText.visible(raw: response.route.rawValue))'"
		case .notRoute(let route):
			let excluded = Route(try substitution.apply(to: route.rawValue))
			return response.route != excluded ? nil : "expected a route other than '\(ScenarioText.visible(raw: excluded.rawValue))'"
		case .equals(let pointer, let value):
			let expected = try substitution.apply(to: value)
			let actual = document.value(at: pointer)
			return actual == expected ? nil : "\(pointer): expected \(ScenarioText.visible(json: expected.jsonString)), got \(actual.map { ScenarioText.visible(json: $0.jsonString) } ?? "nothing")"
		case .exists(let pointer):
			return document.value(at: pointer) == nil ? "\(pointer): expected a value, found nothing" : nil
		case .absent(let pointer):
			return document.value(at: pointer).map { "\(pointer): expected nothing, found \(ScenarioText.visible(json: $0.jsonString))" }
		case .matches(let pointer, let pattern):
			let regex = try NSRegularExpression(pattern: try substitution.apply(toPattern: pattern))
			guard let text = document.value(at: pointer)?.stringValue else {
				let found = (document.value(at: pointer)?.jsonString).map(ScenarioText.visible(json:)) ?? "nothing"
				return "\(pointer): expected a string matching /\(ScenarioText.visible(raw: pattern))/, found \(found)"
			}
			let matched = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
			return matched ? nil : "\(pointer): \(ScenarioText.visible(json: JSONValue.string(text).jsonString)) does not match /\(ScenarioText.visible(raw: pattern))/"
		case .error(let code):
			guard response.error?.code != code else { return nil }
			return "expected error '\(code)', got \(response.error.map { "'\($0.code)'" } ?? "success")"
		}
	}
}

/// The mutable state of one scenario run.
private struct Run {
	let scenario: Scenario
	let redaction: ReportRedaction
	var drivers: [String: any HeadlessDriving] = [:]
	/// The routes each running installation declared; absent when it declared none.
	var declaredRoutes: [String: [Route]] = [:]
	var variables: [String: JSONValue] = [:]
	var steps: [StepReport] = []
	var teardown: [StepReport] = []
	var launches: [LaunchReport] = []

	func report(setupFailure: String?, duration: Duration) -> ScenarioReport {
		ScenarioReport(
			scenario: scenario.name,
			setupFailure: setupFailure,
			steps: steps,
			teardown: teardown,
			completedAllSteps: setupFailure == nil && steps.count == scenario.steps.count,
			durationSeconds: ScenarioRunner.seconds(duration),
			launches: launches
		)
	}
}

/// A step that names routes its installation does not declare; it is never sent.
private struct UndeclaredRoutes: Error {
	let failures: [String]
}

extension Scenario {
	/// Encode literal command data for a single substitution pass. Object keys are never expanded.
	package static func literal(_ text: String) -> String {
		text.replacingOccurrences(of: "${", with: "$${", options: .literal)
	}

	package static func literal(_ value: JSONValue) -> JSONValue {
		switch value {
		case .string(let text): .string(literal(text))
		case .array(let array): .array(array.map(literal))
		case .object(let object): .object(object.mapValues(literal))
		case .null, .number, .bool: value
		}
	}
}

/// `${name}` and `${env:NAME}` in scenario strings.
struct Substitution {

	let variables: [String: JSONValue]
	let environment: [String: String]

	/// A `${…}` placeholder (group 1 is its name) or an escaped opening delimiter (no group 1).
	static let placeholder: NSRegularExpression = {
		do {
			return try NSRegularExpression(pattern: #"\$\$\{|\$\{([^}]+)\}"#)
		} catch {
			preconditionFailure("The substitution pattern is a constant: \(error)")
		}
	}()

	/// Substitutes inside every string of `value`. A string that is exactly one `${variable}`
	/// takes the variable's JSON value as is, so a captured `true` or `3` stays typed.
	func apply(to value: JSONValue) throws -> JSONValue {
		switch value {
		case .string(let text):
			if let whole = try wholeVariable(text) { return whole }
			return .string(try apply(to: text))
		case .array(let elements):
			return .array(try elements.map { try apply(to: $0) })
		case .object(let members):
			return .object(try members.mapValues { try apply(to: $0) })
		case .null, .bool, .number:
			return value
		}
	}

	func apply(to arguments: [String: JSONValue]) throws -> [String: JSONValue] {
		try arguments.mapValues { try apply(to: $0) }
	}

	func apply(to text: String) throws -> String {
		try replacingPlaceholders(in: text) { Self.text(of: $0) }
	}

	/// Substitutes into a regular expression, escaping each value so it matches literally: a
	/// captured `a.b` must match `a.b`, not `axb`.
	func apply(toPattern pattern: String) throws -> String {
		try replacingPlaceholders(in: pattern) { NSRegularExpression.escapedPattern(for: Self.text(of: $0)) }
	}

	private static func text(of value: JSONValue) -> String {
		value.stringValue ?? value.jsonString
	}

	/// Builds the result front to back from the original, so no index is used after a mutation.
	private func replacingPlaceholders(in text: String, render: (JSONValue) -> String) throws -> String {
		var result = ""
		var cursor = text.startIndex
		for match in Self.placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
			guard let whole = Range(match.range, in: text) else { continue }
			result += text[cursor..<whole.lowerBound]
			if let name = Range(match.range(at: 1), in: text) {
				result += render(try resolve(String(text[name])))
			} else {
				result += render(.string("${"))
			}
			cursor = whole.upperBound
		}
		result += text[cursor...]
		return result
	}

	private func wholeVariable(_ text: String) throws -> JSONValue? {
		let range = NSRange(text.startIndex..., in: text)
		guard let match = Self.placeholder.firstMatch(in: text, range: range), match.range == range,
			  let name = Range(match.range(at: 1), in: text) else { return nil }
		return try resolve(String(text[name]))
	}

	private func resolve(_ name: String) throws -> JSONValue {
		if name.hasPrefix("env:") {
			let key = String(name.dropFirst(4))
			guard let value = environment[key] else {
				throw ScenarioError("environment variable '\(key)' is not set")
			}
			return .string(value)
		}
		guard let value = variables[name] else {
			throw ScenarioError("variable '\(name)' was never captured")
		}
		return value
	}
}

#endif
