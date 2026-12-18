//
//  ActionLintTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessScenario

/// The semantic lint a catalog makes possible (docs/moves.md, "Semantic lint"): every rule, and
/// the cases where soundness forbids a failure.
final class ActionLintTests: XCTestCase {

	/// A SyncUps-like app. Map order: list, detail, form, record, alert, end, denied. `record` raises
	/// `alert` on its own; `rename` is declared twice with different parameters.
	static let map = NavigationMap(routes: [
		RouteDeclaration(route: "list", summary: "Meetings.", actions: [
			ActionSpec("open", summary: "", outcomes: [.route("detail")]),
			ActionSpec("add", summary: "", parameters: [ParameterSpec("title", .string)], outcomes: [.route("form")]),
			ActionSpec("rename", summary: "", parameters: [ParameterSpec("name", .string)])
		]),
		RouteDeclaration(route: "detail", summary: "One meeting.", actions: [
			ActionSpec("start", summary: "", outcomes: [.route("record"), .route("denied")]),
			ActionSpec("edit", summary: "", outcomes: [.route("form")]),
			ActionSpec("back", summary: "", outcomes: [.route("list")]),
			ActionSpec("rename", summary: "", parameters: [
				ParameterSpec("title", .string),
				ParameterSpec("minutes", .integer, required: false)
			])
		]),
		RouteDeclaration(route: "form", summary: "Edit.", actions: [
			ActionSpec("setTitle", summary: "", parameters: [ParameterSpec("title", .string)]),
			ActionSpec("setMinutes", summary: "", parameters: [ParameterSpec("minutes", .integer, minimum: 5, maximum: 30)]),
			ActionSpec("save", summary: "", outcomes: [.route("detail")])
		]),
		RouteDeclaration(route: "record", summary: "Recording.", actions: [
			ActionSpec("next", summary: "", outcomes: [.stays, .route("end")])
		], appMoves: [.route("alert", when: "When the clock runs out.")]),
		RouteDeclaration(route: "alert", summary: "An alert.", actions: [
			ActionSpec("dismiss", summary: "", outcomes: [.route("record")])
		]),
		RouteDeclaration(route: "end", summary: "The end.", actions: []),
		RouteDeclaration(route: "denied", summary: "No microphone.", actions: [
			ActionSpec("ok", summary: "", outcomes: [.route("detail")])
		])
	])

