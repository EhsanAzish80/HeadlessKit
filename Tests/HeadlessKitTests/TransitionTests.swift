//
//  TransitionTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
@testable import HeadlessKit

/// Declared outcomes are enforced on every action: rc.2's three tiers (a single target, several
/// targets, staying), one hop of the app's own moves, the origin excluded unless declared, the switch
/// that turns the hop off, and an app without a map.
@MainActor
final class TransitionTests: XCTestCase {

	private var app: RouteApp!

	override func setUp() async throws {
		app = RouteApp()
	}

	override func tearDown() async throws {
		app = nil
	}

	private func perform(
		_ action: String,
		from origin: Route,
		landingOn landing: Route,
		appMoves: AppMoves = .oneHop
	) async -> Response {
		app.route = origin
		app.landing = landing
		let session = HeadlessSession(application: app, pollInterval: .milliseconds(5), appMoves: appMoves)
		return await session.handle(Request(id: "1", command: .perform(action: action, arguments: [:])))
	}

	private func assertAccepted(
		_ action: String,
		from origin: Route,
		landingOn landing: Route,
		appMoves: AppMoves = .oneHop,
		file: StaticString = #filePath,
		line: UInt = #line
	) async {
		let response = await perform(action, from: origin, landingOn: landing, appMoves: appMoves)
		XCTAssertTrue(response.ok, "\(action) on \(origin) → \(landing): \(String(describing: response.error))", file: file, line: line)
		XCTAssertEqual(response.route, landing, file: file, line: line)
	}

	private func assertRefused(
		_ action: String,
		from origin: Route,
		landingOn landing: Route,
		appMoves: AppMoves = .oneHop,
		message: String? = nil,
		file: StaticString = #filePath,
		line: UInt = #line
	) async {
		let response = await perform(action, from: origin, landingOn: landing, appMoves: appMoves)
		XCTAssertEqual(response.error?.code, .undeclaredTransition, "\(action) on \(origin) → \(landing)", file: file, line: line)
		if let message {
			XCTAssertEqual(response.error?.message, message, file: file, line: line)
		}
		XCTAssertEqual(response.route, landing, "the response still reports where the app is", file: file, line: line)
	}

	// MARK: - (i) one route outcome (rc.2's navigatesTo)

	func testAnActionWithOneRouteOutcomeMayLandOnItsTargetOrOneAppMovePast() async {
		await assertAccepted("close", from: "drawer", landingOn: "home")
		await assertAccepted("close", from: "drawer", landingOn: "paywall")
		await assertAccepted("close", from: "drawer", landingOn: "consent")
	}

	func testAnActionWithOneRouteOutcomeThatDoesNotMoveFails() async {
		await assertRefused(
			"close",
			from: "drawer",
			landingOn: "drawer",
			message: "'close' on 'drawer' landed on 'drawer'; declared: home; accepted after the app's own moves: paywall, consent"
				+ "; the move did not happen: the app is still on 'drawer'. Either the handler's navigation had no effect,"
				+ " or the handler returned before it finished (await it, or settle)."
				+ " If staying is a real outcome, add .stays to the outcomes of 'close' on 'drawer'"
		)
	}

	/// home → consent → deep is two of the app's own moves: one hop only.
	func testTwoAppMovesPastTheTargetFail() async {
		await assertRefused("close", from: "drawer", landingOn: "deep")
	}

	// MARK: - (ii) several route outcomes (rc.2's map edges)

	func testAnActionWithSeveralRouteOutcomesMayLandOnAnyOfThemOrOneAppMovePast() async {
		await assertAccepted("continue", from: "welcome", landingOn: "home")
		await assertAccepted("continue", from: "welcome", landingOn: "tour")
		await assertAccepted("continue", from: "welcome", landingOn: "consent")
		await assertRefused(
			"continue",
			from: "welcome",
			landingOn: "sheet",
			message: "'continue' on 'welcome' landed on 'sheet'; declared: home, tour; accepted after the app's own moves: paywall, consent"
				+ "; if the app may do this, add .route(\"sheet\") to the outcomes of 'continue' on 'welcome'"
		)
	}

	func testAnActionWithSeveralRouteOutcomesThatDoesNotMoveFails() async {
		await assertRefused("continue", from: "welcome", landingOn: "welcome")
	}

	/// `upgrade` leads to the paywall, and the paywall can give way to the drawer on its own; the
	/// drawer is still refused, because it is where `upgrade` started and `upgrade` does not declare it.
	func testTheOriginIsNotAcceptedUnlessDeclared() async {
		await assertAccepted("upgrade", from: "drawer", landingOn: "paywall")
		await assertAccepted("upgrade", from: "drawer", landingOn: "home")
		await assertRefused(
			"upgrade",
			from: "drawer",
			landingOn: "drawer",
			message: "'upgrade' on 'drawer' landed on 'drawer'; declared: paywall; accepted after the app's own moves: home"
				+ "; the move did not happen: the app is still on 'drawer'. Either the handler's navigation had no effect,"
				+ " or the handler returned before it finished (await it, or settle)."
				+ " If staying is a real outcome, add .stays to the outcomes of 'upgrade' on 'drawer'"
		)
	}

