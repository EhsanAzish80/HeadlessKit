//
//  Scenario.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// A declarative end-to-end test: installations of the app, the steps a user takes in them, and
/// what must be true after each step.
///
/// ```json
/// {
///   "schemaVersion": 1,
///   "name": "enable-a-model",
///   "installations": { "a": { "launch": { "mockSubscription": "subscribed" } } },
///   "steps": [
///     { "on": "a", "wait": { "condition": "route", "arguments": { "route": "home" } } },
///     { "on": "a", "goto": "drawer", "capture": { "model": "/state/models/0/id" } },
///     { "on": "a", "perform": { "action": "enable", "arguments": { "id": "${model}" } },
///       "expect": [ { "equals": { "pointer": "/state/models/0/enabled", "value": true } } ] }
///   ],
///   "teardown": []
/// }
/// ```
///
/// Decoding is strict: an unknown key anywhere is an error, so a misspelt `expect` fails the
/// scenario instead of silently asserting nothing.
public struct Scenario: Codable, Sendable, Equatable {

	/// The only schema this build reads.
	public static let supportedSchemaVersion = 1

	public let schemaVersion: Int
	public let name: String
	/// Independent installations of the app, by name. Each has its own data and its own launch.
	public let installations: [String: Installation]
	public let steps: [Step]
	/// Runs after `steps` whatever happened in them — to clean up anything a run created outside the
	/// installations, such as server-side data. Only these steps may be `bestEffort` or have `unless`.
	public let teardown: [Step]

	public init(
		schemaVersion: Int = Scenario.supportedSchemaVersion,
		name: String,
		installations: [String: Installation],
		steps: [Step],
		teardown: [Step] = []
	) {
		self.schemaVersion = schemaVersion
		self.name = name
		self.installations = installations
		self.steps = steps
		self.teardown = teardown
	}

	private enum CodingKeys: String, CodingKey, CaseIterable {
		case schemaVersion, name, installations, steps, teardown
	}

	public init(from decoder: Decoder) throws {
		try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
		name = try container.decode(String.self, forKey: .name)
		installations = try container.decode([String: Installation].self, forKey: .installations)
		steps = try container.decode([Step].self, forKey: .steps)
		teardown = try container.decodeIfPresent([Step].self, forKey: .teardown) ?? []
		// A `bestEffort` or an `unless` on a step decodes: `validate()` rejects it, as one of
		// ``problems(pointerShapes:)``, so a check before the run reports it beside the file's other
		// findings, and `load` and the runner refuse the scenario all the same.
	}

