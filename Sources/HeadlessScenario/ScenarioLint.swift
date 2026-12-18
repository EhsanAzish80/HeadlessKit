//
//  ScenarioLint.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// What a scenario tool checks before it builds anything: what `Scenario.validate()` rejects, and
/// beyond it that every pointer can address the response document, and that every `${name}` is
/// captured before it is used. Each is a typo that would otherwise fail only on a Simulator, after
/// a launch.
///
/// The rest is not part of `Scenario.validate()`, which every run applies: at run time a pointer outside the
/// response is only a miss, and a never-captured `${…}` in a teardown `unless` is a doubt that runs
/// the step. The lint is the stricter reading of a file before anything is built for it.
///
/// It cannot tell a misspelt state key from a real one (`/state/nope`): nothing declares the state's
/// shape. Action names, arguments and impossible expectations are checked only when the map has a
/// catalog (``ActionLint``).
package enum ScenarioLint {

	/// The response document's top-level keys: the first token of every pointer must be one of them.
	package static let responseKeys = ["id", "ok", "route", "state", "actions", "context", "result", "error", "execution"]

	/// One line per problem, each prefixed with its step's location, in file order — steps, then
	/// teardown; within a step what `Scenario.validate()` rejects, then its undeclared routes (checked
	/// against the map's routes; an empty map checks none), then its pointers, then its placeholders,
	/// then its actions (with a catalog). Before them, what is wrong with the scenario as a whole.
	///
	/// Every finding of the file at once: a scenario `validate()` rejects is still read to its end,
	/// so one mistake does not hide the others.
	package static func failures(in scenario: Scenario, map: NavigationMap) -> [String] {
		let known = map.routeNames
		// Pointer shapes are `pointerProblems`' to report, in the same words as every other pointer.
		let rejected = scenario.problems(pointerShapes: false)
		let actions = ActionLint.failures(in: scenario, map: map)
		var captured: Set<String> = []
		var failures = rejected.filter { $0.step == nil }.map(\.message)
		for (phase, steps, actionFailures) in [("steps", scenario.steps, actions.steps), ("teardown", scenario.teardown, actions.teardown)] {
			for (index, step) in steps.enumerated() {
				let location = StepReport.location(phase: phase, index: index, name: step.name)
				failures += rejected.filter { $0.step.map { $0 == (phase, index) } ?? false }.map { "\(location): \($0.message)" }
				failures += RouteCheck.failures(in: step, phase: phase, index: index, known: known)
				failures += pointerProblems(in: step).map { "\(location): \($0)" }
				failures += placeholders(in: step).filter { !$0.hasPrefix("env:") && !captured.contains($0) }.map {
					"\(location): '${\($0)}' is never captured before this step"
				}
				failures += actionFailures[index].map { "\(location): \($0)" }
				// After the step's own uses: the runner captures only once its expectations hold.
				captured.formUnion(step.capture.keys)
			}
		}
		return failures
	}

	/// What the check accepts and a reader should still look at, one line each with its step's
	/// location: steps that assert nothing where an assertion was meant. Never a failure: a step
	/// may be there only to move the app along, and the steps after it say what must hold.
	///
	/// - `"expect": []` written out: the list says an assertion was intended, and none is made.
	///   `document` is the file as JSON, where a written-out empty list can be told from none;
	///   without it this is not checked.
	/// - a step with no command, no `expect` and no `capture`: it reads the screen and does nothing
	///   with it.
	/// - a last step that acts (`perform`, `openURL`) and neither expects nor captures: nothing
	///   after it reads what it did.
	/// - with a catalog in `map`, what ``ActionLint/warnings(in:map:)`` finds: a `goto` that only
	///   an action with several targets can take.
	package static func warnings(in scenario: Scenario, document: JSONValue? = nil, map: NavigationMap = .empty) -> [String] {
		var warnings: [String] = []
		let actions = ActionLint.warnings(in: scenario, map: map)
		for (phase, steps) in [("steps", scenario.steps), ("teardown", scenario.teardown)] {
			let written = document?.objectValue?[phase]?.arrayValue ?? []
			for (index, step) in steps.enumerated() {
				let location = StepReport.location(phase: phase, index: index, name: step.name)
				let assertsNothing = step.expect.isEmpty && step.capture.isEmpty
				if written.indices.contains(index), written[index].objectValue?["expect"]?.arrayValue?.isEmpty == true {
					warnings.append("\(location): expect is empty, so the step asserts nothing: say what must hold, or leave expect out")
				} else if assertsNothing, step.actionCount == 0 {
					warnings.append("\(location): the step has no command, no expect and no capture: it does nothing")
				} else if assertsNothing, phase == "steps", index == steps.count - 1, step.perform != nil || step.openURL != nil {
					warnings.append("\(location): the scenario ends on a step that nothing checks: add an expect, or a step that reads what it did")
				}
				if phase == "steps" {
					warnings += actions[index].map { "\(location): \($0)" }
				}
			}
		}
		return warnings
	}

	/// Why `pointer` cannot address the response document, or `nil` when it can.
	static func problem(pointer: String) -> String? {
		// Pointers are never substituted, so a placeholder in one addresses a literal key.
		if pointer.contains("${") {
			return "pointer '\(pointer)' contains '${': pointers are never substituted"
		}
		guard pointer.isEmpty == false else { return nil }
		guard pointer.hasPrefix("/") else {
			return "'\(pointer)' is not a JSON pointer (it must be empty or start with /)"
		}
		// RFC 6901 allows `~` only as `~0` or `~1`; anything else addresses nothing, and `absent`
		// would then always hold.
		if pointer.range(of: "~(?![01])", options: .regularExpression) != nil {
			return "pointer '\(pointer)' has a '~' that is not '~0' or '~1'"
		}
		let raw = pointer.dropFirst().split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
		// RFC 6901: `~1` before `~0`, so `~01` decodes to `~1`.
		let token = raw.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
		guard responseKeys.contains(token) == false else { return nil }
		return "pointer '\(pointer)' starts with '\(token)', which is not a key of the response (\(responseKeys.joined(separator: ", ")))"
	}

	/// Every pointer the step writes, with what names it: `expect equals`, `unless absent`, `capture 'id'`.
	private static func pointerProblems(in step: Step) -> [String] {
		var pointers: [(source: String, pointer: String)] = []
		for (kind, expectations) in [("expect", step.expect), ("unless", step.unless ?? [])] {
			for expectation in expectations {
				switch expectation {
				case .equals(let pointer, _): pointers.append(("\(kind) equals", pointer))
				case .exists(let pointer): pointers.append(("\(kind) exists", pointer))
				case .absent(let pointer): pointers.append(("\(kind) absent", pointer))
				case .matches(let pointer, _): pointers.append(("\(kind) matches", pointer))
				case .route, .notRoute, .error: break
				}
			}
		}
		for (variable, pointer) in step.capture.sorted(by: { $0.key < $1.key }) {
			pointers.append(("capture '\(variable)'", pointer))
		}
		return pointers.compactMap { source, pointer in problem(pointer: pointer).map { "\(source): \($0)" } }
	}

	/// Lint checks every reference. Reports protect data values while keeping the public
	/// names of actions, conditions and routes available for diagnostics and coverage.
	static func placeholders(in step: Step, dataFor substitution: Substitution? = nil) -> [String] {
		var strings: [String] = []
		func add(_ value: JSONValue) {
			switch value {
			case .string(let text): strings.append(text)
			case .array(let elements): elements.forEach(add)
			// Values only: the runner never substitutes a key.
			case .object(let members): members.sorted { $0.key < $1.key }.forEach { add($0.value) }
			case .null, .bool, .number: break
			}
		}
		if substitution == nil, let goto = step.goto {
			strings.append(goto.rawValue)
		}
		if let perform = step.perform {
			if substitution == nil { strings.append(perform.action) }
			add(.object(perform.arguments))
		}
		if let wait = step.wait {
			if substitution == nil { strings.append(wait.condition) }
			// A dynamically named condition may itself be the built-in route check.
			if (try? substitution?.apply(to: wait.condition)) != HeadlessSession.routeCondition {
				add(.object(wait.arguments))
			}
		}
		if let url = step.openURL {
			strings.append(url)
		}
		for expectation in step.expect + (step.unless ?? []) {
			switch expectation {
			case .route(let route), .notRoute(let route):
				if substitution == nil { strings.append(route.rawValue) }
			case .equals(_, let value): add(value)
			case .matches(_, let regex): strings.append(regex)
			case .exists, .absent, .error: break
			}
		}
		var names: [String] = []
		for text in strings {
			for match in Substitution.placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
				guard let range = Range(match.range(at: 1), in: text) else { continue }
				let name = String(text[range])
				if names.contains(name) == false {
					names.append(name)
				}
			}
		}
		return names
	}

	// MARK: - Why a file does not load

	/// One readable line for why a scenario file does not load: where in the file, and what is
	/// wrong — `steps[0]: unknown key 'perfrom' (expected action, arguments)`.
	package static func message(for error: any Error) -> String {
		guard let decoding = error as? DecodingError else { return "\(error)" }
		switch decoding {
		case .keyNotFound(let key, let context):
			return located("missing '\(key.stringValue)'", at: context.codingPath)
		case .typeMismatch(let type, let context):
			return located(expectation(type).map { "expected \($0)" } ?? context.debugDescription, at: context.codingPath)
		case .valueNotFound(let type, let context):
			return located("expected \(expectation(type) ?? "a value"), found null", at: context.codingPath)
		case .dataCorrupted(let context):
			if context.codingPath.isEmpty, let underlying = context.underlyingError {
				return "invalid JSON: \(reason(underlying))"
			}
			return located(reworded(context.debugDescription), at: context.codingPath)
		@unknown default:
			return "\(error)"
		}
	}

	/// `steps[0].perform: …`, or the message alone at the top level.
	private static func located(_ message: String, at path: [any CodingKey]) -> String {
		var location = ""
		for key in path {
			if let index = key.intValue {
				location += "[\(index)]"
			} else {
				location += (location.isEmpty ? "" : ".") + key.stringValue
			}
		}
		return location.isEmpty ? message : "\(location): \(message)"
	}

	/// StrictKeys' "Unknown key(s) a, b; expected x, y" as `unknown key 'a' (expected x, y)`; any
	/// other description as it is.
	private static func reworded(_ description: String) -> String {
		let prefix = "Unknown key(s) "
		guard description.hasPrefix(prefix), let separator = description.range(of: "; expected ") else { return description }
		let keys = description[description.index(description.startIndex, offsetBy: prefix.count)..<separator.lowerBound]
			.components(separatedBy: ", ")
		let expected = description[separator.upperBound...]
		let named = keys.map { "'\($0)'" }.joined(separator: ", ")
		return "unknown key\(keys.count == 1 ? "" : "s") \(named) (expected \(expected))"
	}

	/// What a JSON value of `type` is called, for the types a scenario holds; `nil` for any other.
	private static func expectation(_ type: Any.Type) -> String? {
		if type == String.self { return "a string" }
		if type == Bool.self { return "true or false" }
		if type == Int.self || type == Double.self { return "a number" }
		if type == [String: Any].self { return "an object" }
		if type == [Any].self { return "an array" }
		return nil
	}

	/// The parser's own reason for invalid JSON, without the error's type around it.
	private static func reason(_ error: any Error) -> String {
		let info = (error as NSError).userInfo
		return (info["NSDebugDescription"] as? String) ?? (error as NSError).localizedDescription
	}
}

#endif
