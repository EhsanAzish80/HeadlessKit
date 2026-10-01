//
//  HeadlessLaunchStageTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessSimulatorLauncher

/// `headless.json` projects staging fixture files through a scenario's `launch` block.
final class HeadlessLaunchStageTests: XCTestCase {

	private var root: URL!
	/// Holds `headless.json` and `Fixtures/`.
	private var project: URL!
	/// Stands in for the app's data container.
	private var container: URL!
	private let manager = FileManager.default

	override func setUpWithError() throws {
		root = manager.temporaryDirectory.appendingPathComponent("HeadlessLaunchStageTests-\(UUID().uuidString)", isDirectory: true)
		project = root.appendingPathComponent("dir", isDirectory: true)
		container = root.appendingPathComponent("container", isDirectory: true)
		try manager.createDirectory(at: project.appendingPathComponent("Fixtures"), withIntermediateDirectories: true)
		try manager.createDirectory(at: container, withIntermediateDirectories: true)
		try Data(#"{ "app": "App.app" }"#.utf8).write(to: project.appendingPathComponent(HeadlessProjectFile.fileName))
		try write("corrupt", to: project.appendingPathComponent("Fixtures/corrupt.json"))
		try write("outside", to: root.appendingPathComponent("outside.json"))
	}

	override func tearDownWithError() throws {
		try? manager.removeItem(at: root) // Best-effort cleanup of a temp directory.
	}

	private func write(_ text: String, to url: URL) throws {
		try Data(text.utf8).write(to: url)
	}

	private func contents(_ relativePath: String) throws -> String {
		String(decoding: try Data(contentsOf: container.appendingPathComponent(relativePath)), as: UTF8.self)
	}

	private func prepare(_ options: JSONValue) throws -> HeadlessLaunchPreparation {
		try HeadlessProjectFile.load(from: project).prepareLaunch(options)
	}

	private func assertRefused(_ options: JSONValue, containing text: String, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertThrowsError(try prepare(options), file: file, line: line) { error in
			XCTAssertTrue("\(error)".contains(text), "\(error)", file: file, line: line)
		}
	}

	private func assertStageRefused(_ options: JSONValue, containing text: String, file: StaticString = #filePath, line: UInt = #line) throws {
		let stage = try XCTUnwrap(try prepare(options).stage, file: file, line: line)
		XCTAssertThrowsError(try stage(container), file: file, line: line) { error in
			XCTAssertTrue("\(error)".contains(text), "\(error)", file: file, line: line)
		}
	}

	// MARK: Copying

	func testCopiesIntoANestedDestinationAndAgainOnEveryLaunch() throws {
		let stage = try XCTUnwrap(try prepare(["stage": ["Documents/Nested/sync-ups.json": "Fixtures/corrupt.json"]]).stage)
		try stage(container)
		XCTAssertEqual(try contents("Documents/Nested/sync-ups.json"), "corrupt")

		// The app rewrote it; a relaunch runs the same closure and restores the fixture.
		try write("written by the app", to: container.appendingPathComponent("Documents/Nested/sync-ups.json"))
		try stage(container)
		XCTAssertEqual(try contents("Documents/Nested/sync-ups.json"), "corrupt")
	}

	func testReplacesAnExistingFile() throws {
		try manager.createDirectory(at: container.appendingPathComponent("Documents"), withIntermediateDirectories: true)
		try write("old", to: container.appendingPathComponent("Documents/sync-ups.json"))
		try XCTUnwrap(try prepare(["stage": ["Documents/sync-ups.json": "Fixtures/corrupt.json"]]).stage)(container)
		XCTAssertEqual(try contents("Documents/sync-ups.json"), "corrupt")
	}

	func testEntriesAreSortedByDestination() throws {
		let files = try HeadlessProjectFile.stagedFiles(["b/x": "Fixtures/corrupt.json", "a/y": "Fixtures/corrupt.json", "Documents/z": "Fixtures/corrupt.json"], directory: project)
		XCTAssertEqual(files.map(\.destination), ["Documents/z", "a/y", "b/x"])
	}

	func testArgumentsStillWorkAlongsideStageAndAnEmptyStageStagesNothing() throws {
		let preparation = try prepare(["arguments": ["-a", "1"], "stage": ["Documents/a.json": "Fixtures/corrupt.json"]])
		XCTAssertEqual(preparation.arguments, ["-a", "1"])
		XCTAssertNotNil(preparation.stage)
		XCTAssertEqual(try prepare(["arguments": ["-b"]]).arguments, ["-b"])
		XCTAssertNil(try prepare(["stage": [:]]).stage, "nothing to stage: the container is never looked up")
	}

	// MARK: Refusals before any device work

	func testAnUnknownKeyIsStillRefused() {
		assertRefused(["flags": [:]], containing: "unknown launch option(s): flags")
		assertRefused(["-a"], containing: "must be an object")
	}

	func testRefusesASourceOutsideTheDirectory() throws {
		assertRefused(["stage": ["Documents/a.json": "../outside.json"]], containing: "outside the headless.json directory")
		assertRefused(["stage": ["Documents/a.json": .string(root.appendingPathComponent("outside.json").path)]], containing: "must be relative")
		try manager.createSymbolicLink(at: project.appendingPathComponent("Fixtures/link.json"), withDestinationURL: root.appendingPathComponent("outside.json"))
		assertRefused(["stage": ["Documents/a.json": "Fixtures/link.json"]], containing: "outside the headless.json directory")
	}

	func testASiblingSharingTheDirectorysNameAsAPrefixIsOutside() throws {
		let sibling = root.appendingPathComponent("dir-foo", isDirectory: true)
		try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
		try write("sibling", to: sibling.appendingPathComponent("x.json"))
		assertRefused(["stage": ["Documents/a.json": "../dir-foo/x.json"]], containing: "outside the headless.json directory")
	}

	func testASymlinkResolvingInsideTheDirectoryIsAccepted() throws {
		try manager.createSymbolicLink(at: project.appendingPathComponent("Fixtures/alias.json"), withDestinationURL: project.appendingPathComponent("Fixtures/corrupt.json"))
		try XCTUnwrap(try prepare(["stage": ["Documents/a.json": "Fixtures/alias.json"]]).stage)(container)
		XCTAssertEqual(try contents("Documents/a.json"), "corrupt")
	}

	func testRefusesAMissingSourceADirectoryAndANonStringValue() {
		assertRefused(["stage": ["Documents/a.json": "Fixtures/missing.json"]], containing: "does not exist")
		assertRefused(["stage": ["Documents/a.json": "Fixtures"]], containing: "is a directory")
		assertRefused(["stage": ["Documents/a.json": 3]], containing: "the source must be a string")
		assertRefused(["stage": ["Documents/a.json": ""]], containing: "the source is empty")
		assertRefused(["stage": ["Fixtures/corrupt.json"]], containing: "must be an object")
	}

	func testRefusesADestinationWithDotsAnAbsoluteOneAndAnEmptyOne() {
		assertRefused(["stage": ["Documents/../../escape.json": "Fixtures/corrupt.json"]], containing: "\"..\" components")
		assertRefused(["stage": ["./a.json": "Fixtures/corrupt.json"]], containing: "\"..\" components")
		assertRefused(["stage": ["/tmp/a.json": "Fixtures/corrupt.json"]], containing: "not absolute")
		assertRefused(["stage": ["": "Fixtures/corrupt.json"]], containing: "is empty")
		assertRefused(["stage": ["/": "Fixtures/corrupt.json"]], containing: "not absolute")
	}

	// MARK: Refusals in the container

	func testRefusesADestinationWhoseAncestorInTheContainerLinksOutside() throws {
		let outside = root.appendingPathComponent("elsewhere", isDirectory: true)
		try manager.createDirectory(at: outside, withIntermediateDirectories: true)
		try manager.createSymbolicLink(at: container.appendingPathComponent("Documents"), withDestinationURL: outside)
		try assertStageRefused(["stage": ["Documents/Deeper/a.json": "Fixtures/corrupt.json"]], containing: "outside the app's data container")
		XCTAssertFalse(manager.fileExists(atPath: outside.appendingPathComponent("Deeper").path), "nothing was written outside")
	}

	/// The destination itself is never followed: a symlink there, even one leading outside, is
	/// replaced by a plain file in the container.
	func testReplacesAnExistingDestinationThatLinksOutsideWithAFile() throws {
		try manager.createSymbolicLink(at: container.appendingPathComponent("a.json"), withDestinationURL: root.appendingPathComponent("outside.json"))
		try XCTUnwrap(try prepare(["stage": ["a.json": "Fixtures/corrupt.json"]]).stage)(container)
		let attributes = try manager.attributesOfItem(atPath: container.appendingPathComponent("a.json").path)
		XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular, "the link was replaced, not followed")
		XCTAssertEqual(try contents("a.json"), "corrupt")
		XCTAssertEqual(String(decoding: try Data(contentsOf: root.appendingPathComponent("outside.json")), as: UTF8.self), "outside")
	}