	/// Reads and validates a scenario file.
	public static func load(contentsOf url: URL) throws -> Scenario {
		let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(contentsOf: url))
		try scenario.validate()
		return scenario
	}

	/// Checks what decoding cannot: the version, and that every step names a real installation and
	/// does at most one thing. Throws the first of ``problems(pointerShapes:)``.
	public func validate() throws {
		guard let first = problems(pointerShapes: true).first else { return }
		let location = first.step.map { " \($0.phase)[\($0.index)]" } ?? ""
		throw ScenarioError("'\(name)'\(location): \(first.message)")
	}

	/// One thing ``validate()`` rejects: its step (`nil` for the scenario as a whole), and why.
	typealias Problem = (step: (phase: String, index: Int)?, message: String)

	/// Everything ``validate()`` rejects, in file order, so a check before the run can report it all
	/// at once. Without `pointerShapes`, a pointer that is not one is left out: the lint reports
	/// every pointer in its own words (``ScenarioLint``), and would say it twice.
	///
	/// A version this build does not read, or no installation, is the only problem reported: the
	/// steps cannot be judged without either.
	func problems(pointerShapes: Bool) -> [Problem] {
		guard schemaVersion == Self.supportedSchemaVersion else {
			return [(nil, "schemaVersion \(schemaVersion) is not supported (expected \(Self.supportedSchemaVersion))")]
		}
		guard installations.isEmpty == false else {
			return [(nil, "declares no installations")]
		}
		var problems: [Problem] = []
		for (phase, list) in [("steps", steps), ("teardown", teardown)] {
			for (index, step) in list.enumerated() {
				var messages: [String] = []
				if step.actionCount > 1 {
					messages.append("a step does at most one of goto, perform, wait, relaunch, openURL")
				}
				// A literal only: one with a `${…}` is read when the step runs.
				if let url = step.openURL, url.contains("${") == false, HeadlessOpenURL.url(url) == nil {
					messages.append("openURL is not a URL with a scheme: \(HeadlessOpenURL.redacted(url))")
				}
				if step.bestEffort, phase != "teardown" {
					messages.append("bestEffort is only allowed in teardown")
				}
				if let unless = step.unless {
					messages += Self.problems(unless: unless, of: step, phase: phase, pointerShapes: pointerShapes)
				}
				do {
					_ = try installation(for: step, label: "")
				} catch {
					// The label is empty, so the message starts with ": ".
					messages.append(String("\(error)".dropFirst(2)))
				}
				if pointerShapes {
					for (variable, pointer) in step.capture.sorted(by: { $0.key < $1.key }) where pointer.isEmpty == false && pointer.hasPrefix("/") == false {
						messages.append("capture '\(variable)' is not a JSON pointer: \(pointer)")
					}
				}
				for expectation in step.expect {
					messages += Self.problems(expectation, pointerShapes: pointerShapes)
				}
				problems += messages.map { ((phase, index), $0) }
			}
		}
		return problems
	}

	/// `unless` guards a cleanup that can have nothing to do: a teardown `perform`, whose skip leaves
	/// nothing behind that a later step depends on.
	private static func problems(unless: [Expectation], of step: Step, phase: String, pointerShapes: Bool) -> [String] {
		var problems: [String] = []
		if phase != "teardown" {
			problems.append("unless is only allowed in teardown")
		}
		if step.perform == nil {
			problems.append("unless is only allowed on a perform step")
		}
		// All of nothing holds, so an empty list would skip the step every time.
		if unless.isEmpty {
			problems.append("unless needs at least one expectation")
		}
		// A skipped step captures nothing, and a later `${…}` would then fail far from the cause.
		if step.capture.isEmpty == false {
			problems.append("a step with unless cannot capture")
		}
		for expectation in unless {
			if case .error = expectation {
				problems.append("unless cannot expect an error: the state it reads never is one")
				continue
			}
			problems += Self.problems(expectation, pointerShapes: pointerShapes)
			// Pointers are never substituted, so a `${…}` in one addresses a literal key, which is
			// absent: `absent` would hold and skip the step.
			if pointerShapes, let pointer = expectation.pointer, pointer.contains("${") {
				problems.append("unless cannot use a placeholder in a pointer: \(pointer)")
			}
		}
		return problems
	}

	private static func problems(_ expectation: Expectation, pointerShapes: Bool) -> [String] {
		var problems: [String] = []
		let pointer: String
		switch expectation {
		case .route, .notRoute, .error:
			return []
		case .equals(let target, _), .exists(let target), .absent(let target):
			pointer = target
		case .matches(let target, let pattern):
			pointer = target
			// Placeholders are filled at run time, with the value matched literally, so the pattern
			// is checked with each one standing in as a plain literal.
			let checked = Substitution.placeholder.stringByReplacingMatches(
				in: pattern,
				range: NSRange(pattern.startIndex..., in: pattern),
				withTemplate: "x"
			)
			if (try? NSRegularExpression(pattern: checked)) == nil {
				problems.append("invalid regular expression \(pattern)")
			}
		}
		// A pointer without the leading slash addresses nothing, so `absent` would always pass and
		// the others would always fail with a misleading "found nothing".
		if pointerShapes, pointer.isEmpty == false, pointer.hasPrefix("/") == false {
			problems.append("'\(pointer)' is not a JSON pointer (it must start with /)")
		}
		return problems
	}

	/// The installation a step runs on: the one it names, or the only one there is.
	func installation(for step: Step, label: String) throws -> String {
		if let name = step.on {
			guard installations[name] != nil else {
				throw ScenarioError("\(label): unknown installation '\(name)'")
			}
			return name
		}
		guard installations.count == 1, let only = installations.keys.first else {
			throw ScenarioError("\(label): 'on' is required when there is more than one installation")
		}
		return only
	}
}

