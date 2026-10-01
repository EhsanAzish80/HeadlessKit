//
//  HeadlessRouteLintTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessScenario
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
		XCTAssertEqual(outcome.failures.count, 1)
		XCTAssertTrue(outcome.failures[0].hasPrefix("unknown key 'stepz' (expected "), "\(outcome.failures)")
	}

	// MARK: - Beyond routes

	/// The lint's list is the response document's own keys: a key added to `Response` must be added
	/// to the lint, or a pointer to it would be refused.
	func testThePointerRootsAreTheResponseDocumentsKeys() throws {
		let response = Response(
			id: "1",
			route: "home",
			state: .object([:]),
			actions: [ActionSpec(name: "open", summary: "Open.")],
			context: .object([:]),
			result: .object([:]),
			error: HeadlessError(.unreachable, "no"),
			execution: HeadlessExecution(action: "open", origin: "home", milliseconds: 1)
		)
		guard case .object(let members) = response.document else { return XCTFail("\(response.document)") }
		XCTAssertEqual(Set(members.keys), Set(ScenarioLint.responseKeys))
		XCTAssertEqual(ScenarioLint.responseKeys.count, Set(ScenarioLint.responseKeys).count)
	}

	func testEveryPointerMustStartWithAResponseKey() {
		let scenario = Scenario(
			name: "pointers",
			installations: ["a": Installation()],
			steps: [
				Step(name: "good", expect: [
					.equals(pointer: "/state/count", value: 1), .exists(pointer: ""), .absent(pointer: "/error/code"),
					.matches(pointer: "/context/title", regex: "x"), .exists(pointer: "/execution/action"), .exists(pointer: "/state/a~1b")
				], capture: ["id": "/result/id", "all": ""]),
				Step(expect: [.exists(pointer: "/states/x"), .absent(pointer: "/results")], capture: ["id": "/stat"]),
				Step(expect: [.equals(pointer: "state", value: 1), .matches(pointer: "/state/${x}", regex: "y"), .exists(pointer: "/st~1ate")])
			],
			teardown: [
				Step(perform: Perform(action: "close"), unless: [.absent(pointer: "/errors")])
			]
		)
		let roots = "(id, ok, route, state, actions, context, result, error, execution)"
		XCTAssertEqual(HeadlessRouteLint(map: .empty).failures(in: scenario), [
			"steps[1]: expect exists: pointer '/states/x' starts with 'states', which is not a key of the response \(roots)",
			"steps[1]: expect absent: pointer '/results' starts with 'results', which is not a key of the response \(roots)",
			"steps[1]: capture 'id': pointer '/stat' starts with 'stat', which is not a key of the response \(roots)",
			"steps[2]: expect equals: 'state' is not a JSON pointer (it must be empty or start with /)",
			"steps[2]: expect matches: pointer '/state/${x}' contains '${': pointers are never substituted",
			"steps[2]: expect exists: pointer '/st~1ate' starts with 'st/ate', which is not a key of the response \(roots)",
			"teardown[0]: unless absent: pointer '/errors' starts with 'errors', which is not a key of the response \(roots)"
		])
	}

	/// RFC 6901 allows `~` only as `~0` or `~1`: any other `~` addresses nothing, so `absent` would
	/// always hold. `Scenario.load` accepts such a pointer; the lint refuses it.
	func testATildeMustBeAnEscape() {
		let scenario = Scenario(
			name: "tildes",
			installations: ["a": Installation()],
			steps: [
				Step(expect: [.exists(pointer: "/state/a~0b~1c"), .absent(pointer: "/state/~01"), .exists(pointer: "/state/a~2b")], capture: ["end": "/state/x~"])
			]
		)
		XCTAssertEqual(HeadlessRouteLint(map: .empty).failures(in: scenario), [
			"steps[0]: expect exists: pointer '/state/a~2b' has a '~' that is not '~0' or '~1'",
			"steps[0]: capture 'end': pointer '/state/x~' has a '~' that is not '~0' or '~1'"
		])
	}

	func testEveryPlaceholderMustBeCapturedByAnEarlierStep() {
		let scenario = Scenario(
			name: "captures",
			installations: ["a": Installation()],
			steps: [
				Step(name: "too early", perform: Perform(action: "open", arguments: ["ids": .array([.object(["id": "${model}"])])])),
				Step(name: "same step", expect: [.matches(pointer: "/state/id", regex: "^${model}$")], capture: ["model": "/state/id"]),
				Step(goto: "${model}", expect: [.equals(pointer: "/state/id", value: "${model}")]),
				Step(wait: Wait(condition: "${env:CONDITION}", arguments: ["route": "${env:ROUTE}"]))
			],
			teardown: [
				Step(perform: Perform(action: "delete", arguments: ["id": "${model}"]), unless: [.notRoute("${other}")]),
				Step(perform: Perform(action: "${finding}"))
			]
		)
		XCTAssertEqual(HeadlessRouteLint(map: .empty).failures(in: scenario), [
			#"steps[0] "too early": '${model}' is never captured before this step"#,
			#"steps[1] "same step": '${model}' is never captured before this step"#,
			"teardown[0]: '${other}' is never captured before this step",
			"teardown[1]: '${finding}' is never captured before this step"
		], "a use after the capturing step, teardown's included, and ${env:…} pass")
	}

	func testASchemaErrorIsOneReadableLine() throws {
		let lint = HeadlessRouteLint(map: .empty)
		func failure(_ json: String) throws -> String {
			let outcome = try XCTUnwrap(lint.check([try write(json, to: "\(UUID().uuidString).json")]).first)
			guard case .unreadable = outcome else { XCTFail("\(outcome)"); return "" }
			XCTAssertEqual(outcome.failures.count, 1)
			return outcome.failures[0]
		}
		let misspelt = try failure(#"{"schemaVersion": 1, "name": "x", "installations": {"a": {}}, "steps": [{"perfrom": {"action": "open"}}]}"#)
		XCTAssertTrue(misspelt.hasPrefix("steps[0]: unknown key 'perfrom' (expected "), misspelt)
		XCTAssertFalse(misspelt.contains("DecodingError"), misspelt)
		XCTAssertEqual(
			try failure(#"{"schemaVersion": 1, "name": "x", "installations": {"a": {}}, "steps": [{"perform": {"action": "open", "args": {}}}]}"#),
			"steps[0].perform: unknown key 'args' (expected action, arguments)"
		)
		XCTAssertEqual(try failure(#"{"schemaVersion": 1, "installations": {"a": {}}, "steps": []}"#), "missing 'name'")
		XCTAssertEqual(
			try failure(#"{"schemaVersion": 1, "name": "x", "installations": {"a": {}}, "steps": [{"goto": 3}]}"#),
			"steps[0].goto: expected a string"
		)
		let invalid = try failure("{ not json")
		XCTAssertTrue(invalid.hasPrefix("invalid JSON: "), invalid)
		XCTAssertFalse(invalid.contains("DecodingError"), invalid)
		// What only `validate()` rejects keeps its own message.
		XCTAssertEqual(
			try failure(#"{"schemaVersion": 1, "name": "x", "installations": {"a": {}}, "steps": [{"capture": {"id": "state/id"}}]}"#),
			"'x' steps[0]: capture 'id' is not a JSON pointer: state/id"
		)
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
