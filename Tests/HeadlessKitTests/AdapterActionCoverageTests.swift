//
//  AdapterActionCoverageTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessScenario

/// Launches a fresh ``MoveApp`` per installation, made by `make`.
@MainActor
private final class MoveAppLauncher: InstallationLauncher {

	let make: @MainActor () -> MoveApp

	init(make: @escaping @MainActor () -> MoveApp) {
		self.make = make
	}

	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving {
		InProcessDriver(session: make().session)
	}

	func terminate(installation: String) async throws {}
}

/// What the runner records for coverage, and the coverage it adds up to (docs/moves.md, "Adapter
/// action coverage").
@MainActor
final class AdapterActionCoverageTests: XCTestCase {

	static let map = NavigationMap(routes: [
		RouteDeclaration(route: "home", summary: "", actions: [
			ActionSpec("open", summary: "", outcomes: [.route("drawer")]),
			ActionSpec("count", summary: "", parameters: [ParameterSpec("by", .integer, minimum: 1, maximum: 3)]),
			ActionSpec("refresh", summary: "")
		]),
		RouteDeclaration(route: "drawer", summary: "", actions: [
			ActionSpec("close", summary: "", outcomes: [.route("home")]),
			ActionSpec("pin", summary: "")
		])
	])

	/// The app on `home`, offering every entry of the route it is on by reference; `open` and
	/// `close` move between the two.
	private func app() -> MoveApp {
		let app = MoveApp(route: "home", map: Self.map)
		func offer(_ name: String, landing: Route? = nil) -> HeadlessAction {
			HeadlessAction(name) { [unowned app] _ in
				if let landing { app.route = landing }
				return nil
			}
		}
		app.screens["home"] = [offer("open", landing: "drawer"), offer("count"), offer("refresh")]
		app.screens["drawer"] = [offer("close", landing: "home"), offer("pin")]
		return app
	}