	// MARK: - (iii) stays (rc.2's no edge)

	func testAStayingActionStaysOrLetsTheAppMoveOnce() async {
		await assertAccepted("refresh", from: "drawer", landingOn: "drawer")
		await assertAccepted("refresh", from: "drawer", landingOn: "paywall")
		await assertRefused(
			"refresh",
			from: "drawer",
			landingOn: "home",
			message: "'refresh' on 'drawer' landed on 'home'; declared: stays; accepted after the app's own moves: paywall"
				+ "; if the app may do this, add .route(\"home\") to the outcomes of 'refresh' on 'drawer'"
		)
	}

	/// The hint names the declaration that would accept the landing: `.stays` on the origin, and the
	/// route itself first when the map lacks it (an outcome to it would be a map problem).
	func testTheHintNamesTheDeclarationThatWouldAcceptTheLanding() async {
		await assertRefused(
			"close",
			from: "drawer",
			landingOn: "nowhere",
			message: "'close' on 'drawer' landed on 'nowhere'; declared: home; accepted after the app's own moves: paywall, consent"
				+ "; if the app may do this, declare route 'nowhere' in the map, then add .route(\"nowhere\") to the outcomes of 'close' on 'drawer'"
		)
		await assertRefused(
			"close",
			from: "drawer",
			landingOn: "drawer",
			message: "'close' on 'drawer' landed on 'drawer'; declared: home; accepted after the app's own moves: paywall, consent"
				+ "; the move did not happen: the app is still on 'drawer'. Either the handler's navigation had no effect,"
				+ " or the handler returned before it finished (await it, or settle)."
				+ " If staying is a real outcome, add .stays to the outcomes of 'close' on 'drawer'"
		)
		app.map = .empty
		await assertRefused(
			"close",
			from: "drawer",
			landingOn: "nowhere",
			message: "'close' on 'drawer' landed on 'nowhere'; declared: home; accepted after the app's own moves: none (no navigation map)"
				+ "; if the app may do this, add .route(\"nowhere\") to the outcomes of 'close' on 'drawer'"
		)
	}

	// MARK: - The switch

	func testWithAppMovesOffOnlyTheDeclarationCounts() async {
		await assertAccepted("close", from: "drawer", landingOn: "home", appMoves: .off)
		await assertRefused(
			"close",
			from: "drawer",
			landingOn: "paywall",
			appMoves: .off,
			message: "'close' on 'drawer' landed on 'paywall'; declared: home; accepted after the app's own moves: none (app moves off)"
				+ "; if the app may do this, add .route(\"paywall\") to the outcomes of 'close' on 'drawer'"
		)
		await assertAccepted("refresh", from: "drawer", landingOn: "drawer", appMoves: .off)
		await assertRefused("refresh", from: "drawer", landingOn: "paywall", appMoves: .off)
		await assertRefused("continue", from: "welcome", landingOn: "consent", appMoves: .off)
	}

	func testTheSessionDefaultsToOneHop() {
		XCTAssertEqual(HeadlessSession(application: app).appMoves, .oneHop)
	}

	// MARK: - Other paths

	func testGotoIsHeldToTheSameRule() async {
		app.route = "home"
		app.landing = "paywall"
		let session = HeadlessSession(application: app, pollInterval: .milliseconds(5))
		let raced = await session.handle(Request(id: "1", command: .goto("drawer")))
		XCTAssertTrue(raced.ok, "the paywall arriving first is one of the app's own moves past the drawer")
		app.route = "home"
		app.landing = "tour"
		let drifted = await session.handle(Request(id: "2", command: .goto("drawer")))
		XCTAssertEqual(drifted.error?.code, .undeclaredTransition)
	}

	func testAHandlerThatThrowsIsNotChecked() async {
		app.route = "drawer"
		app.landing = "tour"
		app.fails = true
		let session = HeadlessSession(application: app, pollInterval: .milliseconds(5))
		let response = await session.handle(Request(id: "1", command: .perform(action: "close", arguments: [:])))
		XCTAssertEqual(response.error?.code, .actionFailed, "the handler's own failure is the answer")
	}

