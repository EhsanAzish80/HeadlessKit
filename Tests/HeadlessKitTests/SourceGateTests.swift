//
//  SourceGateTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest

/// The Release-footprint guarantee holds only while every source file is gated. A new file without
/// the gate would compile into every adopter's Release build, and nothing else notices until a
/// footprint check runs.
final class SourceGateTests: XCTestCase {

	private static let gate = "#if DEBUG || HeadlessHost"

	private static let sources = URL(fileURLWithPath: #filePath)
		.deletingLastPathComponent()
		.appendingPathComponent("../../Sources")
		.standardizedFileURL

	/// Every module the kit ships. A module missing here, or with no file, fails the scan closed.
	private static let modules = ["HeadlessKit", "HeadlessKitTransport", "HeadlessScenario", "HeadlessKitUI", "HeadlessKitUIKit", "HeadlessKitProbes", "HeadlessSimulatorLauncher", "HeadlessCLI"]

	/// The one file allowed an `#else` of the gate: the `headless` executable's entry point. A release
	/// build without the trait still links the executable, so that branch must exit with an error.
	private static let releaseStub = "HeadlessCLI/main.swift"

	/// The one file allowed code outside the gate: the view-probe markers an app writes inline. Its
	/// Release shape is fixed: `@_alwaysEmitIntoClient` View methods whose Release body is `self`,
	/// so the module defines nothing and a call site compiles to nothing.
	private static let markers = "HeadlessKitProbes/ProbeMarkers.swift"

	func testEverySourceFileIsWhollyGated() throws {
		let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
		let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
		// Fail closed: finding nothing in a module means the path is wrong, not that it is gated.
		for module in Self.modules {
			XCTAssertTrue(files.contains { $0.deletingLastPathComponent().lastPathComponent == module }, "found no sources for \(module) under \(Self.sources.path)")
		}
		XCTAssertEqual(Set(files.map { $0.deletingLastPathComponent().lastPathComponent }), Set(Self.modules), "a module directory the scan does not know")

		XCTAssertTrue(files.contains(where: Self.isReleaseStub), "found no \(Self.releaseStub) under \(Self.sources.path)")
		for file in files {
			let code = try Self.code(of: file)
			if file.standardizedFileURL.path.hasSuffix("/Sources/" + Self.markers) {
				XCTAssertTrue(Self.isMarkerFile(code), "\(Self.markers) may hold only @_alwaysEmitIntoClient View methods whose release branch is `self`")
			} else if Self.isReleaseStub(file) {
				XCTAssertTrue(Self.isGatedWithReleaseStub(code), "\(Self.releaseStub) must be one \(Self.gate) block whose only #else exits with exit(1)")
			} else {
				XCTAssertTrue(Self.isWhollyGated(code), "\(file.lastPathComponent) must open with \(Self.gate) before any import and close it on its last line, with no #else, #elseif or early #endif of it")
			}
		}
	}

	/// The exception is used, and only in its own form: the executable's entry point has an `#else` of
	/// the gate (so it is not wholly gated), and that branch exits with an error.
	func testOnlyTheExecutablesEntryPointHasAReleaseBranch() throws {
		let code = try Self.code(of: Self.sources.appendingPathComponent(Self.releaseStub))
		XCTAssertFalse(Self.isWhollyGated(code), "\(Self.releaseStub) no longer has its release branch")
		XCTAssertTrue(Self.isGatedWithReleaseStub(code))

		XCTAssertTrue(Self.isGatedWithReleaseStub([Self.gate, "#if os(macOS)", "run()", "#else", "skip()", "#endif", "#else", "import Foundation", "exit(1)", "#endif"]))
		XCTAssertFalse(Self.isGatedWithReleaseStub([Self.gate, "run()", "#else", "print(\"nothing\")", "#endif"]), "a release branch that does not exit(1)")
		XCTAssertFalse(Self.isGatedWithReleaseStub([Self.gate, "run()", "exit(1)", "#endif"]), "exit(1) only in the gated branch")
		XCTAssertFalse(Self.isGatedWithReleaseStub([Self.gate, "run()", "#else", "exit(1)", "#else", "run()", "#endif"]), "two #else of the gate")
		XCTAssertFalse(Self.isGatedWithReleaseStub([Self.gate, "run()", "#elseif os(Linux)", "run()", "#else", "exit(1)", "#endif"]), "an #elseif of the gate")
		XCTAssertFalse(Self.isGatedWithReleaseStub([Self.gate, "run()", "#else", "exit(1)", "#endif", "run()"]), "code after the gate")
		XCTAssertFalse(Self.isGatedWithReleaseStub(["import Foundation", Self.gate, "run()", "#else", "exit(1)", "#endif"]), "code before the gate")
	}

	func testTheMarkerFileKeepsItsReleaseShape() throws {
		let code = try Self.code(of: Self.sources.appendingPathComponent(Self.markers))
		XCTAssertTrue(Self.isMarkerFile(code))
		XCTAssertFalse(Self.isWhollyGated(code), "the markers are meant to compile in Release")

		let method = ["@_alwaysEmitIntoClient", "public func f() -> some View {", Self.gate, "modifier(M())", "#else", "self", "#endif", "}"]
		let file = ["import SwiftUI", Self.gate, "import HeadlessKit", "#endif", "extension View {"] + method + ["}"]
		XCTAssertTrue(Self.isMarkerFile(file))
		XCTAssertFalse(Self.isMarkerFile(file.filter { $0 != "@_alwaysEmitIntoClient" }), "a method emitted into the module")
		XCTAssertFalse(Self.isMarkerFile(file.map { $0 == "self" ? "work()" : $0 }), "a release branch that does something")
		XCTAssertFalse(Self.isMarkerFile(file + ["struct Leak {}"]), "a type outside the gate")
		XCTAssertFalse(Self.isMarkerFile(file + ["let leak = 1"]), "a stored value outside the gate")
		XCTAssertFalse(Self.isMarkerFile(["import SwiftUI", Self.gate, "struct Hidden {}", "#endif"] + Array(file.dropFirst())), "a gated import block that declares something")
		XCTAssertFalse(Self.isMarkerFile(["import SwiftUI", "extension View {", "}"]), "no method at all")
	}

	func testTheScanRejectsCodeThatEscapesTheGate() {
		XCTAssertTrue(Self.isWhollyGated([Self.gate, "import Foundation", "#if canImport(Network)", "struct A {}", "#else", "struct B {}", "#endif", "#endif"]))
		XCTAssertFalse(Self.isWhollyGated(["import Foundation", Self.gate, "#endif"]), "code before the gate")
		XCTAssertFalse(Self.isWhollyGated([Self.gate, "struct A {}", "#endif", "struct B {}"]), "code after the gate")
		XCTAssertFalse(Self.isWhollyGated([Self.gate, "struct A {}", "#else", "struct B {}", "#endif"]), "an #else of the gate")
		XCTAssertFalse(Self.isWhollyGated([Self.gate, "struct A {}", "#elseif os(macOS)", "struct B {}", "#endif"]), "an #elseif of the gate")
		XCTAssertFalse(Self.isWhollyGated([Self.gate, "#endif", "struct B {}", Self.gate, "#endif"]), "closed and reopened")
	}

	/// The file's non-blank, non-comment lines, trimmed.
	private static func code(of file: URL) throws -> [String] {
		try String(contentsOf: file, encoding: .utf8)
			.components(separatedBy: .newlines)
			.map { $0.trimmingCharacters(in: .whitespaces) }
			.filter { !$0.isEmpty && !$0.hasPrefix("//") }
	}

	private static func isReleaseStub(_ file: URL) -> Bool {
		file.standardizedFileURL.path.hasSuffix("/Sources/" + releaseStub)
	}

	/// Whether `code` is one `gate` block with exactly one `#else` of it, whose branch contains
	/// `exit(1)`: no `#elseif` of the gate, no early `#endif`, nothing before or after the block.
	private static func isGatedWithReleaseStub(_ code: [String]) -> Bool {
		guard code.first == gate, code.last?.hasPrefix("#endif") == true else { return false }
		var depth = 0
		var releaseBranch: [String]?
		for (index, line) in code.enumerated() {
			if line.hasPrefix("#if") {
				depth += 1
			} else if line.hasPrefix("#endif") {
				depth -= 1
				if depth == 0, index != code.count - 1 { return false }
			} else if depth == 1, line.hasPrefix("#elseif") {
				return false
			} else if depth == 1, line.hasPrefix("#else") {
				guard releaseBranch == nil else { return false }
				releaseBranch = []
			} else if depth >= 1, releaseBranch != nil {
				releaseBranch?.append(line)
			}
		}
		return depth == 0 && releaseBranch?.contains("exit(1)") == true
	}

	/// Whether `code` has the markers' shape: imports, then `extension View` blocks whose only members
	/// are `@_alwaysEmitIntoClient public func`s, each body one `gate` block whose `#else` branch is
	/// `self` alone. A gate block at the top level may hold imports only. Nothing else may appear.
	private static func isMarkerFile(_ code: [String]) -> Bool {
		let declarations = ["struct ", "class ", "enum ", "actor ", "protocol ", "var ", "let ", "static ", "typealias ", "init(", "func ", "subscript"]
		var functions = 0
		var index = 0
		var inExtension = false
		while index < code.count {
			let line = code[index]
			if line == gate {
				// Find this block's #else (if any) and #endif at its own depth.
				var depth = 0
				var elseIndex: Int?
				var end: Int?
				for inner in index..<code.count {
					let candidate = code[inner]
					if candidate.hasPrefix("#if") { depth += 1 }
					else if candidate.hasPrefix("#endif") { depth -= 1; if depth == 0 { end = inner; break } }
					else if depth == 1, candidate.hasPrefix("#elseif") { return false }
					else if depth == 1, candidate.hasPrefix("#else") { elseIndex = inner }
				}
				guard let end else { return false }
				if inExtension {
					// A method body: the release branch is `self` alone.
					guard let elseIndex, Array(code[(elseIndex + 1)..<end]) == ["self"] else { return false }
				} else {
					// The import block: imports only, no #else.
					guard elseIndex == nil, code[(index + 1)..<end].allSatisfy({ $0.hasPrefix("import ") }) else { return false }
				}
				index = end + 1
				continue
			}
			if line.hasPrefix("import ") || line == "}" || line == "@_alwaysEmitIntoClient" || line.hasPrefix(")") {
				// `}` closes a method or the extension; `)` ends a multi-line parameter list.
				if line == "}", inExtension, index + 1 < code.count, code[index + 1].hasPrefix("@_alwaysEmitIntoClient") == false,
				   code[index + 1] != "}" {
					inExtension = code[index + 1] == "extension View {"
				}
			} else if line == "extension View {" {
				inExtension = true
			} else if line.hasPrefix("public func ") {
				guard inExtension, index > 0, code[index - 1] == "@_alwaysEmitIntoClient" else { return false }
				functions += 1
			} else if inExtension, line.hasSuffix(",") || line.hasSuffix("Void") {
				// A parameter line of a multi-line signature.
				if declarations.contains(where: { line.hasPrefix($0) }) { return false }
			} else {
				return false
			}
			index += 1
		}
		return functions > 0
	}

	/// Whether `code` (non-blank, non-comment lines) is one `gate` block: it opens on the first
	/// line, closes on the last, and no `#else`/`#elseif` of it, nor an early `#endif`, lets code out.
	private static func isWhollyGated(_ code: [String]) -> Bool {
		guard code.first == gate, code.last?.hasPrefix("#endif") == true else { return false }
		var depth = 0
		for (index, line) in code.enumerated() {
			if line.hasPrefix("#if") {
				depth += 1
			} else if line.hasPrefix("#endif") {
				depth -= 1
				if depth == 0, index != code.count - 1 { return false }
			} else if depth == 1, line.hasPrefix("#else") || line.hasPrefix("#elseif") {
				return false
			}
		}
		return depth == 0
	}
}