/// How to launch one installation. `launch` is interpreted by the adopter's launcher only.
public struct Installation: Codable, Sendable, Equatable {

	public let launch: JSONValue

	public init(launch: JSONValue = .object([:])) {
		self.launch = launch
	}

	private enum CodingKeys: String, CodingKey, CaseIterable {
		case launch
	}

	public init(from decoder: Decoder) throws {
		try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		launch = try container.decodeIfPresent(JSONValue.self, forKey: .launch) ?? .object([:])
	}
}

/// One step: at most one command, then expectations on the response, then captures from it.
///
/// A step with no command observes the current screen. Every string in a command or an
/// expectation may use `${variable}` (captured earlier) and `${env:NAME}` (from the runner's
/// environment) — credentials belong in the environment, never in a scenario file. In a `matches`
/// pattern a substituted value is matched literally, never as regex syntax.
public struct Step: Codable, Sendable, Equatable {

	public let name: String?
	public let on: String?
	public let goto: Route?
	public let perform: Perform?
	public let wait: Wait?
	/// Quit the installation and launch it again with the same data, as a user reopening the app.
	public let relaunch: Bool
	/// A URL to open in the running installation, as the system delivers a deep link: the app's own
	/// `onOpenURL` or scene delegate receives it. The step answers with the screen as it is right
	/// after the hand-over, which may be before the app has acted on the link: follow with a `wait`.
	public let openURL: String?
	public let expect: [Expectation]
	/// Variable name → JSON pointer into this step's response document.
	public let capture: [String: String]
	/// Teardown only: a failure is reported as a warning instead of failing the run.
	///
	/// For cleanup that must be attempted from wherever a failed run stopped, where the same step
	/// has nothing to do after a successful one — signing out, say, when the steps already did.
	public let bestEffort: Bool
	/// Teardown `perform` only: skip the step when every one of these holds for the installation's
	/// state, read just before the step. The step is then reported as skipped — neither a pass that
	/// did something nor a warning. On any doubt (a failed read, an unresolved `${…}`, an undeclared
	/// route) the step runs as written.
	///
	/// For cleanup that has nothing to do after a successful run, where doing it anyway would only
	/// fail: `sign-out` unless no account is present. A predicate that fails safe on a typo — `equals`,
	/// `notRoute` — keeps a misspelling from skipping the step; a negated `matches` pattern does not.
	public let unless: [Expectation]?

	public init(
		name: String? = nil,
		on: String? = nil,
		goto: Route? = nil,
		perform: Perform? = nil,
		wait: Wait? = nil,
		relaunch: Bool = false,
		expect: [Expectation] = [],
		capture: [String: String] = [:],
		bestEffort: Bool = false,
		unless: [Expectation]? = nil
	) {
		self.name = name
		self.on = on
		self.goto = goto
		self.perform = perform
		self.wait = wait
		self.relaunch = relaunch
		self.openURL = nil
		self.expect = expect
		self.capture = capture
		self.bestEffort = bestEffort
		self.unless = unless
	}

	/// A step that opens `openURL` in the running installation; see ``openURL``.
	public init(
		name: String? = nil,
		on: String? = nil,
		openURL: String,
		expect: [Expectation] = [],
		capture: [String: String] = [:],
		bestEffort: Bool = false
	) {
		self.name = name
		self.on = on
		self.goto = nil
		self.perform = nil
		self.wait = nil
		self.relaunch = false
		self.openURL = openURL
		self.expect = expect
		self.capture = capture
		self.bestEffort = bestEffort
		self.unless = nil
	}

	var actionCount: Int {
		[goto != nil, perform != nil, wait != nil, relaunch, openURL != nil].filter { $0 }.count
	}

	private enum CodingKeys: String, CodingKey, CaseIterable {
		case name, on, goto, perform, wait, relaunch, openURL, expect, capture, bestEffort, unless
	}

