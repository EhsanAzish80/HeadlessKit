//
//  BlindAdoptionFixTests.swift
//  HeadlessKitTests
//
//  What four blind adoptions and their drift audits found (aiarcheology#1025): each test fails
//  without its fix.
//

import Foundation
import XCTest
@testable import HeadlessKit
@testable import HeadlessScenario

/// A driver that says how its launch went, as the tool's does.
private final class TimedDriver: HeadlessDriving, HeadlessLaunchTimed, @unchecked Sendable {
	// @unchecked: `base` is only ever called, and the rest is immutable.
	let base: any HeadlessDriving
	let launchPhases = [LaunchReport.Phase(name: "boot", seconds: 2), LaunchReport.Phase(name: "connect", seconds: 0.5)]
	let launchRetries = 1

	init(base: any HeadlessDriving) {
		self.base = base
	}

	func send(_ command: Command) async throws -> Response { try await base.send(command) }
	func declaredRoutes() async -> [Route]? { await base.declaredRoutes() }
}

@MainActor
private final class TimedLauncher: InstallationLauncher {
	let base = FakeLauncher()

	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving {
		TimedDriver(base: try await base.launch(installation: installation, options: options, relaunch: relaunch))
	}

	func terminate(installation: String) async throws {
		try await base.terminate(installation: installation)
	}
}

@MainActor
final class BlindAdoptionFixTests: XCTestCase {

