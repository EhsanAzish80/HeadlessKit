//
//  AdoptionRegressionTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
@testable import HeadlessKit

/// The adoptions that shaped the move model (docs/moves.md), each as a minimal app: what failed in
/// rc.2 now passes, and what the model refuses, it refuses before any handler runs.
@MainActor
final class AdoptionRegressionTests: XCTestCase {

	private func ok(_ response: Response, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertTrue(response.ok, String(describing: response.error), file: file, line: line)
	}

	// MARK: - Food Truck B1: an action that moves to another of its own route

	func testOpenCityOnACityLandsOnACity() async {
		let app = MoveApp(route: "city", map: NavigationMap(routes: [
			RouteDeclaration(route: "cities", summary: "", actions: []),
			RouteDeclaration(route: "city", summary: "", actions: [
				ActionSpec("open-city", summary: "Open another city.", parameters: [ParameterSpec("id", .string)],
						   outcomes: [.route("city")])
			])
		]))
		app.screens["city"] = [HeadlessAction("open-city", handler: app.handler("open-city"))]
		let response = await app.send(.perform(action: "open-city", arguments: ["id": "paris"]))
		ok(response)
		XCTAssertEqual(app.ran, ["open-city"])
		XCTAssertEqual(response.route, "city")
	}

	// MARK: - Backyard Birds B2: one declaration, two landings

	func testShowBackyardsAcceptsEitherDeclaredLandingAndNothingElse() async {
		func run(landingOn landing: Route) async -> Response {
			let app = MoveApp(route: "birds", map: NavigationMap(routes: [
				RouteDeclaration(route: "birds", summary: "", actions: [
					ActionSpec("show.backyards", summary: "", outcomes: [
						.route("backyards"),
						.route("backyard", when: "the tab keeps its path")
					])
				]),
				RouteDeclaration(route: "backyards", summary: "", actions: []),
				RouteDeclaration(route: "backyard", summary: "", actions: []),
				RouteDeclaration(route: "plants", summary: "", actions: [])
			]))
			app.landing = landing
			app.screens["birds"] = [HeadlessAction("show.backyards", handler: app.handler("show.backyards"))]
			return await app.send(.perform(action: "show.backyards", arguments: [:]))
		}
		ok(await run(landingOn: "backyards"))
		ok(await run(landingOn: "backyard"))
		let third = await run(landingOn: "plants")
		XCTAssertEqual(third.error?.code, .undeclaredTransition)
		XCTAssertEqual(third.error?.message.hasPrefix("'show.backyards' on 'birds' landed on 'plants'; declared: backyards, backyard;"), true,
			String(describing: third.error))
	}

	// MARK: - SyncUps A3-4: stays or moves, in one set

	private static let syncUpsMap = NavigationMap(routes: [
		RouteDeclaration(route: "syncUps", summary: "", actions: []),
		RouteDeclaration(route: "syncUp", summary: "", actions: [
			ActionSpec("startMeeting", summary: "", outcomes: [
				.route("meeting/record", when: "authorized"),
				.route("syncUp/speechDenied", when: "denied"),
				.route("syncUp/speechRestricted", when: "restricted")
			])
		]),
		RouteDeclaration(route: "syncUp/speechDenied", summary: "", actions: []),
		RouteDeclaration(route: "syncUp/speechRestricted", summary: "", actions: []),
		RouteDeclaration(route: "meeting/record", summary: "", actions: [
			ActionSpec("next", summary: "", outcomes: [
				.stays(when: "not the last speaker"),
				.route("meeting/end", when: "the last speaker")
			]),
			ActionSpec("tick", summary: "", parameters: [ParameterSpec("seconds", .integer, required: false, minimum: 1, maximum: 3600)],
					   outcomes: [.stays, .route("syncUp", when: "the meeting ran out and was saved")]),
			ActionSpec("end", summary: "", outcomes: [.route("meeting/end")])
		]),
		RouteDeclaration(route: "meeting/end", summary: "", actions: [])
	])

	private func recordApp(landingOn landing: Route?) -> MoveApp {
		let app = MoveApp(route: "meeting/record", map: Self.syncUpsMap)
		app.landing = landing
		app.screens["meeting/record"] = ["next", "tick"].map { HeadlessAction($0, handler: app.handler($0)) }
		return app
	}