	public init(from decoder: Decoder) throws {
		try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		name = try container.decodeIfPresent(String.self, forKey: .name)
		on = try container.decodeIfPresent(String.self, forKey: .on)
		goto = try container.decodeIfPresent(Route.self, forKey: .goto)
		perform = try container.decodeIfPresent(Perform.self, forKey: .perform)
		wait = try container.decodeIfPresent(Wait.self, forKey: .wait)
		relaunch = try container.decodeIfPresent(Bool.self, forKey: .relaunch) ?? false
		openURL = try container.decodeIfPresent(String.self, forKey: .openURL)
		expect = try container.decodeIfPresent([Expectation].self, forKey: .expect) ?? []
		capture = try container.decodeIfPresent([String: String].self, forKey: .capture) ?? [:]
		bestEffort = try container.decodeIfPresent(Bool.self, forKey: .bestEffort) ?? false
		unless = try container.decodeIfPresent([Expectation].self, forKey: .unless)
	}

	public func encode(to encoder: Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encodeIfPresent(name, forKey: .name)
		try container.encodeIfPresent(on, forKey: .on)
		try container.encodeIfPresent(goto, forKey: .goto)
		try container.encodeIfPresent(perform, forKey: .perform)
		try container.encodeIfPresent(wait, forKey: .wait)
		if relaunch { try container.encode(true, forKey: .relaunch) }
		try container.encodeIfPresent(openURL, forKey: .openURL)
		if expect.isEmpty == false { try container.encode(expect, forKey: .expect) }
		if capture.isEmpty == false { try container.encode(capture, forKey: .capture) }
		if bestEffort { try container.encode(true, forKey: .bestEffort) }
		try container.encodeIfPresent(unless, forKey: .unless)
	}
}

public struct Perform: Codable, Sendable, Equatable {

	public let action: String
	public let arguments: [String: JSONValue]

	public init(action: String, arguments: [String: JSONValue] = [:]) {
		self.action = action
		self.arguments = arguments
	}

	private enum CodingKeys: String, CodingKey, CaseIterable {
		case action, arguments
	}

	public init(from decoder: Decoder) throws {
		try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		action = try container.decode(String.self, forKey: .action)
		arguments = try container.decodeIfPresent([String: JSONValue].self, forKey: .arguments) ?? [:]
	}
}

public struct Wait: Codable, Sendable, Equatable {

	public let condition: String
	public let arguments: [String: JSONValue]
	/// Seconds; `nil` uses the app's default.
	public let timeout: Double?

	public init(condition: String, arguments: [String: JSONValue] = [:], timeout: Double? = nil) {
		self.condition = condition
		self.arguments = arguments
		self.timeout = timeout
	}

	private enum CodingKeys: String, CodingKey, CaseIterable {
		case condition, arguments, timeout
	}

	public init(from decoder: Decoder) throws {
		try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		condition = try container.decode(String.self, forKey: .condition)
		arguments = try container.decodeIfPresent([String: JSONValue].self, forKey: .arguments) ?? [:]
		timeout = try container.decodeIfPresent(Double.self, forKey: .timeout)
	}
}

/// What must hold for the step's response. Pointers address the response document
/// (`/route`, `/state/…`, `/context/…`, `/result/…`, `/error/code`).
public enum Expectation: Codable, Sendable, Equatable {
	/// `{"route": "drawer"}`
	case route(Route)
	/// `{"notRoute": "save-finding"}` — the app is on any route but this one. The route is checked
	/// against the app's declared routes like `route`'s, so a misspelling fails instead of holding.
	case notRoute(Route)
	/// `{"equals": {"pointer": "/state/count", "value": 3}}`
	case equals(pointer: String, value: JSONValue)
	/// `{"exists": "/state/models/0"}`
	case exists(pointer: String)
	/// `{"absent": "/state/error"}`
	case absent(pointer: String)
	/// `{"matches": {"pointer": "/state/name", "regex": "^Hrouda"}}` — the value must be a string.
	case matches(pointer: String, regex: String)
	/// `{"error": "unreachable"}` — the command must fail with this code. Without it, any error
	/// response fails the step.
	case error(HeadlessError.Code)

	/// The pointer the expectation reads, if it reads one.
	var pointer: String? {
		switch self {
		case .equals(let pointer, _), .exists(let pointer), .absent(let pointer), .matches(let pointer, _):
			return pointer
		case .route, .notRoute, .error:
			return nil
		}
	}

	private enum CodingKeys: String, CodingKey, CaseIterable {
		case route, notRoute, equals, exists, absent, matches, error
	}