	private func run(_ steps: String, teardown: String = "[]", make: (@MainActor () -> MoveApp)? = nil) async throws -> ScenarioReport {
		let json = #"{ "schemaVersion": 1, "name": "s", "installations": { "a": {} }, "steps": \#(steps), "teardown": \#(teardown) }"#
		let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(json.utf8))
		return await ScenarioRunner(launcher: MoveAppLauncher(make: make ?? { self.app() }), environment: [:]).run(scenario)
	}

	// MARK: - The runner

	/// The first step that reaches a screen offering an undeclared action fails, whatever it expects.
	func testAStepWhoseResponseOffersAnUndeclaredActionFails() async throws {
		let haunted: @MainActor () -> MoveApp = {
			let app = self.app()
			app.screens["home"]?.append(HeadlessAction("ghost", handler: app.handler("ghost")))
			return app
		}
		let report = try await run(#"[ { "expect": [ { "route": "home" } ] } ]"#, make: haunted)
		XCTAssertFalse(report.passed)
		XCTAssertEqual(report.failures, [
			"steps[0]: offered action 'ghost' on 'home' is not declared: 'ghost' on 'home' has no catalog entry (catalog: open, count, refresh)"
		])
		XCTAssertNotNil(report.steps.first?.response, "the response is kept: coverage reads it")

		let refused = try await run(#"[ { "perform": { "action": "nope" }, "expect": [ { "error": "unknownAction" } ] } ]"#, make: haunted)
		XCTAssertEqual(refused.failures.count, 1, "an expected error does not excuse it: \(refused.failures)")
		XCTAssertTrue(refused.failures.first?.contains("offered action 'ghost' on 'home' is not declared") == true, "\(refused.failures)")

		let clean = try await run(#"[ { "expect": [ { "route": "home" } ] } ]"#)
		XCTAssertTrue(clean.passed, clean.failures.joined(separator: "\n"))
	}

	/// The runner's own `unless` read is not a step: a problem seen only there fails nothing (the
	/// documented known limit).
	func testAnUnlessReadIsNotChecked() async throws {
		let report = try await run("[]", teardown: #"[ { "perform": { "action": "close" }, "unless": [ { "route": "home" } ] } ]"#) {
			let app = self.app()
			app.screens["home"]?.append(HeadlessAction("ghost", handler: app.handler("ghost")))
			return app
		}
		XCTAssertTrue(report.passed, report.failures.joined(separator: "\n"))
		XCTAssertEqual(report.teardown.first?.skipped, true)
	}

	func testStepReportsNameTheActionAndTheErrorCode() async throws {
		let report = try await run(#"""
		[ { "capture": { "here": "/route" } },
		  { "perform": { "action": "count", "arguments": { "by": 9 } }, "expect": [ { "error": "invalidArgument" } ] },
		  { "perform": { "action": "re${here}" }, "expect": [ { "error": "unknownAction" } ] },
		  { "goto": "drawer" } ]
		"""#, teardown: #"""
		[ { "perform": { "action": "c${never}" }, "unless": [ { "route": "drawer" } ] },
		  { "perform": { "action": "x${never}" }, "bestEffort": true } ]
		"""#)
		XCTAssertTrue(report.passed, report.failures.joined(separator: "\n"))
		let steps = report.steps + report.teardown
		XCTAssertEqual(steps.map(\.action), [nil, "count", "rehome", nil, "c${never}", "x${never}"],
			"substituted when it resolved, as written when it did not, skipped steps included")
		XCTAssertEqual(steps.map(\.errorCode), [nil, "invalidArgument", "unknownAction", nil, nil, nil])
		XCTAssertEqual(report.teardown.first?.skipped, true)
	}

	// MARK: - Coverage

	private func step(
		_ command: String, action: String? = nil, route: Route?, execution: (String, Route)? = nil,
		errorCode: String? = nil, skipped: Bool = false, response: JSONValue? = nil
	) -> StepReport {
		StepReport(
			phase: "steps", index: 0, name: nil, installation: "a", command: command, route: route, failures: [],
			response: response, skipped: skipped,
			execution: execution.map { HeadlessExecution(action: $0.0, origin: $0.1, milliseconds: 0) },
			action: action, errorCode: errorCode
		)
	}

	private func report(_ steps: [StepReport], teardown: [StepReport] = []) -> ScenarioReport {
		ScenarioReport(scenario: "s", setupFailure: nil, steps: steps, teardown: teardown, completedAllSteps: true, durationSeconds: 0)
	}

	func testEveryKindOfGapIsListedOnceInMapOrder() {
		let undeclared: JSONValue = [
			"route": "drawer",
			"actions": [["name": "pin", "summary": "", "parameters": []], ["name": "ghost", "summary": "", "parameters": [], "problem": "no entry"]]
		]
		let coverage = AdapterActionCoverage(map: Self.map, reports: [
			report([
				step("perform", action: "close", route: "home", execution: ("close", "drawer")),
				step("goto", route: "drawer", execution: ("open", "home")),
				step("perform", action: "count", route: "home", errorCode: "invalidArgument"),
				step("perform", action: "count", route: "home", errorCode: "invalidDeclaration"),
				step("perform", action: "frob", route: "home", errorCode: "unknownAction"),
				// Ran and was then refused elsewhere: executed wins.
				step("perform", action: "open", route: "home", errorCode: "invalidArgument"),
				// A handler that failed is not a refusal.
				step("perform", action: "refresh", route: "home", errorCode: "actionFailed"),
				step("state", route: "drawer", response: undeclared)
			], teardown: [
				step("perform", action: "pin", route: "drawer", skipped: true),
				step("perform", action: "wipe", route: nil),
				step("perform", action: "zap", route: "drawer", execution: ("zap", "drawer"))
			]),
			report([step("perform", action: "pin", route: "drawer", errorCode: "timeout")])
		])
		XCTAssertEqual(coverage.report(), """
		Adapter action coverage: 2 of 5 declared pairs executed.
		  never executed: home refresh
		  rejected only: home count (invalidArgument, invalidDeclaration)
		  skipped only: drawer pin
		  attempted but not declared there: home frob (unknownAction)
		  offered but undeclared: drawer ghost
		  executed but not declared: drawer zap (the map file is stale; regenerate it with exec --format declaration map)
		  unanswered: wipe
		""")
	}

	/// `rejected only` and `skipped only` are gaps in the catalog's coverage, so they list declared
	/// pairs only. A pair attempted where the catalog does not declare it, a skip whose report names
	/// no route included, is listed once on its own line with what happened to it.
	func testAttemptsTheCatalogDoesNotDeclareThereAreListedApart() {
		let coverage = AdapterActionCoverage(map: Self.map, reports: [report([
			step("perform", action: "count", route: "home", errorCode: "invalidArgument"),
			step("perform", action: "fly", route: "home", errorCode: "unknownAction"),
			// Declared on home, not on drawer.
			step("perform", action: "count", route: "drawer", errorCode: "unknownAction")
		], teardown: [
			step("perform", action: "pin", route: "drawer", skipped: true),
			step("perform", action: "cancel", route: "drawer", skipped: true),
			step("perform", action: "fly", route: "home", skipped: true),
			step("perform", action: "refresh", route: nil, skipped: true)
		])])
		XCTAssertEqual(coverage.report(), """
		Adapter action coverage: 0 of 5 declared pairs executed.
		  never executed: home open, home refresh, drawer close
		  rejected only: home count (invalidArgument)
		  skipped only: drawer pin
		  attempted but not declared there: home fly (unknownAction, skipped), drawer cancel (skipped), drawer count (unknownAction), ? refresh (skipped)
		""")
	}

	func testAFullyCoveredRunPrintsOnlyTheHeadline() {
		let coverage = AdapterActionCoverage(map: Self.map, reports: [report([
			step("perform", action: "pin", route: "drawer", execution: ("pin", "drawer")),
			step("perform", action: "close", route: "home", execution: ("close", "drawer")),
			step("perform", action: "refresh", route: "home", execution: ("refresh", "home")),
			step("perform", action: "count", route: "home", execution: ("count", "home")),
			step("goto", route: "drawer", execution: ("open", "home"))
		])])
		XCTAssertEqual(coverage.report(), "Adapter action coverage: 5 of 5 declared pairs executed.")
	}

	/// End to end: what the runner records adds up to the report.
	func testARunsReportsAddUp() async throws {
		let report = try await run(#"""
		[ { "perform": { "action": "count", "arguments": { "by": 9 } }, "expect": [ { "error": "invalidArgument" } ] },
		  { "goto": "drawer" },
		  { "perform": { "action": "pin" } } ]
		"""#, teardown: #"[ { "perform": { "action": "close" }, "unless": [ { "route": "drawer" } ] } ]"#)
		XCTAssertTrue(report.passed, report.failures.joined(separator: "\n"))
		XCTAssertEqual(AdapterActionCoverage(map: Self.map, reports: [report]).report(), """
		Adapter action coverage: 2 of 5 declared pairs executed.
		  never executed: home refresh
		  rejected only: home count (invalidArgument)
		  skipped only: drawer close
		""")
	}
}