	/// No map: every action is held to its inline outcomes exactly, with no app moves. Unlike
	/// rc.2, an action that declares nothing stays (the `.stays` default), and a move fails.
	func testAnAppWithoutAMapHoldsEveryActionToItsOutcomesExactly() async {
		app.map = .empty
		await assertAccepted("close", from: "drawer", landingOn: "home")
		await assertRefused(
			"close",
			from: "drawer",
			landingOn: "paywall",
			message: "'close' on 'drawer' landed on 'paywall'; declared: home; accepted after the app's own moves: none (no navigation map)"
				+ "; if the app may do this, add .route(\"paywall\") to the outcomes of 'close' on 'drawer'"
		)
		await assertAccepted("refresh", from: "drawer", landingOn: "drawer")
		await assertRefused(
			"refresh",
			from: "drawer",
			landingOn: "tour",
			message: "'refresh' on 'drawer' landed on 'tour'; declared: stays; accepted after the app's own moves: none (no navigation map)"
				+ "; if the app may do this, add .route(\"tour\") to the outcomes of 'refresh' on 'drawer'"
		)
		await assertAccepted("continue", from: "welcome", landingOn: "home")
		await assertAccepted("continue", from: "welcome", landingOn: "tour")
		await assertRefused("continue", from: "welcome", landingOn: "deep")
		await assertRefused("continue", from: "welcome", landingOn: "welcome")
	}

	// MARK: - The map's parts

	func testAppMovesAreOneHopFromTheGivenRoutes() {
		let map = RouteApp.declaredMap
		XCTAssertEqual(map.appMoves(from: ["home"]), ["paywall", "consent"])
		XCTAssertEqual(map.appMoves(from: ["home", "consent"]), ["paywall", "consent", "deep"])
		XCTAssertEqual(map.appMoves(from: ["sheet"]), [])
		XCTAssertEqual(map.targets(of: "continue", from: "welcome"), ["tour", "home"])
		XCTAssertEqual(map.ordered(["zzz", "tour", "home"]), ["home", "tour", "zzz"])
	}
}

/// An app whose every action lands wherever the test says, over a map shaped like a real one.
@MainActor
private final class RouteApp: HeadlessApplication {

	var route: Route = "home"
	/// Where the next action leaves the app.
	var landing: Route = "home"
	/// Whether the next action's handler throws instead.
	var fails = false
	var map = RouteApp.declaredMap

	var navigationMap: NavigationMap { map }

	/// Every route's catalog entries, by route.
	static let catalog: [Route: [ActionSpec]] = [
		"home": [ActionSpec("open-drawer", summary: "open-drawer", outcomes: [.route("drawer", when: "Always.")])],
		"drawer": [
			ActionSpec("close", summary: "close", outcomes: [.route("home", when: "Always.")]),
			ActionSpec("upgrade", summary: "upgrade", outcomes: [.route("paywall", when: "Always.")]),
			ActionSpec("refresh", summary: "refresh")
		],
		"welcome": [
			ActionSpec("continue", summary: "continue", outcomes: [
				.route("tour", when: "Tour armed."),
				.route("home", when: "Nothing owed.")
			])
		]
	]

	/// Declaration order: home, drawer, welcome, tour, paywall, consent, deep, sheet.
	static let declaredMap = NavigationMap(routes: [
		RouteDeclaration(route: "home", summary: "Home.", actions: catalog["home"], appMoves: [
			.route("paywall", when: "Access ran out."),
			.route("consent", when: "A question.")
		]),
		RouteDeclaration(route: "drawer", summary: "Drawer.", actions: catalog["drawer"], appMoves: [
			.route("paywall", when: "Access ran out.")
		]),
		RouteDeclaration(route: "welcome", summary: "Welcome.", actions: catalog["welcome"]),
		RouteDeclaration(route: "tour", summary: "Tour.", actions: []),
		RouteDeclaration(route: "paywall", summary: "Paywall.", actions: [], appMoves: [
			.route("drawer", when: "Subscribed, menu open."),
			.route("home", when: "Subscribed.")
		]),
		RouteDeclaration(route: "consent", summary: "Consent.", actions: [], appMoves: [
			.route("deep", when: "Two moves from home.")
		]),
		RouteDeclaration(route: "deep", summary: "Deep.", actions: []),
		RouteDeclaration(route: "sheet", summary: "A sheet.", actions: [])
	])

	func currentScreen() -> any HeadlessScreen {
		Screen(app: self)
	}

	/// Offers its route's catalog entries; each moves the app to `landing`. A reference when the map
	/// has a catalog, the same spec inline when it has none.
	struct Screen: HeadlessScreen {
		let app: RouteApp

		var route: Route { app.route }

		func actions() -> [HeadlessAction] {
			let app = app
			let handler: HeadlessAction.Handler = { _ in
				struct Failure: Error {}
				if app.fails { throw Failure() }
				app.route = app.landing
				return nil
			}
			return (RouteApp.catalog[app.route] ?? []).map { spec in
				app.map.hasCatalog
					? HeadlessAction(spec.name, handler: handler)
					: HeadlessAction(spec.name, summary: spec.summary, parameters: spec.parameters, outcomes: spec.outcomes ?? [], handler: handler)
			}
		}
	}
}
