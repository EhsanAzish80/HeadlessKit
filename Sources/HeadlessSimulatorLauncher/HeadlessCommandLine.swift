//
//  HeadlessCommandLine.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// Reads `exec` arguments as a command: `state`, `goto settings`, `perform enable id=…`,
/// `wait loaded id=… timeout=60`, `wait route settings`.
enum HeadlessCommandLine {

	struct Invalid: Error, CustomStringConvertible {
		let description: String
	}

	static func parse(_ words: [String]) throws -> Command {
		guard let verb = words.first else {
			throw Invalid(description: "expected a command: help, state, actions, map, goto, perform, wait")
		}
		let rest = Array(words.dropFirst())
		switch verb {
		case "help", "state", "actions":
			guard rest.isEmpty else { throw Invalid(description: "'\(verb)' takes no arguments") }
			// `actions` is `state`: every response lists the current actions.
			return verb == "help" ? .help : .state
		case "map":
			// `exec` passes everything after the command through verbatim, so `exec map --format dot`
			// arrives here with the option as a word.
			guard rest.isEmpty else {
				throw Invalid(description: "'map' takes no arguments; options go before the command: exec --format dot map")
			}
			return .map
		case "goto":
			guard rest.count == 1 else { throw Invalid(description: "usage: goto <route>") }
			return .goto(Route(rest[0]))
		case "perform":
			guard let action = rest.first else { throw Invalid(description: "usage: perform <action> [name=value …]") }
			return .perform(action: action, arguments: try pairs(Array(rest.dropFirst())))
		case "wait":
			guard let condition = rest.first else { throw Invalid(description: "usage: wait <condition> [name=value …] [timeout=<seconds>], or wait route <name> [timeout=<seconds>]") }
			var words = Array(rest.dropFirst())
			// `wait route settings`: the built-in condition's one parameter, without its name.
			var route: String?
			if condition == HeadlessSession.routeCondition, let word = words.first, word.contains("=") == false {
				route = word
				words.removeFirst()
			}
			var arguments = try pairs(words)
			if let route {
				guard arguments["route"] == nil else {
					throw Invalid(description: "wait route: the route is given twice, as '\(route)' and as route=…")
				}
				arguments["route"] = .string(route)
			}
			var timeout: Double?
			if let raw = arguments.removeValue(forKey: "timeout") {
				guard let text = raw.stringValue, let seconds = Double(text), seconds.isFinite, seconds >= 0 else {
					throw Invalid(description: "timeout must be a number of seconds")
				}
				timeout = seconds
			}
			return .wait(condition: condition, arguments: arguments, timeout: timeout)
		default:
			throw Invalid(description: "unknown command '\(verb)'")
		}
	}

	/// `command` with its `name=value` text converted to the types the app declares.
	///
	/// The protocol takes native JSON types only, so the command line asks first: `perform` reads the
	/// current screen's actions (from `state`), `wait` reads `help`'s conditions (the built-in `route` included).
	/// Text becomes the declared kind and is never guessed from its look: `title=2024` stays a string
	/// for a string parameter. A command without arguments needs no conversion and costs no extra
	/// request. An action or parameter the app does not declare is left as text, so the app's own
	/// answer (`unknownAction`, `invalidArgument`) says what is wrong.
	static func typed(_ command: Command, via driver: any HeadlessDriving) async throws -> Command {
		switch command {
		case .perform(let action, let arguments) where arguments.isEmpty == false:
			let offered = try await driver.send(.state).actions
			guard let spec = offered.first(where: { $0.name == action }) else { return command }
			return .perform(action: action, arguments: try typed(arguments, against: spec.parameters, subject: "'\(action)'"))
		case .wait(let condition, let arguments, let timeout) where arguments.isEmpty == false:
			let help = try await driver.send(.help)
			guard let spec = try conditions(in: help).first(where: { $0.name == condition }) else { return command }
			return .wait(
				condition: condition,
				arguments: try typed(arguments, against: spec.parameters, subject: "condition '\(condition)'"),
				timeout: timeout
			)
		case .help, .state, .map, .perform, .goto, .wait:
			return command
		}
	}

	/// The largest integer a JSON number (a `Double`) holds exactly: beyond it, `Int` → `Double`
	/// rounds, and the app would receive a different number than the one typed.
	static let largestExactInteger = 9_007_199_254_740_991

	/// Converts each textual argument `parameters` declares to its kind; others stay text.
	static func typed(
		_ arguments: [String: JSONValue],
		against parameters: [ParameterSpec],
		subject: String
	) throws -> [String: JSONValue] {
		var result = arguments
		for parameter in parameters {
			guard case .string(let text) = arguments[parameter.name] else { continue }
			result[parameter.name] = try convert(text, to: parameter.kind, name: parameter.name, subject: subject)
		}
		return result
	}

	private static func convert(_ text: String, to kind: ParameterSpec.Kind, name: String, subject: String) throws -> JSONValue {
		func invalid(_ expected: String) -> Invalid {
			Invalid(description: "\(subject): '\(name)' must be \(expected), got '\(text)'")
		}
		switch kind {
		case .string:
			return .string(text)
		case .integer:
			// A range, not `abs`: `abs(Int.min)` traps.
			guard let integer = Int(text), (-largestExactInteger...largestExactInteger).contains(integer) else {
				throw invalid("an integer within ±\(largestExactInteger)")
			}
			return .number(Double(integer))
		case .number:
			guard let number = Double(text), number.isFinite else { throw invalid("a finite number") }
			return .number(number)
		case .boolean:
			switch text.lowercased() {
			case "true": return .bool(true)
			case "false": return .bool(false)
			default: throw invalid("true or false")
			}
		}
	}

	/// `help`'s wait conditions. Unreadable ones are an error here: sending the text unconverted
	/// would make the app report a type error for a value the user typed correctly.
	private static func conditions(in help: Response) throws -> [WaitConditionSpec] {
		guard let value = help.result?.value(at: "/conditions") else {
			throw Invalid(description: "the app's help lists no wait conditions, so the arguments cannot be typed: \(help.error?.description ?? "no result")")
		}
		do {
			let data = try HeadlessCoding.makeEncoder().encode(value)
			return try HeadlessCoding.makeDecoder().decode([WaitConditionSpec].self, from: data)
		} catch {
			throw Invalid(description: "the app's wait conditions could not be read, so the arguments cannot be typed: \(error)")
		}
	}

	/// `name=value` words as text; ``typed(_:via:)`` converts them to the declared types. `name=` is
	/// the empty string, as a scenario's `""` is; a word without `=`, or without a name, is an error.
	private static func pairs(_ words: [String]) throws -> [String: JSONValue] {
		var result: [String: JSONValue] = [:]
		for word in words {
			let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
			guard parts.count == 2, parts[0].isEmpty == false else {
				throw Invalid(description: "expected name=value, got '\(word)'")
			}
			result[parts[0]] = .string(parts[1])
		}
		return result
	}
}

#endif
#endif