	func testNextStaysOrEndsTheMeeting() async {
		ok(await recordApp(landingOn: nil).send(.perform(action: "next", arguments: [:])))
		ok(await recordApp(landingOn: "meeting/end").send(.perform(action: "next", arguments: [:])))
	}

	func testTickStaysOrSavesTheMeetingAndNamesTheFixOtherwise() async {
		ok(await recordApp(landingOn: nil).send(.perform(action: "tick", arguments: ["seconds": 1])))
		ok(await recordApp(landingOn: "syncUp").send(.perform(action: "tick", arguments: [:])))
		let elsewhere = await recordApp(landingOn: "syncUps").send(.perform(action: "tick", arguments: [:]))
		XCTAssertEqual(elsewhere.error?.code, .undeclaredTransition)
		XCTAssertEqual(
			elsewhere.error?.message,
			"'tick' on 'meeting/record' landed on 'syncUps'; declared: stays, syncUp; accepted after the app's own moves: none; "
				+ "if the app may do this, add .route(\"syncUps\") to the outcomes of 'tick' on 'meeting/record'"
		)
		let tooLong = await recordApp(landingOn: nil).send(.perform(action: "tick", arguments: ["seconds": 3601]))
		XCTAssertEqual(tooLong.error?.code, .invalidArgument)
		XCTAssertEqual(tooLong.error?.message, "'tick': 'seconds' must be 1 to 3600, got 3601")
	}

	// MARK: - SyncUps A3-16: three outcomes, goto through a refinement

	private func syncUpApp(narrowedTo refinement: [ActionOutcome]?) -> MoveApp {
		let app = MoveApp(route: "syncUp", map: Self.syncUpsMap)
		app.landing = "meeting/record"
		app.screens["syncUp"] = [HeadlessAction("startMeeting", narrowedTo: refinement, handler: app.handler("startMeeting"))]
		return app
	}

	func testGotoRecordIsUnreachableWhileStartMeetingMayLandElsewhere() async {
		let app = syncUpApp(narrowedTo: nil)
		let response = await app.send(.goto("meeting/record"))
		XCTAssertEqual(response.error?.code, .unreachable)
		XCTAssertEqual(
			response.error?.message,
			"Cannot go to 'meeting/record': 'startMeeting' may lead there but can also land on syncUp/speechDenied, syncUp/speechRestricted; use perform"
		)
		XCTAssertEqual(app.ran, [])
		ok(await app.send(.perform(action: "startMeeting", arguments: [:])))
	}

	func testGotoRecordWorksWhenTheScreenNarrowsStartMeeting() async {
		let app = syncUpApp(narrowedTo: [.route("meeting/record")])
		let response = await app.send(.goto("meeting/record"))
		ok(response)
		XCTAssertEqual(response.execution?.action, "startMeeting")
		XCTAssertEqual(app.ran, ["startMeeting"])
		XCTAssertEqual(app.route, "meeting/record")
	}

	func testANarrowingToARouteTheEntryLacksIsRefusedBeforeTheHandler() async {
		let app = syncUpApp(narrowedTo: [.route("syncUps")])
		let response = await app.send(.perform(action: "startMeeting", arguments: [:]))
		XCTAssertEqual(response.error?.code, .invalidDeclaration)
		XCTAssertEqual(response.error?.message, "'startMeeting' on 'syncUp' narrows to 'syncUps', which the entry does not declare")
		XCTAssertEqual(app.ran, [], "the handler did not run")
		XCTAssertNil(response.execution)
		XCTAssertEqual(response.actions.first?.problem, response.error?.message, "the entry is listed with its problem")
		XCTAssertEqual(response.actions.first?.outcomes?.count, 3)
	}

	// MARK: - A live refinement is enforced, from its snapshot

	/// `pick` on `home` may land on `a` or `b`; the screen narrows it to `a`.
	private func refinedApp(landingOn landing: Route) -> MoveApp {
		let app = MoveApp(route: "home", map: NavigationMap(routes: [
			RouteDeclaration(route: "home", summary: "", actions: [
				ActionSpec("pick", summary: "", outcomes: [.route("a"), .route("b")])
			]),
			RouteDeclaration(route: "a", summary: "", actions: []),
			RouteDeclaration(route: "b", summary: "", actions: [])
		]))
		app.landing = landing
		app.screens["home"] = [HeadlessAction("pick", narrowedTo: [.route("a")], handler: app.handler("pick"))]
		return app
	}

