//
//  Arguments.swift
//  HeadlessKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation

/// The arguments of one action or wait, already validated against its parameters.
///
/// The session validates before any handler runs: unknown names, missing required values and
/// values of the wrong type or outside the declared `allowed` and bounds never reach adopter code. Typed accessors still throw, so a handler
/// that asks for a parameter it did not declare fails loudly instead of reading nothing.
public struct Arguments: Sendable, Equatable {

	public let values: [String: JSONValue]

	public init(_ values: [String: JSONValue] = [:]) {
		self.values = values
	}

	public subscript(name: String) -> JSONValue? {
		values[name]
	}

	public func string(_ name: String) throws -> String {
		guard let value = values[name]?.stringValue else { throw Self.missing(name, "a string") }
		return value
	}

	public func integer(_ name: String) throws -> Int {
		guard let value = values[name]?.intValue else { throw Self.missing(name, "an integer") }
		return value
	}

	public func number(_ name: String) throws -> Double {
		guard let value = values[name]?.numberValue else { throw Self.missing(name, "a number") }
		return value
	}

	public func boolean(_ name: String) throws -> Bool {
		guard let value = values[name]?.boolValue else { throw Self.missing(name, "a boolean") }
		return value
	}

	private static func missing(_ name: String, _ kind: String) -> HeadlessError {
		HeadlessError(.invalidArgument, "'\(name)' must be \(kind)")
	}

