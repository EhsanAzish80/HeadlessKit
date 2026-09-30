//
//  HeadlessRouteLintTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit
import HeadlessScenario
@testable import HeadlessSimulatorLauncher

final class HeadlessRouteLintTests: XCTestCase {

	private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessRouteLintTests-\(UUID().uuidString)")

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: scratch) // Some tests never create it.
	}

	private func write(_ text: String, to path: String) throws -> URL {
		let file = scratch.appendingPathComponent(path)
		try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
		try Data(text.utf8).write(to: file)
		return file
	}

	/// The reason `init(mapFile:)` refuses `file`, or `nil` when it loads.
	private func mapRejection(_ file: URL) -> String? {
		do {
			_ = try HeadlessRouteLint(mapFile: file)
			return nil
		} catch let error as HeadlessRouteLint.MapUnavailable {
			return error.description
		} catch {
			return "unexpected \(error)"
		}
	}

	func testATypoIsCaughtWithTheClosestRoute() throws {
		let map = try write(#"""
		{"routes": [
		  {"route": "home", "summary": "Home.", "transitions": []},
		  {"route": "settings", "summary": "Settings.", "transitions": []}
		]}
		"""#, to: "map/navigation-map.json")
		let lint = try HeadlessRouteLint(mapFile: map)
		XCTAssertEqual(lint.map.routeNames, ["home", "settings"])
		let file = try write(#"""
		{
		  "schemaVersion": 1, "name": "typo",
		  "installations": { "a": {} },
		  "steps": [ { "name": "wait for home", "wait": { "condition": "route", "arguments": { "route": "hme" } } } ],
		  "teardown": []
		}
		"""#, to: "typo.json")
		let outcomes = lint.check([file])
		guard case .checked(_, let scenario, let failures) = try XCTUnwrap(outcomes.first) else {
			return XCTFail("the scenario should load: \(outcomes)")
		}
		XCTAssertEqual(scenario.name, "typo")
		XCTAssertEqual(failures.count, 1)
		XCTAssertTrue(
			failures.first?.hasPrefix(#"steps[0] "wait for home": wait route 'hme' is not a route of this app; did you mean 'home'? (known: "#) == true,
			"\(failures)"
		)
		XCTAssertFalse(outcomes[0].passed)
	}

	func testAFileThatDoesNotLoadFails() throws {
		let lint = HeadlessRouteLint(map: NavigationMap(routes: [RouteDeclaration(route: "home", summary: "Home.")]))
		let file = try write(#"{"schemaVersion": 1, "name": "x", "installations": {"a": {}}, "stepz": []}"#, to: "bad.json")
		let outcome = try XCTUnwrap(lint.check([file]).first)
		guard case .unreadable(let failed, _) = outcome else { return XCTFail("\(outcome)") }
		XCTAssertEqual(failed, file)
		XCTAssertFalse(outcome.passed)
		XCTAssertEqual(outcome.name, "bad.json")
	}

	func testAMissingMapFailsNamingTheFile() throws {
		let missing = scratch.appendingPathComponent("no-such-map.json")
		let reason = try XCTUnwrap(mapRejection(missing), "a missing map must not load")
		XCTAssertTrue(reason.hasPrefix("cannot read the navigation map \(missing.path):"), reason)
	}

	func testAnUndecodableOrEmptyMapFailsNamingTheFile() throws {
		let undecodable = try write(#"{"routes": "#, to: "undecodable.json")
		let reason = try XCTUnwrap(mapRejection(undecodable), "an undecodable map must not load")
		XCTAssertTrue(reason.hasPrefix("cannot read the navigation map \(undecodable.path):"), reason)
		// An empty map would pass every scenario unchecked.
		let empty = try write(#"{"routes": []}"#, to: "empty.json")
		XCTAssertEqual(mapRejection(empty), "the navigation map \(empty.path) declares no routes")
	}

	/// A file that does not load and one that names an undeclared route are both rejected, and the
	/// others still run, in order.
	func testOneFailingFileDoesNotStopTheOthers() throws {
		let lint = HeadlessRouteLint(map: NavigationMap(routes: [RouteDeclaration(route: "home", summary: "Home.")]))
		func scenario(_ name: String, route: String) throws -> URL {
			try write(#"""
			{ "schemaVersion": 1, "name": "\#(name)", "installations": { "a": {} }, "steps": [ { "goto": "\#(route)" } ] }
			"""#, to: "\(name).json")
		}
		let files = [
			try scenario("first", route: "home"),
			try write(#"{"schemaVersion": 1, "name": "x", "installations": {"a": {}}, "stepz": []}"#, to: "bad.json"),
			try scenario("typo", route: "hme"),
			try scenario("last", route: "home")
		]
		let plan = HeadlessTestPlan(lint.check(files))
		XCTAssertEqual(plan.runnable.map(\.name), ["first", "last"])
		XCTAssertEqual(plan.rejected.map(\.name), ["bad.json", "typo"])
		XCTAssertEqual(plan.rejected.map(\.failures.count), [1, 1], "each rejection carries its lines")
		XCTAssertTrue(plan.rejected[1].failures[0].contains("goto route 'hme' is not a route of this app"), "\(plan.rejected[1].failures)")

		let nothingLeft = HeadlessTestPlan(lint.check([files[1], files[2]]))
		XCTAssertTrue(nothingLeft.runnable.isEmpty, "nothing to build for")
		XCTAssertEqual(nothingLeft.rejected.count, 2)
	}
}