	private func assertUndeclaredAfterRunning(_ response: Response, _ app: MoveApp, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(response.error?.code, .undeclaredTransition, String(describing: response.error), file: file, line: line)
		XCTAssertEqual(response.error?.message.hasPrefix("'pick' on 'home' landed on 'b'; declared: a;"), true,
			String(describing: response.error), file: file, line: line)
		XCTAssertEqual(app.ran, ["pick"], file: file, line: line)
		XCTAssertEqual(response.execution?.action, "pick", "the handler ran", file: file, line: line)
		XCTAssertEqual(response.execution?.origin, "home", file: file, line: line)
	}

	/// The entry allows `b`; the refinement in force does not.
	func testPerformLandingOutsideTheRefinementIsUndeclared() async {
		let app = refinedApp(landingOn: "b")
		assertUndeclaredAfterRunning(await app.send(.perform(action: "pick", arguments: [:])), app)
		ok(await refinedApp(landingOn: "a").send(.perform(action: "pick", arguments: [:])))
	}

	/// `goto a` takes `pick` only because the refinement makes it a singleton; landing on `b` is
	/// held to that refinement, not to the entry.
	func testGotoThroughARefinementIsHeldToIt() async {
		let app = refinedApp(landingOn: "b")
		assertUndeclaredAfterRunning(await app.send(.goto("a")), app)
	}

	/// The handler changes what the screen narrows to (here, to nothing: the whole entry, which
	/// allows `b`). The landing is judged by the refinement read before the handler ran.
	func testARefinementIsSnapshottedBeforeTheHandler() async {
		let app = refinedApp(landingOn: "b")
		let run = app.handler("pick")
		app.screens["home"] = [HeadlessAction("pick", narrowedTo: [.route("a")]) { [unowned app] arguments in
			app.screens["home"] = [HeadlessAction("pick", handler: run)]
			return try await run(arguments)
		}]
		assertUndeclaredAfterRunning(await app.send(.perform(action: "pick", arguments: [:])), app)
	}

	// MARK: - Exactly one place

	func testAnInlineSpecUnderACatalogIsRefusedAndShown() async {
		let app = recordApp(landingOn: nil)
		app.screens["meeting/record"] = [
			HeadlessAction("next", summary: "Next.", outcomes: [.stays], handler: app.handler("next"))
		]
		let response = await app.send(.perform(action: "next", arguments: [:]))
		XCTAssertEqual(response.error?.code, .invalidDeclaration)
		let message = "'next' on 'meeting/record' declares its spec inline, but the app has a catalog: reference its entry"
		XCTAssertEqual(response.error?.message, message)
		XCTAssertEqual(app.ran, [])
		XCTAssertNil(response.execution)
		let state = await app.send(.state)
		ok(state)
		XCTAssertEqual(state.actions, [ActionSpec(name: "next", summary: "Next.", parameters: [], outcomes: [.stays], problem: message)])
	}

	func testAReferenceWithoutACatalogIsRefusedAndShownAsAStub() async {
		let app = MoveApp(route: "orders", map: .empty)
		app.screens["orders"] = [HeadlessAction("next", handler: app.handler("next"))]
		let response = await app.send(.perform(action: "next", arguments: [:]))
		XCTAssertEqual(response.error?.code, .invalidDeclaration)
		let message = "'next' on 'orders' references the catalog, but the app declares none"
		XCTAssertEqual(response.error?.message, message)
		XCTAssertEqual(app.ran, [])
		XCTAssertEqual(response.actions, [ActionSpec(name: "next", summary: "", parameters: [], outcomes: [], problem: message)])
		XCTAssertEqual(response.document.value(at: "/actions/0"), [
			"name": "next", "summary": "", "parameters": [], "outcomes": [], "problem": .string(message)
		], "every field an rc.2 decoder requires")
	}

	func testAReferenceWithoutAnEntryNamesTheCatalog() async {
		let app = recordApp(landingOn: nil)
		app.screens["meeting/record"] = [HeadlessAction("skip", handler: app.handler("skip"))]
		let response = await app.send(.perform(action: "skip", arguments: [:]))
		XCTAssertEqual(response.error?.code, .invalidDeclaration)
		XCTAssertEqual(response.error?.message, "'skip' on 'meeting/record' has no catalog entry (catalog: next, tick, end)")
		XCTAssertEqual(app.ran, [])
		let goto = await app.send(.goto("meeting/end"))
		XCTAssertEqual(goto.error?.code, .invalidDeclaration, "goto never acts on an incomplete picture")
		XCTAssertEqual(goto.error?.message, "Cannot go to 'meeting/end': 'skip' on 'meeting/record' has no catalog entry (catalog: next, tick, end)")
	}