	/// Validates raw client arguments against `parameters`. Types are strict: each value
	/// must already be the declared JSON type — a string for `string`, an integral number for
	/// `integer`, a finite number for `number`, a boolean for `boolean`. Converting command-line text
	/// is the command line's job (it can read the declared types first), not the
	/// protocol's: `"3"` for an integer is rejected, as is `7` for a string.
	///
	/// The per-argument-set half of the one validator: unknown names, then missing required names,
	/// then ``problem(with:for:)`` for each present value.
	///
	/// - Parameter subject: names the action or condition in error messages.
	package static func validated(
		_ raw: [String: JSONValue],
		against parameters: [ParameterSpec],
		subject: String
	) throws -> Arguments {
		let declared = Dictionary(parameters.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
		// Rejected rather than ignored: a misspelt optional argument would otherwise be dropped and
		// the action would run with its default, which is the wrong action, silently.
		let unknown = raw.keys.filter { declared[$0] == nil }.sorted()
		guard unknown.isEmpty else {
			let expected = parameters.map(\.name).joined(separator: ", ")
			throw HeadlessError(
				.invalidArgument,
				"\(subject) does not take \(unknown.joined(separator: ", ")) (parameters: \(expected.isEmpty ? "none" : expected))"
			)
		}
		var result: [String: JSONValue] = [:]
		for parameter in parameters {
			guard let value = raw[parameter.name], value != .null else {
				if parameter.isRequired {
					throw HeadlessError(.invalidArgument, "\(subject) requires '\(parameter.name)'")
				}
				continue
			}
			if let problem = problem(with: value, for: parameter) {
				throw HeadlessError(.invalidArgument, "\(subject): \(problem)")
			}
			result[parameter.name] = value
		}
		return Arguments(result)
	}

	/// The per-value half of the one validator: why `value` is not acceptable for `parameter`, or
	/// `nil` when it is. The type first, then `allowed`, then `minLength`, then `maxLength`, then the bounds — each
	/// only on the kind it applies to; a constraint on another kind is a declaration problem, not the value's.
	package static func problem(with value: JSONValue, for parameter: ParameterSpec) -> String? {
		finding(with: value, for: parameter)?.message
	}

	/// One of the session's checks on an argument set, by the name a report gives it.
	package enum Check: String, Sendable {
		case unknownName = "an undeclared name"
		case missing = "a missing required value"
		case type = "the type"
		case allowed
		case minLength
		case maxLength
		case bounds = "minimum/maximum"
	}

	/// The check that makes ``validated(_:against:subject:)`` refuse `raw`, in its order, or `nil`
	/// when it accepts it: for a host that holds the arguments and the parameters and reports which
	/// declared rule a refusal exercised, without the app's message, which may quote a value.
	package static func refusingCheck(_ raw: [String: JSONValue], against parameters: [ParameterSpec]) -> Check? {
		let declared = Set(parameters.map(\.name))
		guard raw.keys.allSatisfy(declared.contains) else { return .unknownName }
		for parameter in parameters {
			guard let value = raw[parameter.name], value != .null else {
				if parameter.isRequired { return .missing }
				continue
			}
			if let finding = finding(with: value, for: parameter) { return finding.check }
		}
		return nil
	}

	/// ``problem(with:for:)``, with the check that found it.
	private static func finding(with value: JSONValue, for parameter: ParameterSpec) -> (check: Check, message: String)? {
		let name = parameter.name
		guard convert(value, to: parameter.kind) != nil else {
			// A string or a nested value can contain credentials. Never quote it in an error.
			let received: String
			switch value {
			case .string: received = "a string"
			case .array: received = "an array"
			case .object: received = "an object"
			case .bool, .number, .null: received = value.jsonString
			}
			return (.type, "'\(name)' must be \(parameter.kind.rawValue), got \(received)")
		}
		if parameter.kind == .string, let allowed = parameter.allowed, let text = value.stringValue,
		   allowed.contains(text) == false {
			return (.allowed, "'\(name)' must be one of: \(allowed.joined(separator: ", "))")
		}
		// Characters as a reader counts them, and nothing trimmed: what counts as blank is the app's rule.
		if parameter.kind == .string, let minLength = parameter.minLength, let text = value.stringValue,
		   text.count < minLength {
			return (.minLength, "'\(name)' must be at least \(minLength) character\(minLength == 1 ? "" : "s") long, got \(text.count)")
		}
		// The count alone: the value is by definition long, and would bury the message.
		if parameter.kind == .string, let maxLength = parameter.maxLength, let text = value.stringValue,
		   text.count > maxLength {
			return (.maxLength, "'\(name)' must be at most \(maxLength) character\(maxLength == 1 ? "" : "s") long, got \(text.count)")
		}
		guard parameter.kind == .integer || parameter.kind == .number, let number = value.numberValue else { return nil }
		let got = ParameterSpec.format(number)
		switch (parameter.minimum, parameter.maximum) {
		case let (minimum?, maximum?) where number < minimum || number > maximum:
			return (.bounds, "'\(name)' must be \(ParameterSpec.format(minimum)) to \(ParameterSpec.format(maximum)), got \(got)")
		case let (minimum?, nil) where number < minimum:
			return (.bounds, "'\(name)' must be at least \(ParameterSpec.format(minimum)), got \(got)")
		case let (nil, maximum?) where number > maximum:
			return (.bounds, "'\(name)' must be at most \(ParameterSpec.format(maximum)), got \(got)")
		default:
			return nil
		}
	}

	/// `value` when it is of `kind`, or `nil` when it is not. Written with explicit branches: every
	/// `nil` here must mean "the wrong type", never a JSON null.
	private static func convert(_ value: JSONValue, to kind: ParameterSpec.Kind) -> JSONValue? {
		switch kind {
		case .string: convertToString(value)
		case .integer: convertToInteger(value)
		case .number: convertToNumber(value)
		case .boolean: convertToBoolean(value)
		}
	}

	private static func convertToString(_ value: JSONValue) -> JSONValue? {
		switch value {
		case .string:
			return value
		case .null, .number, .bool, .array, .object:
			return nil
		}
	}

	private static func convertToInteger(_ value: JSONValue) -> JSONValue? {
		switch value {
		case .number(let number):
			guard JSONValue.exactInteger(number) != nil else { return nil }
			return value
		case .null, .bool, .string, .array, .object:
			return nil
		}
	}

	private static func convertToNumber(_ value: JSONValue) -> JSONValue? {
		switch value {
		case .number(let number):
			return number.isFinite ? value : nil
		case .null, .bool, .string, .array, .object:
			return nil
		}
	}

	private static func convertToBoolean(_ value: JSONValue) -> JSONValue? {
		switch value {
		case .bool:
			return value
		case .null, .number, .string, .array, .object:
			return nil
		}
	}
}

#endif
