//
//  SourceGateTests.swift
//  HeadlessKitTests
//
//  AIA-1006.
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

	func testEverySourceFileIsGatedFromItsFirstLineOfCodeToItsLast() throws {
		let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
		let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
		// Fail closed: finding nothing means the path is wrong, not that every file is gated.
		XCTAssertGreaterThanOrEqual(files.count, 16, "found \(files.count) sources under \(Self.sources.path)")

		for file in files {
			let code = try String(contentsOf: file, encoding: .utf8)
				.components(separatedBy: .newlines)
				.map { $0.trimmingCharacters(in: .whitespaces) }
				.filter { !$0.isEmpty && !$0.hasPrefix("//") }
			let name = file.lastPathComponent
			XCTAssertEqual(code.first, Self.gate, "\(name) must open with \(Self.gate) before any import")
			XCTAssertEqual(code.last, "#endif", "\(name) must close its gate on its last line")
		}
	}
}