	func testAnInvalidMapRefusesPerformAndGotoButStillDescribesTheApp() async {
		let app = MoveApp(route: "home", map: NavigationMap(routes: [
			RouteDeclaration(route: "home", summary: "", actions: [ActionSpec("open", summary: "", outcomes: [.route("drawer")])]),
			RouteDeclaration(route: "drawer", summary: "")
		]))
		app.screens["home"] = [HeadlessAction("open", handler: app.handler("open"))]
		let problem = "the catalog is map-wide, but these routes declare no actions: 'drawer' (declare actions: [] on a route that offers none)"
		let perform = await app.send(.perform(action: "open", arguments: [:]))
		XCTAssertEqual(perform.error, HeadlessError(.invalidDeclaration, "the navigation map is invalid: \(problem)"))
		let goto = await app.send(.goto("drawer"))
		XCTAssertEqual(goto.error, HeadlessError(.invalidDeclaration, "the navigation map is invalid: \(problem)"))
		XCTAssertEqual(app.ran, [])
		ok(await app.send(.state))
		ok(await app.send(.help))
		ok(await app.send(.wait(condition: "route", arguments: ["route": "home"], timeout: 1)))
		let map = await app.send(.map)
		ok(map)
		XCTAssertEqual(map.result?.value(at: "/problems"), [.string(problem)])
	}

	// MARK: - No map: the `.stays` default

	func testFoodTruckBackWithoutADeclarationNamesTheOutcomeToAdd() async {
		let app = MoveApp(route: "orders", map: .empty)
		app.landing = "sidebar"
		app.screens["orders"] = [HeadlessAction("back", summary: "Back to the sidebar.", handler: app.handler("back"))]
		let response = await app.send(.perform(action: "back", arguments: [:]))
		XCTAssertEqual(response.error?.code, .undeclaredTransition)
		XCTAssertEqual(response.error?.message.contains("add .route(\"sidebar\") to the outcomes of 'back' on 'orders'"), true,
			String(describing: response.error))
		XCTAssertEqual(app.ran, ["back"], "the handler ran: the app moved where the declaration does not allow")
	}

	func testWithoutAMapAStayingActionPassesByDefault() async {
		let app = MoveApp(route: "orders", map: .empty)
		app.screens["orders"] = [HeadlessAction("refresh", summary: "Reload.", handler: app.handler("refresh"))]
		ok(await app.send(.perform(action: "refresh", arguments: [:])))
	}
}

/// A minimal app for the move model: every screen offers what the test puts in `screens`, and
/// each handler made by ``handler(_:)`` records its name and lands on `landing`.
@MainActor
final class MoveApp: HeadlessApplication {

	var route: Route
	/// Where the next action leaves the app; `nil` keeps it where it is.
	var landing: Route?
	var map: NavigationMap
	var screens: [Route: [HeadlessAction]] = [:]
	var conditions: [WaitCondition] = []
	/// The handlers that ran, in order.
	private(set) var ran: [String] = []

	init(route: Route, map: NavigationMap) {
		self.route = route
		self.map = map
	}

	var navigationMap: NavigationMap { map }

	func currentScreen() -> any HeadlessScreen {
		// Read when asked, like a real screen: a handler that changes `screens` changes what this
		// screen offers from then on.
		MoveAppScreen(route: route) { [unowned self, route] in self.screens[route] ?? [] }
	}

	func waitConditions() -> [WaitCondition] { conditions }

	func handler(_ name: String) -> HeadlessAction.Handler {
		{ [unowned self] _ in
			self.ran.append(name)
			if let landing = self.landing {
				self.route = landing
			}
			return nil
		}
	}

	/// Created on first use, so a test sets the map first: the session reads it once.
	lazy var session = HeadlessSession(application: self, pollInterval: .milliseconds(5))
	private var nextID = 0

	func send(_ command: Command) async -> Response {
		nextID += 1
		return await session.handle(Request(id: String(nextID), command: command))
	}
}

private struct MoveAppScreen: HeadlessScreen {
	let route: Route
	let offered: @MainActor () -> [HeadlessAction]

	func actions() -> [HeadlessAction] { offered() }
}