	private struct PointerValue: Codable {
		let pointer: String
		let value: JSONValue

		private enum CodingKeys: String, CodingKey, CaseIterable {
			case pointer, value
		}

		init(pointer: String, value: JSONValue) {
			self.pointer = pointer
			self.value = value
		}

		init(from decoder: Decoder) throws {
			try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
			let container = try decoder.container(keyedBy: CodingKeys.self)
			pointer = try container.decode(String.self, forKey: .pointer)
			value = try container.decode(JSONValue.self, forKey: .value)
		}
	}

	private struct PointerRegex: Codable {
		let pointer: String
		let regex: String

		private enum CodingKeys: String, CodingKey, CaseIterable {
			case pointer, regex
		}

		init(pointer: String, regex: String) {
			self.pointer = pointer
			self.regex = regex
		}

		init(from decoder: Decoder) throws {
			try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
			let container = try decoder.container(keyedBy: CodingKeys.self)
			pointer = try container.decode(String.self, forKey: .pointer)
			regex = try container.decode(String.self, forKey: .regex)
		}
	}

	public init(from decoder: Decoder) throws {
		try StrictKeys.check(decoder, allowed: CodingKeys.allCases)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		guard container.allKeys.count == 1, let key = container.allKeys.first else {
			throw DecodingError.dataCorrupted(.init(
				codingPath: decoder.codingPath,
				debugDescription: "An expectation has exactly one of: \(CodingKeys.allCases.map(\.rawValue).joined(separator: ", "))"
			))
		}
		switch key {
		case .route:
			self = .route(try container.decode(Route.self, forKey: .route))
		case .notRoute:
			self = .notRoute(try container.decode(Route.self, forKey: .notRoute))
		case .equals:
			let body = try container.decode(PointerValue.self, forKey: .equals)
			self = .equals(pointer: body.pointer, value: body.value)
		case .exists:
			self = .exists(pointer: try container.decode(String.self, forKey: .exists))
		case .absent:
			self = .absent(pointer: try container.decode(String.self, forKey: .absent))
		case .matches:
			let body = try container.decode(PointerRegex.self, forKey: .matches)
			self = .matches(pointer: body.pointer, regex: body.regex)
		case .error:
			self = .error(try container.decode(HeadlessError.Code.self, forKey: .error))
		}
	}

	public func encode(to encoder: Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		switch self {
		case .route(let route):
			try container.encode(route, forKey: .route)
		case .notRoute(let route):
			try container.encode(route, forKey: .notRoute)
		case .equals(let pointer, let value):
			try container.encode(PointerValue(pointer: pointer, value: value), forKey: .equals)
		case .exists(let pointer):
			try container.encode(pointer, forKey: .exists)
		case .absent(let pointer):
			try container.encode(pointer, forKey: .absent)
		case .matches(let pointer, let regex):
			try container.encode(PointerRegex(pointer: pointer, regex: regex), forKey: .matches)
		case .error(let code):
			try container.encode(code, forKey: .error)
		}
	}
}

/// A scenario that cannot be run as written.
public struct ScenarioError: Error, Hashable, Sendable, CustomStringConvertible {
	public let message: String

	public init(_ message: String) {
		self.message = message
	}

	public var description: String { message }
}

/// Rejects keys a type does not declare.
enum StrictKeys {

	private struct AnyKey: CodingKey {
		let stringValue: String
		let intValue: Int? = nil
		init(stringValue: String) { self.stringValue = stringValue }
		init?(intValue: Int) { nil }
	}

	static func check<Key: CodingKey & RawRepresentable>(_ decoder: Decoder, allowed: [Key]) throws where Key.RawValue == String {
		let container = try decoder.container(keyedBy: AnyKey.self)
		let known = Set(allowed.map(\.rawValue))
		let unknown = container.allKeys.map(\.stringValue).filter { known.contains($0) == false }.sorted()
		guard unknown.isEmpty else {
			throw DecodingError.dataCorrupted(.init(
				codingPath: decoder.codingPath,
				debugDescription: "Unknown key(s) \(unknown.joined(separator: ", ")); expected \(known.sorted().joined(separator: ", "))"
			))
		}
	}
}

#endif