	private func scenario(_ steps: String, launch: String = "{}") throws -> Scenario {
		let json = #"{ "schemaVersion": 1, "name": "s", "installations": { "a": { "launch": \#(launch) } }, "steps": \#(steps) }"#
		return try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(json.utf8))
	}

	private func run(_ steps: String, launch: String = "{}", launcher: any InstallationLauncher = FakeLauncher()) async throws -> ScenarioReport {
		await ScenarioRunner(launcher: launcher, environment: [:]).run(try scenario(steps, launch: launch))
	}

	// MARK: - Item 3: a difference nobody can see

	/// The app's `9:30 AM` has a narrow no-break space (U+202F) where the scenario wrote a space:
	/// printed raw, expected and got read the same.
	func testAnEqualsFailureShowsADifferenceThatIsInvisible() async throws {
		let report = try await run(
			#"[ { "expect": [ { "equals": { "pointer": "/context/time", "value": "9:30 AM" } } ] } ]"#,
			launch: #"{ "context": { "time": "9:30 AM" } }"#
		)
		XCTAssertEqual(report.failures, [#"steps[0]: /context/time: expected "9:30 AM", got "9:30\u{202F}AM""#])
	}

	func testEveryExpectedAndGotPairShowsWhatCannotBeSeen() async throws {
		let sent = try await run(#"""
			[ { "expect": [
				{ "equals": { "pointer": "/context/time", "value": "a b" } },
				{ "matches": { "pointer": "/context/time", "regex": "^x​$" } },
				{ "absent": "/context/time" } ] } ]
			"""#, launch: #"{ "context": { "time": "a b‎" } }"#)
		XCTAssertEqual(sent.failures, [
			#"steps[0]: /context/time: expected "a\u{A0}b", got "a\u{2009}b\u{200E}""#,
			#"steps[0]: /context/time: "a\u{2009}b\u{200E}" does not match /^x\u{200B}$/"#,
			#"steps[0]: /context/time: expected nothing, found "a\u{2009}b\u{200E}""#
		])
	}

	func testVisibleTextLeavesWhatCanBeSeenAlone() {
		XCTAssertEqual(ScenarioText.visible(json: "plain text, with spaces"), "plain text, with spaces")
		XCTAssertEqual(ScenarioText.visible(json: "žluťoučký 日本 👍🏽"), "žluťoučký 日本 👍🏽", "letters and emoji are visible")
		XCTAssertEqual(ScenarioText.visible(json: "a\u{2028}b\u{FEFF}c\u{0085}"), #"a\u{2028}b\u{FEFF}c\u{85}"#)
		XCTAssertEqual(ScenarioText.visible(json: #""tab\tstays \\ too""#), #""tab\tstays \\ too""#, "ASCII is JSON's to escape, and it has")
	}

	/// A string that is not JSON has its backslashes and ASCII controls escaped too, so what it
	/// prints as can be only one string: U+00A0 and the six characters `\u{A0}` read differently.
	func testARawStringIsEscapedWithoutCollisions() async throws {
		XCTAssertEqual(ScenarioText.visible(raw: "ho\u{A0}me"), #"ho\u{A0}me"#)
		XCTAssertEqual(ScenarioText.visible(raw: #"ho\u{A0}me"#), #"ho\\u{A0}me"#, "the literal characters, their backslash doubled")
		XCTAssertNotEqual(ScenarioText.visible(raw: "ho\u{A0}me"), ScenarioText.visible(raw: #"ho\u{A0}me"#))
		XCTAssertEqual(ScenarioText.visible(raw: "a\tb\u{7F}c\nd"), #"a\u{9}b\u{7F}c\u{A}d"#, "ASCII controls, which nothing escaped before")
		XCTAssertEqual(ScenarioText.visible(raw: "settings.account"), "settings.account")
		// The same value as JSON keeps JSON's escaping and gains none.
		XCTAssertEqual(ScenarioText.visible(json: JSONValue.string(#"a\b"#).jsonString), #""a\\b""#)

		// Through the runner: routes and a pattern are raw, the matched text is JSON.
		let launcher = FakeLauncher()
		launcher.undeclaredInstallations = ["a"]
		let report = try await run(#"""
			[ { "expect": [ { "route": "ho\\u{A0}me" }, { "notRoute": "home" },
			                { "matches": { "pointer": "/route", "regex": "^\\d+\u00a0$" } } ] } ]
			"""#, launcher: launcher)
		XCTAssertEqual(report.failures, [
			#"steps[0]: expected route 'ho\\u{A0}me', got 'home'"#,
			"steps[0]: expected a route other than 'home'",
			#"steps[0]: /route: "home" does not match /^\\d+\u{A0}$/"#
		])
	}

	// MARK: - Item 6: timings

	func testStepsAndLaunchesAreTimed() async throws {
		let launcher = TimedLauncher()
		let report = try await run(#"[ { "perform": { "action": "increment-slowly" } }, { "relaunch": true } ]"#, launcher: launcher)
		XCTAssertTrue(report.passed, report.failures.joined(separator: "\n"))
		XCTAssertGreaterThanOrEqual(try XCTUnwrap(report.steps[0].durationSeconds), 0.05, "the handler sleeps 60 ms")
		XCTAssertLessThanOrEqual(try XCTUnwrap(report.steps[0].durationSeconds), report.durationSeconds)
		let launches = try XCTUnwrap(report.launches)
		XCTAssertEqual(launches.map(\.installation), ["a", "a"])
		XCTAssertEqual(launches.map(\.relaunch), [false, true])
		XCTAssertEqual(launches.map(\.retries), [1, 1])
		XCTAssertEqual(launches[0].phases, [LaunchReport.Phase(name: "boot", seconds: 2), LaunchReport.Phase(name: "connect", seconds: 0.5)])
		XCTAssertTrue(launches.allSatisfy { $0.seconds >= 0 })

		// A launcher whose driver reports nothing is timed as a whole.
		let plain = try await run(#"[ { "expect": [ { "route": "home" } ] } ]"#)
		XCTAssertEqual(plain.launches?.map(\.phases), [[]])
		XCTAssertEqual(plain.launches?.map(\.retries), [0])
	}

	/// Additive: a report written before timings decodes, and one with them round-trips.
	func testTimingsAreOptionalInAReport() throws {
		let old = #"""
			{ "scenario": "s", "steps": [ { "phase": "steps", "index": 0, "command": "state", "failures": [] } ],
			  "teardown": [], "completedAllSteps": true, "durationSeconds": 1 }
			"""#
		let decoded = try HeadlessCoding.makeDecoder().decode(ScenarioReport.self, from: Data(old.utf8))
		XCTAssertNil(decoded.launches)
		XCTAssertNil(decoded.steps[0].durationSeconds)
		XCTAssertNil(decoded.steps[0].rejectedBy)
		XCTAssertEqual(decoded, ScenarioReport(
			scenario: "s", setupFailure: nil,
			steps: [StepReport(phase: "steps", index: 0, name: nil, installation: nil, command: "state", route: nil, failures: [])],
			teardown: [], completedAllSteps: true, durationSeconds: 1
		), "the earlier initializers make the same report")
		XCTAssertFalse(String(decoding: try HeadlessCoding.makeEncoder().encode(decoded), as: UTF8.self).contains("launches"), "absent stays absent")

		let timed = ScenarioReport(
			scenario: "s", setupFailure: nil,
			steps: [StepReport(
				phase: "steps", index: 0, name: nil, installation: "a", command: "perform", route: "home", failures: [],
				rejectedBy: "allowed", durationSeconds: 0.25
			)],
			teardown: [], completedAllSteps: true, durationSeconds: 1,
			launches: [LaunchReport(installation: "a", relaunch: false, seconds: 3, phases: [LaunchReport.Phase(name: "boot", seconds: 2)], retries: 1)]
		)
		let data = try HeadlessCoding.makeEncoder().encode(timed)
		XCTAssertEqual(try HeadlessCoding.makeDecoder().decode(ScenarioReport.self, from: data), timed)
	}

	// MARK: - Item 7: a wait that times out

	func testATimedOutWaitSaysWhereTheAppWas() async throws {
		let report = try await run(
			#"[ { "perform": { "action": "increment" } }, { "wait": { "condition": "count-at-least", "arguments": { "value": 5 }, "timeout": 0.05 } } ]"#
		)
		XCTAssertEqual(report.failures.count, 2, report.failures.joined(separator: "\n"))
		XCTAssertTrue(report.failures[0].hasPrefix("steps[1]: the app answered with an error: timeout: Condition 'count-at-least' did not hold within"), report.failures[0])
		XCTAssertEqual(report.failures[1], #"steps[1]: when the wait timed out the app was on 'home'; state: {"count":1}"#)

		// A timeout the step expects is not a failure, and says nothing more.
		let expected = try await run(
			#"[ { "wait": { "condition": "count-at-least", "arguments": { "value": 5 }, "timeout": 0.05 }, "expect": [ { "error": "timeout" } ] } ]"#
		)
		XCTAssertTrue(expected.passed, expected.failures.joined(separator: "\n"))
	}

	func testALongStateIsCutInAFailuresText() throws {
		let long = Response(id: "1", route: "home", state: ["text": .string(String(repeating: "x", count: 5_000))], actions: [], context: [:])
		let text = ScenarioText.whereabouts(in: long, keptInReport: true)
		XCTAssertTrue(text.hasPrefix(#"on 'home'; state: {"text":"xxx"#), text)
		XCTAssertTrue(text.hasSuffix("… (cut; the report has it whole)"), String(text.suffix(60)))
		XCTAssertLessThan(text.count, 1_100)
		// An answer no report holds promises no report: the driver's read after a timeout.
		let unkept = ScenarioText.whereabouts(in: long, keptInReport: false)
		XCTAssertTrue(unkept.hasSuffix("xxx… (cut)"), String(unkept.suffix(40)))
		XCTAssertFalse(unkept.contains("report"), String(unkept.suffix(40)))
		XCTAssertEqual(ScenarioText.whereabouts(in: Response(id: "1", route: "a\\b", state: [:], actions: [], context: [:]), keptInReport: false), #"on 'a\\b'; state: {}"#)
	}

	// MARK: - Item 9: a step that asserts nothing

	func testLintWarnsOnStepsThatAssertNothing() throws {
		func warnings(_ steps: String, teardown: String = "[]") throws -> [String] {
			let json = #"{ "schemaVersion": 1, "name": "s", "installations": { "a": {} }, "steps": \#(steps), "teardown": \#(teardown) }"#
			let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(json.utf8))
			let document = try HeadlessCoding.makeDecoder().decode(JSONValue.self, from: Data(json.utf8))
			XCTAssertEqual(ScenarioLint.failures(in: scenario, map: .empty), [], "a warning is never a failure")
			return ScenarioLint.warnings(in: scenario, document: document)
		}
		XCTAssertEqual(try warnings(#"[ { "name": "add", "perform": { "action": "increment" }, "expect": [] }, { "expect": [ { "route": "home" } ] } ]"#), [
			#"steps[0] "add": expect is empty, so the step asserts nothing: say what must hold, or leave expect out"#
		])
		XCTAssertEqual(try warnings(#"[ {}, { "goto": "drawer" } ]"#), [
			"steps[0]: the step has no command, no expect and no capture: it does nothing"
		])
		XCTAssertEqual(try warnings(#"[ { "expect": [ { "route": "home" } ] }, { "perform": { "action": "increment" } } ]"#), [
			"steps[1]: the scenario ends on a step that nothing checks: add an expect, or a step that reads what it did"
		])
		// Steps that move the app along, a wait, a capture, and a cleanup assert enough or need not.
		XCTAssertEqual(try warnings(#"""
			[ { "perform": { "action": "increment" } }, { "goto": "drawer" }, { "capture": { "c": "/state/count" } },
			  { "perform": { "action": "close" } }, { "wait": { "condition": "route", "arguments": { "route": "home" } } } ]
			"""#, teardown: #"[ { "perform": { "action": "increment" } } ]"#), [])
		XCTAssertEqual(try warnings("[]", teardown: #"[ { "perform": { "action": "increment" }, "expect": [] } ]"#), [
			"teardown[0]: expect is empty, so the step asserts nothing: say what must hold, or leave expect out"
		])
	}

	// MARK: - Item 10: maxLength

	func testMaxLengthIsCheckedDeclaredAndSent() throws {
		let note = ParameterSpec("note", .string, maxLength: 5)
		XCTAssertEqual(note.maxLength, 5)
		XCTAssertNil(note.minLength)
		XCTAssertNil(Arguments.problem(with: "12345", for: note))
		XCTAssertNil(Arguments.problem(with: "", for: note))
		XCTAssertEqual(Arguments.problem(with: "123456", for: note), "'note' must be at most 5 characters long, got 6")
		XCTAssertEqual(Arguments.problem(with: "👍🏽👍🏽", for: ParameterSpec("c", .string, maxLength: 1)), "'c' must be at most 1 character long, got 2", "characters, as minLength counts")
		XCTAssertEqual(Arguments.problem(with: 7, for: note), "'note' must be string, got 7", "the type first")
		XCTAssertThrowsError(try Arguments.validated(["note": "too long"], against: [note], subject: "'add'")) { error in
			XCTAssertEqual(error as? HeadlessError, HeadlessError(.invalidArgument, "'add': 'note' must be at most 5 characters long, got 8"))
		}

		let both = ParameterSpec("code", .string, minLength: 2, maxLength: 4)
		XCTAssertEqual(Arguments.problem(with: "a", for: both), "'code' must be at least 2 characters long, got 1: 'a'")
		XCTAssertEqual(Arguments.problem(with: "abcde", for: both), "'code' must be at most 4 characters long, got 5")
		XCTAssertEqual(both.optional.maxLength, 4)
		XCTAssertEqual(Arguments.refusingCheck(["code": "abcde"], against: [both]), .maxLength)

		let encoder = HeadlessCoding.makeEncoder()
		let wire = String(decoding: try encoder.encode(both), as: UTF8.self)
		XCTAssertEqual(wire, #"{"maxLength":4,"minLength":2,"name":"code","required":true,"summary":"","type":"string"}"#)
		XCTAssertEqual(try HeadlessCoding.makeDecoder().decode(ParameterSpec.self, from: Data(wire.utf8)), both)
		XCTAssertFalse(String(decoding: try encoder.encode(ParameterSpec("n", .string)), as: UTF8.self).contains("maxLength"), "absent when not set")
		let garbled = try HeadlessCoding.makeDecoder().decode(
			ParameterSpec.self, from: Data(#"{"name":"n","type":"string","required":true,"summary":"","maxLength":"five"}"#.utf8)
		)
		XCTAssertEqual(garbled, ParameterSpec("n", .string), "on the wire an unreadable constraint is dropped")

		XCTAssertEqual(ParameterSpec("n", .integer, maxLength: 3).problems, ["maxLength applies only to a string parameter, not integer"])
		XCTAssertEqual(ParameterSpec("s", .string, maxLength: -1).problems, ["maxLength -1 is negative"])
		XCTAssertEqual(ParameterSpec("s", .string, minLength: 5, maxLength: 3).problems, ["minLength 5 is greater than maxLength 3"])
		XCTAssertEqual(ParameterSpec("s", .string, minLength: 3, maxLength: 3).problems, [])
		XCTAssertEqual(ParameterSpec("s", .string, maxLength: 0).problems, [])
	}

	/// A map file's catalog reads `maxLength` strictly, and the lint refuses a literal over it.
	func testAMapFileAndTheLintReadMaxLength() throws {
		let map = NavigationMap(routes: [
			RouteDeclaration(route: "list", summary: "", actions: [
				ActionSpec("add", summary: "", parameters: [ParameterSpec("note", .string, maxLength: 3)], outcomes: [.stays])
			])
		])
		let file = try HeadlessCoding.makeEncoder().encode(map)
		XCTAssertEqual(try HeadlessCoding.makeDecoder().decode(NavigationMap.self, from: file), map, "the map file keeps the constraint")
		let unreadable = String(decoding: file, as: UTF8.self).replacingOccurrences(of: #""maxLength":3"#, with: #""maxLength":"three""#)
		XCTAssertThrowsError(try HeadlessCoding.makeDecoder().decode(NavigationMap.self, from: Data(unreadable.utf8)), "a map must read whole") { error in
			XCTAssertTrue(ScenarioLint.message(for: error).hasSuffix("'maxLength' could not be read"), ScenarioLint.message(for: error))
		}
		let long = try scenario(#"[ { "perform": { "action": "add", "arguments": { "note": "abcd" } }, "expect": [ { "route": "list" } ] } ]"#)
		XCTAssertEqual(ScenarioLint.failures(in: long, map: map), ["steps[0]: 'add': 'note' must be at most 3 characters long, got 4"])
		let fits = try scenario(#"[ { "perform": { "action": "add", "arguments": { "note": "abc" } }, "expect": [ { "route": "list" } ] } ]"#)
		XCTAssertEqual(ScenarioLint.failures(in: fits, map: map), [])
	}

	// MARK: - Item 12: a refinement keeps the catalog's words

	func testANarrowedActionKeepsTheCatalogsConditions() throws {
		let map = NavigationMap(routes: [
			RouteDeclaration(route: "syncUp", summary: "", actions: [
				ActionSpec("start", summary: "", outcomes: [
					.route("record", when: "Speech is authorized."),
					.route("restricted", when: "Speech is restricted."),
					.stays(when: "The request is pending.")
				])
			]),
			RouteDeclaration(route: "record", summary: "", actions: []),
			RouteDeclaration(route: "restricted", summary: "", actions: [])
		])
		func outcomes(_ narrowedTo: [ActionOutcome]) throws -> [ActionOutcome] {
			try XCTUnwrap(map.resolve(HeadlessAction("start", narrowedTo: narrowedTo) { _ in nil }, on: "syncUp").get().outcomes)
		}
		XCTAssertEqual(try outcomes([.route("record")]), [.route("record", when: "Speech is authorized.")])
		XCTAssertEqual(try outcomes([.stays, .route("restricted")]), [.stays(when: "The request is pending."), .route("restricted", when: "Speech is restricted.")])
		XCTAssertEqual(try outcomes([.route("record", when: "Authorized just now.")]), [.route("record", when: "Authorized just now.")], "its own words win")
		// The same target spelt the other way keeps its spelling and takes the words.
		XCTAssertEqual(try outcomes([.route("syncUp")]), [.route("syncUp", when: "The request is pending.")])
	}

	func testANarrowedResponseListsTheCatalogsCondition() async throws {
		let map = NavigationMap(routes: [
			RouteDeclaration(route: "home", summary: "", actions: [
				ActionSpec("open", summary: "", outcomes: [.route("drawer", when: "The drawer has items."), .stays(when: "It is empty.")])
			]),
			RouteDeclaration(route: "drawer", summary: "", actions: [])
		])
		let app = MoveApp(route: "home", map: map)
		app.screens["home"] = [HeadlessAction("open", narrowedTo: [.route("drawer")], handler: app.handler("open"))]
		let response = await app.send(.state)
		XCTAssertEqual(response.document.value(at: "/actions/0/outcomes"), [["to": "drawer", "condition": "The drawer has items."]])
	}
}
