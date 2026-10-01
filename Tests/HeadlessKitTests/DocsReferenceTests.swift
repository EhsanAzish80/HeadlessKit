//
//  DocsReferenceTests.swift
//  HeadlessKitTests
//
//  Brittle on purpose, and in two known ways. It scrapes source text (the error codes in Wire.swift,
//  `ParameterSpec.Kind`'s cases in Screens.swift, `Arguments`' public methods in Arguments.swift),
//  so a reformatted declaration can make it find nothing; it fails closed then, by asserting each
//  list is non-empty. And it parses the strict decoders' error messages ("…; expected a, b",
//  "…exactly one of: a, b"), so rewording those messages breaks it. Either break is a test to fix,
//  not a reason to drop the check: the point is that a new code, kind, method, scenario key or
//  command cannot ship without its line in the docs.
//
//  The forms it looks for: a code, a scenario key or an expectation kind as `name`; a parameter
//  kind as `.name`; an `Arguments` method as `name(_:)`; a `headless` command as `name` in README.md.
//

import Foundation
import XCTest
import HeadlessKit
import HeadlessScenario
@testable import HeadlessSimulatorLauncher

/// The hand-written references stay complete: every error code, parameter kind and `Arguments`
/// method in docs/API.md, every scenario key and expectation kind in docs/SCENARIOS.md, and every
/// `headless` command in README.md.
final class DocsReferenceTests: XCTestCase {

	private static let root = URL(fileURLWithPath: #filePath)
		.deletingLastPathComponent()
		.appendingPathComponent("../..")
		.standardizedFileURL

	private static func text(_ path: String) throws -> String {
		try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
	}

	/// Group 1 of every match of `pattern` in `text`, in order.
	private static func captures(_ pattern: String, in text: String) throws -> [String] {
		let regex = try NSRegularExpression(pattern: pattern)
		return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
			Range(match.range(at: 1), in: text).map { String(text[$0]) }
		}
	}

	private func assertMentions(_ names: [String], in path: String, as form: (String) -> String, what: String, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertFalse(names.isEmpty, "found no \(what) to look for", file: file, line: line)
		let document = try Self.text(path)
		for name in names {
			XCTAssertTrue(document.contains(form(name)), "\(path) does not mention \(what) \(form(name))", file: file, line: line)
		}
	}

	// MARK: - docs/API.md

	func testAPIReferenceNamesEveryErrorCode() throws {
		let codes = try Self.captures(#"public static let (\w+) = Code\("#, in: Self.text("Sources/HeadlessKit/Wire.swift"))
		try assertMentions(codes, in: "docs/API.md", as: { "`\($0)`" }, what: "the error code")
	}

	func testAPIReferenceNamesEveryParameterKind() throws {
		let screens = try Self.text("Sources/HeadlessKit/Screens.swift")
		let body = try XCTUnwrap(try Self.captures(#"public enum Kind[^{]*\{([^}]*)\}"#, in: screens).first, "no ParameterSpec.Kind in Screens.swift")
		let kinds = try Self.captures(#"case (\w+)"#, in: body)
		try assertMentions(kinds, in: "docs/API.md", as: { "`.\($0)`" }, what: "the parameter kind")
	}

	func testAPIReferenceNamesEveryArgumentsMethod() throws {
		let source = try Self.text("Sources/HeadlessKit/Arguments.swift")
		let methods = try Self.captures(#"public func (\w+)\("#, in: source)
		try assertMentions(methods, in: "docs/API.md", as: { "`\($0)(_:)`" }, what: "the Arguments method")
		// The other public accessors: properties by name, subscripts by their labels.
		let properties = try Self.captures(#"public (?:let|var) (\w+)"#, in: source)
		try assertMentions(properties, in: "docs/API.md", as: { "`\($0)`" }, what: "the Arguments property")
		let subscripts = try Self.captures(#"public subscript\((\w+):"#, in: source)
		try assertMentions(subscripts, in: "docs/API.md", as: { "`subscript(\($0):)`" }, what: "the Arguments subscript")
	}

	// MARK: - docs/SCENARIOS.md

	/// The keys a strict decoder accepts, from its own message for an unknown key:
	/// `Unknown key(s) zzz; expected a, b, c`.
	private static func acceptedKeys<T: Decodable>(of type: T.Type) throws -> [String] {
		do {
			_ = try HeadlessCoding.makeDecoder().decode(T.self, from: Data(#"{"zzz": 1}"#.utf8))
		} catch DecodingError.dataCorrupted(let context) {
			let marker = "; expected "
			guard let range = context.debugDescription.range(of: marker) else {
				throw ParseFailure(description: "\(T.self)'s message has no '\(marker)': \(context.debugDescription)")
			}
			return context.debugDescription[range.upperBound...].components(separatedBy: ", ")
		}
		throw ParseFailure(description: "\(T.self) decoded an unknown key, or failed some other way")
	}

	private struct ParseFailure: Error, CustomStringConvertible {
		let description: String
	}

	func testScenarioReferenceNamesEveryKey() throws {
		let keys = try [
			Self.acceptedKeys(of: Scenario.self),
			Self.acceptedKeys(of: Installation.self),
			Self.acceptedKeys(of: Step.self),
			Self.acceptedKeys(of: Perform.self),
			Self.acceptedKeys(of: Wait.self)
		].flatMap { $0 }
		try assertMentions(keys, in: "docs/SCENARIOS.md", as: { "`\($0)`" }, what: "the scenario key")
	}

	func testScenarioReferenceNamesEveryExpectation() throws {
		let kinds: [String]
		do {
			_ = try HeadlessCoding.makeDecoder().decode(Expectation.self, from: Data("{}".utf8))
			return XCTFail("an empty expectation decoded")
		} catch DecodingError.dataCorrupted(let context) {
			let marker = "exactly one of: "
			let range = try XCTUnwrap(context.debugDescription.range(of: marker), "Expectation's message has no '\(marker)': \(context.debugDescription)")
			kinds = context.debugDescription[range.upperBound...].components(separatedBy: ", ")
		}
		try assertMentions(kinds, in: "docs/SCENARIOS.md", as: { "`\($0)`" }, what: "the expectation")
	}

	// MARK: - README.md

	/// The command names in `help`'s COMMANDS section: each line indented two spaces, its first word.
	func testREADMENamesEveryCommand() throws {
		let usage = HeadlessToolCommand.usage(invocation: "headless", upOptions: [])
		let lines = usage.components(separatedBy: "\n")
		let start = try XCTUnwrap(lines.firstIndex(of: "COMMANDS:"), "no COMMANDS: in the usage text")
		let section = lines[(start + 1)...].prefix { $0.isEmpty == false }
		let commands = section.compactMap { line -> String? in
			guard line.hasPrefix("  "), line.hasPrefix("   ") == false else { return nil }
			return line.split(separator: " ").first.map(String.init)
		}
		try assertMentions(commands, in: "README.md", as: { "`\($0)`" }, what: "the command")
	}
}