	/// The destination resolves back inside, but the directory it is written through does not: the
	/// copy would replace `outside/file`, so it is refused.
	func testRefusesADestinationWhoseParentLinksOutsideEvenWhenItResolvesBackInside() throws {
		let outside = root.appendingPathComponent("outside", isDirectory: true)
		try manager.createDirectory(at: outside, withIntermediateDirectories: true)
		let safe = container.appendingPathComponent("safe")
		try write("safe", to: safe)
		try manager.createSymbolicLink(at: container.appendingPathComponent("Documents"), withDestinationURL: outside)
		try manager.createSymbolicLink(at: outside.appendingPathComponent("file"), withDestinationURL: safe)
		try assertStageRefused(["stage": ["Documents/file": "Fixtures/corrupt.json"]], containing: "outside the app's data container")
		XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: outside.appendingPathComponent("file").path), safe.path, "outside/file is untouched")
		XCTAssertEqual(try contents("safe"), "safe")
	}

	func testASiblingSharingTheContainersNameAsAPrefixIsOutside() throws {
		let sibling = root.appendingPathComponent("container-foo", isDirectory: true)
		try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
		try manager.createSymbolicLink(at: container.appendingPathComponent("Documents"), withDestinationURL: sibling)
		try assertStageRefused(["stage": ["Documents/a.json": "Fixtures/corrupt.json"]], containing: "outside the app's data container")
	}

	func testRefusesToReplaceADirectory() throws {
		try manager.createDirectory(at: container.appendingPathComponent("Documents/a.json"), withIntermediateDirectories: true)
		try assertStageRefused(["stage": ["Documents/a.json": "Fixtures/corrupt.json"]], containing: "is a directory")
	}
}
