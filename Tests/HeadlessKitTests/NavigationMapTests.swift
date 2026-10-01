//
//  NavigationMapTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
@testable import HeadlessKit

@MainActor
final class NavigationMapTests: XCTestCase {

	private var app: CounterApp!
	private var session: HeadlessSession!
	private var nextID = 0

	override func setUp() async throws {
		app = CounterApp()
		session = HeadlessSession(application: app, defaultWaitTimeout: .seconds(2), pollInterval: .milliseconds(5))
	}

	override func tearDown() async throws {
		app = nil
		session = nil
	}

	private func send(_ command: Command) async -> Response {
		nextID += 1
		return await session.handle(Request(id: String(nextID), command: command))
	}

	private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
		try HeadlessCoding.makeDecoder().decode(type, from: Data(json.utf8))
	}

	private func encode<T: Encodable>(_ value: T) throws -> String {
		try XCTUnwrap(String(bytes: HeadlessCoding.makeEncoder().encode(value), encoding: .utf8))
	}

	/// The `map` result's transitions of `route`, by action name.
	private func transitions(of route: String, in result: JSONValue?) -> [String: JSONValue] {
		let routes = result?.value(at: "/routes")?.arrayValue ?? []
		let declaration = routes.first { $0.value(at: "/route") == .string(route) }
		var byAction: [String: JSONValue] = [:]
		for transition in declaration?.value(at: "/transitions")?.arrayValue ?? [] {
			byAction[transition.value(at: "/action")?.stringValue ?? "(automatic)"] = transition
		}
		return byAction
	}

	// MARK: - The wire

	func testTheMapRequestRoundTripsWithNoExtraKeys() throws {
		let request = Request(id: "7", command: .map)
		XCTAssertEqual(try encode(request), #"{"command":"map","id":"7"}"#)
		XCTAssertEqual(try decode(Request.self, try encode(request)), request)
		XCTAssertEqual(Command.map.name, "map")
	}

	func testTheUnknownCommandTextListsMap() {
		XCTAssertThrowsError(try decode(Request.self, #"{"id":"1","command":"teleport"}"#)) { error in
			XCTAssertEqual((error as? HeadlessError)?.code, .unknownCommand)
			XCTAssertTrue((error as? HeadlessError)?.message.contains("map") == true, "\(error)")
		}
	}

	func testServerHelloCarriesRoutesOnlyWhenDeclared() throws {
		let declared = ServerHello(metadata: ["app": "x"], routes: ["home", "drawer"])
		XCTAssertEqual(
			try encode(declared),
			#"{"metadata":{"app":"x"},"protocolVersion":\#(HeadlessProtocol.version),"routes":["home","drawer"]}"#
		)
		XCTAssertEqual(try decode(ServerHello.self, try encode(declared)), declared)

		let undeclared = ServerHello(metadata: [:])
		XCTAssertFalse(try encode(undeclared).contains("routes"), "an absent list is absent, not null")
		let old = try decode(ServerHello.self, #"{"protocolVersion":1,"metadata":{"app":"x"}}"#)
		XCTAssertNil(old.routes, "a hello from before routes existed still decodes")
		XCTAssertEqual(old.metadata, ["app": "x"])
	}

	func testTheSessionHelloAndDriverReportTheDeclaredRoutes() async {
		XCTAssertEqual(session.serverHello.routes, ["home", "drawer", "settings", "profile", "about"])
		let driver = InProcessDriver(session: session)
		let routes = await driver.declaredRoutes()
		XCTAssertEqual(routes, CounterApp.declaredMap.routeNames)
		// The session reads the map once; an app without one is a fresh session.
		app.navigationMap = .empty
		XCTAssertEqual(session.serverHello.routes, CounterApp.declaredMap.routeNames, "read once, kept for the connection")
		let undeclared = HeadlessSession(application: app)
		XCTAssertNil(undeclared.serverHello.routes)
		let none = await InProcessDriver(session: undeclared).declaredRoutes()
		XCTAssertNil(none)
	}

	func testHelpListsMap() async {
		let response = await send(.help)
		let commands = response.result?.value(at: "/commands")?.arrayValue?.compactMap(\.stringValue)
		XCTAssertTrue(commands?.contains("map") == true, "\(String(describing: commands))")
	}

	// MARK: - The map command

	func testMapDescribesPossibleTransitionsAndWhichAreOpenNow() async {
		let response = await send(.map)
		XCTAssertTrue(response.ok, "\(String(describing: response.error))")
		XCTAssertEqual(response.route, "home", "the usual screen comes with the map")
		XCTAssertEqual(response.state, ["count": 0])
		let result = response.result
		XCTAssertEqual(result?.value(at: "/guarantee"), "possible")
		XCTAssertNotNil(result?.value(at: "/note")?.stringValue)
		XCTAssertEqual(result?.value(at: "/current"), "home")
		XCTAssertEqual(
			result?.value(at: "/routes")?.arrayValue?.compactMap { $0.value(at: "/route")?.stringValue },
			["home", "drawer", "settings", "profile", "about"]
		)
		XCTAssertEqual(result?.value(at: "/routes/0/current"), true)
		XCTAssertEqual(result?.value(at: "/routes/1/current"), false)
		XCTAssertEqual(result?.value(at: "/routes/0/summary"), "The counter.")

		let home = transitions(of: "home", in: result)
		XCTAssertEqual(home["open-drawer"], ["action": "open-drawer", "to": "drawer", "condition": "Always.", "open": true])
		XCTAssertEqual(home["broken-transition"]?.value(at: "/open"), true, "offered now and declared to lead there")
		let drawer = transitions(of: "drawer", in: result)
		XCTAssertNil(drawer["close"]?.value(at: "/open"), "only the current route's transitions are open")
		XCTAssertEqual(result?.value(at: "/undeclared"), [])
		XCTAssertEqual(result?.value(at: "/problems"), [])
		XCTAssertEqual(result?.value(at: "/routes/0/actions/0/name"), "open-drawer", "a catalog travels with its route")
		XCTAssertEqual(result?.value(at: "/routes/2/actions"), [], "a route that offers nothing says so")

		_ = await send(.goto("drawer"))
		let moved = await send(.map)
		XCTAssertEqual(moved.result?.value(at: "/current"), "drawer")
		XCTAssertEqual(transitions(of: "drawer", in: moved.result)["close"]?.value(at: "/open"), true)
		XCTAssertNil(transitions(of: "home", in: moved.result)["open-drawer"]?.value(at: "/open"))
	}

	func testAnActionWithSeveralOutcomesIsAvailableNotOpen() async {
		// `increment` stays or, only in this test, opens the drawer: where it leads is decided when it runs.
		let catalog = HomeScreen.catalog.map { entry in
			entry.name == "increment"
				? ActionSpec(entry.name, summary: entry.summary, parameters: entry.parameters,
							 outcomes: [.stays, .route("drawer", when: "Only in this test.")])
				: entry
		} + [ActionSpec("close", summary: "", outcomes: [.route("about", when: "Not offered here.")])]
		app.navigationMap = NavigationMap(routes: [
			RouteDeclaration(route: "home", summary: "", actions: catalog, appMoves: [.route("drawer", when: "On its own.")]),
			RouteDeclaration(route: "drawer", summary: "", actions: []),
			RouteDeclaration(route: "about", summary: "", actions: [])
		])
		let home = transitions(of: "home", in: await send(.map).result)
		XCTAssertEqual(home["increment"]?.value(at: "/available"), true)
		XCTAssertNil(home["increment"]?.value(at: "/open"))
		XCTAssertEqual(home["open-drawer"]?.value(at: "/open"), true)
		XCTAssertNil(home["close"]?.value(at: "/open"), "an action not offered now is neither open nor available")
		XCTAssertNil(home["close"]?.value(at: "/available"))
		XCTAssertEqual(home["(automatic)"], ["to": "drawer", "condition": "On its own."],
			"a transition the app takes by itself is never open or available")
	}

	/// Without a catalog, an inline outcome to a route the map does not declare is drift: listed
	/// in `undeclared` and `problems`, and the action is refused before its handler runs.
	func testUndeclaredListsLiveOutcomesToRoutesTheMapLacks() async {
		app.navigationMap = NavigationMap(routes: [
			RouteDeclaration(route: "home", summary: ""),
			RouteDeclaration(route: "about", summary: "")
		])
		let result = await send(.map).result
		XCTAssertEqual(result?.value(at: "/undeclared"), [["action": "open-drawer", "to": "drawer"]])
		XCTAssertEqual(result?.value(at: "/problems"), [
			"'open-drawer' on 'home': an outcome leads to 'drawer', which the map does not declare"
		])
		XCTAssertEqual(result?.value(at: "/routes/0/transitions"), [], "no catalog, no action edges")
		let refused = await send(.perform(action: "open-drawer", arguments: [:]))
		XCTAssertEqual(refused.error?.code, .invalidDeclaration)
		XCTAssertEqual(app.performed, [])
		XCTAssertNil(refused.execution)
	}

	func testAnAppWithoutAMapStillAnswersMap() async {
		app.navigationMap = .empty
		let result = await send(.map).result
		XCTAssertEqual(result?.value(at: "/routes"), [])
		XCTAssertEqual(result?.value(at: "/current"), "home")
		XCTAssertEqual(result?.value(at: "/undeclared"), [], "no declaration, so nothing has drifted from one")
	}

	// MARK: - Rejecting undeclared routes

	func testGotoAnUndeclaredRouteFailsWithASuggestion() async {
		let response = await send(.goto("drawr"))
		XCTAssertEqual(response.error?.code, .invalidArgument)
		XCTAssertEqual(
			response.error?.message,
			"unknown route 'drawr'; did you mean 'drawer'? (known: home, drawer, settings, profile, about)"
		)
		XCTAssertEqual(app.performed, [])
	}

	func testGotoTheCurrentRouteIsStillCheckedFirst() async {
		app.navigationMap = NavigationMap(routes: [RouteDeclaration(route: "drawer", summary: "")])
		let response = await send(.goto("home"))
		XCTAssertEqual(response.error?.code, .invalidArgument, "the check runs before 'already there'")
	}

	func testWaitForAnUndeclaredRouteFailsAtOnce() async {
		let clock = ContinuousClock()
		let started = clock.now
		let response = await send(.wait(condition: "route", arguments: ["route": "hme"], timeout: 5))
		let elapsed = clock.now - started
		XCTAssertEqual(response.error?.code, .invalidArgument)
		XCTAssertEqual(response.error?.message.hasPrefix("unknown route 'hme'; did you mean 'home'?"), true,
			String(describing: response.error))
		XCTAssertLessThan(elapsed, .seconds(1), "rejected before polling, not after the timeout")
	}

	func testWaitStillValidatesItsArgumentsFirst() async {
		let response = await send(.wait(condition: "route", arguments: [:], timeout: 5))
		XCTAssertEqual(response.error?.code, .invalidArgument)
		XCTAssertEqual(response.error?.message, "condition 'route' requires 'route'")
	}

	func testWithoutAMapUnknownRoutesBehaveAsBefore() async {
		app.navigationMap = .empty
		let goto = await send(.goto("nowhere"))
		XCTAssertEqual(goto.error?.code, .unreachable)
		let wait = await send(.wait(condition: "route", arguments: ["route": "nowhere"], timeout: 0.05))
		XCTAssertEqual(wait.error?.code, .timeout)
	}

	// MARK: - Suggestions

	func testClosestIsCaseInsensitiveAndTiesGoToTheFirstDeclared() {
		let map = NavigationMap(routes: ["launching", "gate", "home", "drawer", "hole"].map {
			RouteDeclaration(route: Route($0), summary: "")
		})
		XCTAssertEqual(map.closest(to: "hme"), "home")
		XCTAssertEqual(map.closest(to: "DRAWR"), "drawer")
		XCTAssertEqual(map.closest(to: "hoe"), "home", "home and hole are both one edit away; home is declared first")
		XCTAssertNil(map.closest(to: ""), "gate, the shortest, is 4 edits from nothing: beyond the bound of 2")
		XCTAssertNil(NavigationMap.empty.closest(to: "home"))
		XCTAssertEqual(NavigationMap.closest(to: "gat", among: ["gate"]), "gate")
	}

	/// A suggestion is offered only within `max(2, text.count / 3)` edits: the nearest of unrelated
	/// names is noise, not a hint.
	func testAnImplausibleRouteGetsNoSuggestionOnlyTheKnownList() {
		let known: [Route] = ["sidebar", "backyards", "home", "drawer"]
		XCTAssertNil(NavigationMap.closest(to: "nowhere", among: known))
		XCTAssertEqual(
			NavigationMap.unknownRouteMessage("nowhere", known: known),
			"unknown route 'nowhere' (known: sidebar, backyards, home, drawer)"
		)
		XCTAssertEqual(NavigationMap.closest(to: "hme", among: known), "home")
		XCTAssertEqual(NavigationMap.closest(to: "drawr", among: known), "drawer")
		// The bound grows with the text: 3 edits pass for a 9-letter name, not for a 6-letter one.
		XCTAssertEqual(NavigationMap.closest(to: "bxckyxrdx", among: known), "backyards")
		XCTAssertNil(NavigationMap.closest(to: "drxxxr", among: ["drawer"]))
	}

	func testTheMapIsCodableAndAnswersQuestions() throws {
		XCTAssertEqual(CounterApp.declaredMap.problems, [])
		XCTAssertTrue(CounterApp.declaredMap.hasCatalog)
		let map = CounterApp.declaredMap
		let json = try encode(map)
		XCTAssertEqual(try decode(NavigationMap.self, json), map)
		XCTAssertFalse(json.contains("null"))
		XCTAssertTrue(map.declares(action: "open-drawer", from: "home", to: "drawer"))
		XCTAssertFalse(map.declares(action: "open-drawer", from: "home", to: "about"))
		XCTAssertFalse(map.declares(action: "open-drawer", from: "drawer", to: "drawer"))
		XCTAssertEqual(map.declaration(for: "drawer")?.transitions.count, 4)
		XCTAssertNil(map.declaration(for: "nowhere"))
		XCTAssertTrue(NavigationMap.empty.isEmpty)

		let automatic = TransitionDeclaration(action: nil, to: "home", condition: "Once ready.")
		let automaticJSON = try encode(automatic)
		XCTAssertEqual(automaticJSON, #"{"condition":"Once ready.","to":"home"}"#, "no action key, not null")
		XCTAssertEqual(try decode(TransitionDeclaration.self, automaticJSON), automatic)
	}

	// MARK: - An adopter's own route type

	private enum AppRoute: String {
		case home
		case drawer
	}

	func testAStringBackedRouteTypeNeedsNoConversion() {
		XCTAssertEqual(Route(AppRoute.home), "home")
		XCTAssertEqual(
			RouteDeclaration(route: AppRoute.home, summary: "Home."),
			RouteDeclaration(route: "home", summary: "Home.")
		)
		XCTAssertEqual(
			TransitionDeclaration(action: "open-drawer", to: AppRoute.drawer, condition: "Always."),
			TransitionDeclaration(action: "open-drawer", to: "drawer", condition: "Always.")
		)
		XCTAssertEqual(ActionOutcome.route(AppRoute.drawer), .route("drawer"))
		XCTAssertEqual(
			RouteDeclaration(route: AppRoute.home, summary: "Home.", appMoves: [.route(AppRoute.drawer, when: "On its own.")]).transitions,
			[TransitionDeclaration(action: nil, to: "drawer", condition: "On its own.")]
		)
		let action = HeadlessAction("open-drawer", summary: "Opens the drawer.", outcomes: [.route(AppRoute.drawer)]) { _ in nil }
		XCTAssertEqual(Self.inlineSpec(of: action)?.navigatesTo, "drawer")

		// A `Route` and a string literal still take the existing initializers.
		let route: Route = "drawer"
		XCTAssertEqual(Route(route), route)
		XCTAssertEqual(Route("home"), "home")
		XCTAssertEqual(RouteDeclaration(route: route, summary: "").route, route)
		XCTAssertEqual(TransitionDeclaration(action: nil, to: route, condition: "").to, route)
		XCTAssertEqual(Self.inlineSpec(of: HeadlessAction("a", summary: "", outcomes: [.route(route)]) { _ in nil })?.navigatesTo, route)
		XCTAssertEqual(Self.inlineSpec(of: HeadlessAction("b", summary: "", outcomes: [.route("home")]) { _ in nil })?.navigatesTo, "home")
		XCTAssertNil(Self.inlineSpec(of: HeadlessAction("d", summary: "") { _ in nil })?.navigatesTo)
		XCTAssertEqual(Self.inlineSpec(of: HeadlessAction("d", summary: "") { _ in nil })?.outcomes, [.stays])
	}

	private static func inlineSpec(of action: HeadlessAction) -> ActionSpec? {
		guard case .inline(let spec) = action.declaration else { return nil }
		return spec
	}
}