	private func failures(
		_ steps: String,
		teardown: String = "[]",
		installations: String = #"{ "a": {} }"#,
		map: NavigationMap = ActionLintTests.map,
		file: StaticString = #filePath,
		line: UInt = #line
	) throws -> [String] {
		let json = #"{ "schemaVersion": 1, "name": "s", "installations": \#(installations), "steps": \#(steps), "teardown": \#(teardown) }"#
		let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(json.utf8))
		try scenario.validate()
		XCTAssertEqual(map.problems, [], "the test map must be valid", file: file, line: line)
		return HeadlessRouteLint(map: map).failures(in: scenario)
	}

	// MARK: - Catalog-wide

	func testAnActionNoRouteDeclaresFailsInStepsAndTeardown() throws {
		XCTAssertEqual(try failures(
			#"[ { "perform": { "action": "frobnicate" } } ]"#,
			teardown: #"[ { "perform": { "action": "frobnicate" }, "unless": [ { "route": "list" } ], "bestEffort": true } ]"#
		), [
			"steps[0]: unknown action 'frobnicate' (no route declares it)",
			"teardown[0]: unknown action 'frobnicate' (no route declares it)"
		])
	}

	func testArgumentsNoEntryAcceptsFailInTheValidatorsWords() throws {
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "setTitle", "arguments": { "tilte": "x" } } } ]"#),
			["steps[0]: 'setTitle' does not take tilte (parameters: title)"])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "setTitle" } } ]"#),
			["steps[0]: 'setTitle' requires 'title'"])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "setMinutes", "arguments": { "minutes": 31 } } } ]"#),
			["steps[0]: 'setMinutes': 'minutes' must be 5 to 30, got 31"])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "setMinutes", "arguments": { "minutes": "5" } } } ]"#),
			[#"steps[0]: 'setMinutes': 'minutes' must be integer, got a string"#])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "setMinutes", "arguments": { "minutes": 30 } } } ]"#), [])
	}

	/// `rename` on `list` takes `name`; on `detail`, `title` and `minutes`. The message is the entry
	/// that comes closest: one unknown name against two.
	func testEntriesThatDisagreeReportTheClosest() throws {
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "rename", "arguments": { "title": "x", "minuts": 3 } } } ]"#),
			["steps[0]: 'rename' does not take minuts (parameters: title, minutes)"])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "rename", "arguments": { "title": "x" } } } ]"#), [],
			"accepted by one entry: never a failure")
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "rename", "arguments": { "name": "x" } } } ]"#), [])
	}

	/// A scenario may test a refusal on purpose.
	func testAStepThatExpectsAnErrorIsNotChecked() throws {
		XCTAssertEqual(try failures(#"""
		[ { "perform": { "action": "frobnicate" }, "expect": [ { "error": "unknownAction" } ] },
		  { "perform": { "action": "setMinutes", "arguments": { "minutes": 31 } }, "expect": [ { "error": "invalidArgument" } ] },
		  { "goto": "list", "expect": [ { "route": "list" } ] },
		  { "perform": { "action": "next" }, "expect": [ { "error": "unknownAction" } ] } ]
		"""#), [])
	}

	/// Filled in at run time: a placeholder name is not checked, a placeholder value is present but
	/// not judged, and an undeclared name is unknown whatever its value.
	func testPlaceholdersAreNeverJudged() throws {
		let capture = #"{ "capture": { "t": "/state/title", "m": "/state/minutes", "a": "/state/action" } }"#
		XCTAssertEqual(try failures(#"""
		[ \#(capture),
		  { "perform": { "action": "${a}", "arguments": { "anything": 1 } } },
		  { "perform": { "action": "set${a}" } },
		  { "perform": { "action": "setTitle", "arguments": { "title": "${t}" } } },
		  { "perform": { "action": "setMinutes", "arguments": { "minutes": "${m}" } } },
		  { "perform": { "action": "setMinutes", "arguments": { "minutes": "x${m}" } } } ]
		"""#), [], "a required ${value} is never missing, and never type-checked")
		XCTAssertEqual(try failures(#"[ \#(capture), { "perform": { "action": "setTitle", "arguments": { "tilte": "${t}" } } } ]"#),
			["steps[1]: 'setTitle' does not take tilte (parameters: title)"])
	}

	func testWithoutACatalogNoActionIsChecked() throws {
		let withoutCatalog = NavigationMap(routes: [RouteDeclaration(route: "list", summary: "")])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "frobnicate" }, "expect": [ { "route": "list" } ] } ]"#, map: withoutCatalog), [])
	}

	// MARK: - Start-dependent

	func testAnActionDeclaredOnlyWhereTheStepCannotStartFails() throws {
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "list" } ] }, { "perform": { "action": "next" } } ]"#),
			["steps[1]: 'next' is declared on record, but this step can only start on list"])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "next" } } ]"#), [], "at the start the app can be anywhere")
	}

	/// The catalog-wide check passes (`detail` takes `title`); from `list` only `name` is accepted.
	func testArgumentsNoEntryOnTheStartsAcceptsFail() throws {
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "list" } ] }, { "perform": { "action": "rename", "arguments": { "title": "x" } } } ]"#),
			["steps[1]: 'rename' does not take title (parameters: name) (on every route this step can start on: list)"])
	}

	func testAPerformsExpectedRouteMustBeALanding() throws {
		let start = #"{ "expect": [ { "route": "detail" } ] }"#
		XCTAssertEqual(try failures(#"[ \#(start), { "perform": { "action": "start" }, "expect": [ { "route": "end" } ] } ]"#),
			["steps[1]: expect route 'end' cannot hold: 'start' lands on record, alert, denied from detail"])
		for landing in ["record", "denied", "alert"] {
			XCTAssertEqual(try failures(#"[ \#(start), { "perform": { "action": "start" }, "expect": [ { "route": "\#(landing)" } ] } ]"#), [],
				"\(landing): declared, or one hop of the app's own moves")
		}
		// From every route, `open` still lands only on `detail`.
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "open" }, "expect": [ { "route": "list" } ] } ]"#),
			["steps[0]: expect route 'list' cannot hold: 'open' lands on detail from list, detail, form, record, alert, end, denied"])
		// `next` stays: its origin is a landing.
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "record" } ] }, { "perform": { "action": "next" }, "expect": [ { "route": "record" } ] } ]"#), [])
	}

	func testAGotoMustBeReachableAndItsExpectationALanding() throws {
		let list = #"{ "expect": [ { "route": "list" } ] }"#
		XCTAssertEqual(try failures(#"[ \#(list), { "goto": "end" } ]"#),
			["steps[1]: goto 'end' cannot be reached: no action on list leads there"])
		XCTAssertEqual(try failures(#"[ \#(list), { "goto": "detail", "expect": [ { "route": "form" } ] } ]"#),
			["steps[1]: expect route 'form' cannot hold after goto 'detail': it lands on detail"])
		XCTAssertEqual(try failures(#"[ \#(list), { "goto": "detail", "expect": [ { "route": "detail" } ] } ]"#), [])
		XCTAssertEqual(try failures(#"[ \#(list), { "goto": "list", "expect": [ { "route": "list" } ] } ]"#), [],
			"already there: goto succeeds without an action")
	}

	/// `rename` takes `name` on `list` and `title` on `detail`, and stays where it is: with `name`
	/// only the `list` entry runs, so the step cannot end on `detail` although `detail` declares
	/// a `rename` too.
	func testAPerformLandsOnlyThroughEntriesThatAcceptItsArguments() throws {
		let rename = #""perform": { "action": "rename", "arguments": { "name": "x" } }"#
		XCTAssertEqual(try failures(#"[ { \#(rename), "expect": [ { "route": "detail" } ] } ]"#),
			["steps[0]: expect route 'detail' cannot hold: 'rename' lands on list from list, detail, form, record, alert, end, denied"])
		XCTAssertEqual(try failures(#"[ { \#(rename), "expect": [ { "route": "list" } ] } ]"#), [])
		// A value filled in at run time is present and unjudged; the name still chooses the entry.
		let symbolic = #"{ "capture": { "n": "/state/name" } }, { "perform": { "action": "rename", "arguments": { "name": "${n}" } }"#
		XCTAssertEqual(try failures(#"[ \#(symbolic), "expect": [ { "route": "detail" } ] } ]"#),
			["steps[1]: expect route 'detail' cannot hold: 'rename' lands on list from list, detail, form, record, alert, end, denied"])
		XCTAssertEqual(try failures(#"[ \#(symbolic), "expect": [ { "route": "list" } ] } ]"#), [])
	}

	/// The same for the steps after it: `rename` with `name` leaves the app on `list`, where `back`
	/// is not declared. With `title` it ran on `detail`, where it is.
	func testTheNextStepStartsOnlyWhereAnAcceptingEntryLands() throws {
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "rename", "arguments": { "name": "x" } } }, { "perform": { "action": "back" } } ]"#),
			["steps[1]: 'back' is declared on detail, but this step can only start on list"])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "rename", "arguments": { "title": "x" } } }, { "perform": { "action": "back" } } ]"#), [])
	}

	/// `goto` runs an action with no arguments: from `list` only `add` leads to `form`, and it
	/// requires `title`, so the session refuses ("'add' needs arguments; use perform"). From
	/// `detail`, `edit` needs none.
	func testAGotoIsNotReachableThroughAnActionThatRequiresArguments() throws {
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "list" } ] }, { "goto": "form" } ]"#),
			["steps[1]: goto 'form' cannot be reached: every action on list that leads there needs arguments; use perform"])
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "detail" } ] }, { "goto": "form" } ]"#), [])
		XCTAssertEqual(try failures(#"[ { "goto": "form" } ]"#), [], "one start that can reach it is enough")
	}

	/// Where the catalog cannot know what the session will see, the step is not failed. An entry
	/// with several targets may be narrowed live to the one asked for (`narrowedTo:`), and of two
	/// entries that both lead there the screen may offer only one: `goto` takes either.
	func testAGotoTheSessionMayStillTakeIsNotFailed() throws {
		// `start` on `detail` lands on `record` or `denied`.
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "detail" } ] }, { "goto": "record" } ]"#), [])
		let twoWays = NavigationMap(routes: [
			RouteDeclaration(route: "home", summary: "", actions: [
				ActionSpec("open", summary: "", outcomes: [.route("drawer")]),
				ActionSpec("swipe", summary: "", outcomes: [.route("drawer")])
			]),
			RouteDeclaration(route: "drawer", summary: "", actions: [])
		])
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "home" } ] }, { "goto": "drawer" } ]"#, map: twoWays), [])
	}

	/// What the step above passes with, it is warned of: only `start` leads from `detail` to
	/// `record`, and it can also land on `denied`, so the run refuses the `goto` unless the screen
	/// narrows `start`. One start with a single-target way there, and no warning.
	func testAGotoOnlyAnActionWithSeveralTargetsCanTakeIsWarnedOf() throws {
		func warnings(_ steps: String, map: NavigationMap = ActionLintTests.map) throws -> [String] {
			let json = #"{ "schemaVersion": 1, "name": "s", "installations": { "a": {} }, "steps": \#(steps) }"#
			let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(json.utf8))
			XCTAssertEqual(HeadlessRouteLint(map: map).failures(in: scenario), [], "a warning is never a failure")
			return ScenarioLint.warnings(in: scenario, map: map)
		}
		let detail = #"{ "expect": [ { "route": "detail" } ] }"#
		XCTAssertEqual(try warnings(#"[ \#(detail), { "name": "record", "goto": "record" } ]"#), [
			"steps[1] \"record\": goto 'record' can only take 'start', which can also land elsewhere: goto takes it only while the screen narrows it to 'record' (narrowedTo:), and is refused as unreachable otherwise; narrow it in the adapter, or use perform"
		])
		XCTAssertEqual(try warnings(#"[ \#(detail), { "goto": "form" }, { "goto": "detail" } ]"#), [], "single-target ways")
		XCTAssertEqual(try warnings(#"[ \#(detail), { "goto": "record", "expect": [ { "error": "unreachable" } ] } ]"#), [], "a step that expects the refusal")
		XCTAssertEqual(try warnings(#"[ \#(detail), { "perform": { "action": "start" }, "expect": [ { "route": "record" } ] } ]"#), [])
		// Without a catalog nothing says what an action can land on.
		XCTAssertEqual(try warnings(#"[ \#(detail), { "goto": "record" } ]"#, map: .empty), [])
		let alsoDirect = NavigationMap(routes: [
			RouteDeclaration(route: "home", summary: "", actions: [ActionSpec("open", summary: "", outcomes: [.route("drawer"), .stays])]),
			RouteDeclaration(route: "menu", summary: "", actions: [ActionSpec("open", summary: "", outcomes: [.route("drawer")])]),
			RouteDeclaration(route: "drawer", summary: "", actions: [])
		])
		XCTAssertEqual(try warnings(#"[ { "goto": "drawer" } ]"#, map: alsoDirect), [], "from menu, goto can take 'open' as it stands")
		XCTAssertEqual(try warnings(#"[ { "expect": [ { "route": "home" } ] }, { "goto": "drawer" } ]"#, map: alsoDirect).count, 1,
			"staying is a second target")
	}

	/// A `goto` filled in at run time can land anywhere: neither its expectation nor the next step is
	/// judged against where the app was. A `wait route` filled in at run time moves nothing, so the
	/// next step is still judged against the routes the app could be on.
	func testASymbolicGotoOrWaitTargetIsJudgedSoundly() throws {
		let start = #"{ "expect": [ { "route": "list" } ] }, { "capture": { "target": "/state/next" } }"#
		XCTAssertEqual(try failures(#"[ \#(start), { "goto": "${target}", "expect": [ { "route": "detail" } ] } ]"#), [])
		XCTAssertEqual(try failures(#"[ \#(start), { "goto": "${target}" }, { "perform": { "action": "dismiss" } } ]"#), [])
		let wait = #"{ "wait": { "condition": "route", "arguments": { "route": "${target}" } }"#
		XCTAssertEqual(try failures(#"[ \#(start), \#(wait), "expect": [ { "route": "alert" } ] } ]"#), [])
		// Waiting moves nothing: whatever the route, the app is still on one it could reach on its own.
		XCTAssertEqual(try failures(#"[ \#(start), \#(wait) }, { "perform": { "action": "dismiss" } } ]"#),
			["steps[3]: 'dismiss' is declared on alert, but this step can only start on list"])
	}

	/// `goto record` may land on `alert` (one hop), and between steps the app may move on its own:
	/// an action only `alert` offers is possible next.
	func testAfterAGotoTheAppsOwnMovesAreCandidates() throws {
		let detail = #"{ "expect": [ { "route": "detail" } ] }"#
		XCTAssertEqual(try failures(#"[ \#(detail), { "goto": "record" }, { "perform": { "action": "dismiss" } } ]"#), [])
		XCTAssertEqual(try failures(#"[ \#(detail), { "goto": "record", "expect": [ { "route": "alert" } ] } ]"#), [])
		XCTAssertEqual(try failures(#"[ \#(detail), { "goto": "denied" }, { "perform": { "action": "dismiss" } } ]"#),
			["steps[2]: 'dismiss' is declared on alert, but this step can only start on denied"])
	}

	/// A state read with no own move: the app keeps moving on its own, and nothing else.
	func testAnObservationsExpectedRouteMustBeACandidate() throws {
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "list" } ] }, { "expect": [ { "route": "record" } ] } ]"#),
			["steps[1]: expect route 'record' cannot hold: the app can only be on list here"])
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "record" } ] }, { "expect": [ { "route": "alert" } ] } ]"#), [],
			"the app may raise the alert on its own")
	}

	func testAWaitForARouteExpectsThatRoute() throws {
		XCTAssertEqual(try failures(#"[ { "wait": { "condition": "route", "arguments": { "route": "list" } }, "expect": [ { "route": "detail" } ] } ]"#),
			["steps[0]: expect route 'detail' cannot hold after wait route 'list'"])
		XCTAssertEqual(try failures(#"""
		[ { "wait": { "condition": "route", "arguments": { "route": "list" } } },
		  { "perform": { "action": "open" } } ]
		"""#), [])
		XCTAssertEqual(try failures(#"""
		[ { "wait": { "condition": "route", "arguments": { "route": "list" } } },
		  { "perform": { "action": "next" } } ]
		"""#), ["steps[1]: 'next' is declared on record, but this step can only start on list"])
	}

	/// A step that fails the lint cannot pass, so its impossible expectation does not decide where the
	/// next step starts: one mistake is one failure, not one per later step.
	func testAFailedStepStartsTheNextFromEveryRoute() throws {
		XCTAssertEqual(try failures(#"""
		[ { "expect": [ { "route": "detail" } ] },
		  { "perform": { "action": "start" }, "expect": [ { "route": "end" } ] },
		  { "perform": { "action": "next" } },
		  { "expect": [ { "route": "record" } ] } ]
		"""#), ["steps[1]: expect route 'end' cannot hold: 'start' lands on record, alert, denied from detail"])
		// An observation's impossible expectation, too.
		XCTAssertEqual(try failures(#"""
		[ { "expect": [ { "route": "list" } ] },
		  { "expect": [ { "route": "end" } ] },
		  { "perform": { "action": "next" } } ]
		"""#), ["steps[1]: expect route 'end' cannot hold: the app can only be on list here"])
	}

	func testARelaunchStartsFromEveryRouteAgain() throws {
		XCTAssertEqual(try failures(#"[ { "expect": [ { "route": "list" } ] }, { "relaunch": true }, { "perform": { "action": "next" } } ]"#), [])
	}

	/// After an expected error the step's outcome is unknown: every route again.
	func testAnExpectedErrorStartsFromEveryRouteAgain() throws {
		XCTAssertEqual(try failures(#"""
		[ { "expect": [ { "route": "list" } ] },
		  { "perform": { "action": "open" }, "expect": [ { "error": "undeclaredTransition" } ] },
		  { "perform": { "action": "next" } } ]
		"""#), [])
	}

	func testEachInstallationHasItsOwnStarts() throws {
		let installations = #"{ "a": {}, "b": {} }"#
		XCTAssertEqual(try failures(#"""
		[ { "on": "a", "expect": [ { "route": "list" } ] },
		  { "on": "b", "expect": [ { "route": "record" } ] },
		  { "on": "a", "perform": { "action": "open" } },
		  { "on": "b", "perform": { "action": "next" } },
		  { "on": "a", "perform": { "action": "next" } } ]
		"""#, installations: installations),
			["steps[4]: 'next' is declared on record, but this step can only start on detail"])
	}

	/// The teardown runs from wherever the steps stopped: only the catalog-wide checks.
	func testTheTeardownGetsOnlyTheCatalogWideChecks() throws {
		XCTAssertEqual(try failures(
			#"[ { "expect": [ { "route": "list" } ] } ]"#,
			teardown: #"[ { "perform": { "action": "next" }, "expect": [ { "route": "list" } ] } ]"#
		), [])
	}

	// MARK: - The map itself

	/// A map with problems checks no scenario: every line is one of its problems.
	func testAMapWithProblemsChecksNoScenario() throws {
		let invalid = NavigationMap(routes: [
			RouteDeclaration(route: "list", summary: "", actions: [ActionSpec("open", summary: "", outcomes: [.route("nowhere")])]),
			RouteDeclaration(route: "detail", summary: "")
		])
		let lint = HeadlessRouteLint(map: invalid)
		XCTAssertEqual(lint.mapProblems, invalid.problems.map { "the navigation map: \($0)" })
		XCTAssertEqual(lint.mapProblems.count, 2)
		let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(
			#"{ "schemaVersion": 1, "name": "s", "installations": { "a": {} }, "steps": [ { "perform": { "action": "frobnicate" } } ] }"#.utf8))
		XCTAssertEqual(lint.failures(in: scenario), lint.mapProblems)
	}

	func testAMapFileWithProblemsNamesTheFile() throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ActionLintTests-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) } // Best-effort cleanup of a temp directory.
		let file = directory.appendingPathComponent("map.json")
		try HeadlessCoding.makeEncoder().encode(NavigationMap(routes: [
			RouteDeclaration(route: "list", summary: "", actions: []),
			RouteDeclaration(route: "list", summary: "", actions: [])
		])).write(to: file)
		XCTAssertEqual(try HeadlessRouteLint(mapFile: file).mapProblems, ["\(file.path): route 'list' is declared twice"])
	}

	/// The wire decoding drops what it cannot read; a map file must read whole, or it would check less.
	func testAMapFileWhoseCatalogDoesNotReadWholeIsUnreadable() throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ActionLintTests-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) } // Best-effort cleanup of a temp directory.
		func load(_ entry: String) throws -> String? {
			let file = directory.appendingPathComponent("\(UUID().uuidString).json")
			try Data(#"{ "routes": [ { "route": "list", "summary": "", "transitions": [], "actions": [ \#(entry) ] } ] }"#.utf8).write(to: file)
			do {
				_ = try HeadlessRouteLint(mapFile: file)
				return nil
			} catch let error as HeadlessRouteLint.MapUnavailable {
				XCTAssertTrue(error.description.hasPrefix("cannot read the navigation map \(file.path): "), error.description)
				return String(error.description.dropFirst("cannot read the navigation map \(file.path): ".count))
			}
		}
		let parameter = #"{ "name": "p", "type": "integer", "required": true, "summary": "" }"#
		XCTAssertNil(try load(#"{ "name": "a", "summary": "", "parameters": [\#(parameter)], "outcomes": [ { "stays": true } ] }"#))
		XCTAssertEqual(try load(#"{ "name": "a", "summary": "", "parameters": [], "outcomes": 5, "navigatesTo": "list" }"#),
			"routes[0].actions[0]: its outcomes are missing or could not be read")
		XCTAssertEqual(try load(#"{ "name": "a", "summary": "", "parameters": [] }"#),
			"routes[0].actions[0]: its outcomes are missing or could not be read")
		XCTAssertEqual(try load(#"{ "name": "a", "summary": "", "parameters": [], "outcomes": [ { "to": "list", "stays": true } ] }"#),
			"routes[0].actions[0]: its outcomes are missing or could not be read")
		let unbounded = parameter.replacingOccurrences(of: #""summary": """#, with: #""summary": "", "maximum": "ten""#)
		XCTAssertEqual(try load(#"{ "name": "a", "summary": "", "parameters": [\#(unbounded)], "outcomes": [ { "stays": true } ] }"#),
			"routes[0].actions[0].parameters[0]: 'maximum' could not be read")
		let loose = parameter.replacingOccurrences(of: #""summary": """#, with: #""summary": "", "allowed": "x""#)
		XCTAssertEqual(try load(#"{ "name": "a", "summary": "", "parameters": [\#(loose)], "outcomes": [ { "stays": true } ] }"#),
			"routes[0].actions[0].parameters[0]: 'allowed' could not be read")
		let short = parameter.replacingOccurrences(of: #""summary": """#, with: #""summary": "", "minLength": "one""#)
		XCTAssertEqual(try load(#"{ "name": "a", "summary": "", "parameters": [\#(short)], "outcomes": [ { "stays": true } ] }"#),
			"routes[0].actions[0].parameters[0]: 'minLength' could not be read")
	}

	/// A literal the declared `minLength` refuses fails the check; a value filled in at run time
	/// is the run's to judge, and still counts as present.
	func testALiteralShorterThanMinLengthFails() throws {
		let map = NavigationMap(routes: [
			RouteDeclaration(route: "list", summary: "", actions: [
				ActionSpec("add", summary: "", parameters: [ParameterSpec("title", .string, minLength: 1)], outcomes: [.stays])
			])
		])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "add", "arguments": { "title": "" } } } ]"#, map: map),
			["steps[0]: 'add': 'title' must be at least 1 character long, got 0"])
		XCTAssertEqual(try failures(#"[ { "perform": { "action": "add", "arguments": { "title": "Standup" } } } ]"#, map: map), [])
		XCTAssertEqual(try failures(#"""
			[ { "capture": { "t": "/state/title" } }, { "perform": { "action": "add", "arguments": { "title": "${t}" } } } ]
			"""#, map: map), [])
	}
}
