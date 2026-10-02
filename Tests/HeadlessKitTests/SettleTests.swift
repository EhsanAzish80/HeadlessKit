//
//  SettleTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit

/// What 1.0.1 adds to the session for an app whose handlers return before their effect lands: the
/// main-queue drain, the `settle` hook, the hint for a move that did not happen, `open` meaning
/// what `goto` would take, and an `actionFailed` message that reads a `LocalizedError`.
@MainActor
final class SettleTests: XCTestCase {

	private var app: DeferringApp!

	override func setUp() async throws {
		app = DeferringApp()
	}

	override func tearDown() async throws {
		// Lets a block a test left on the main queue run while the app it captured still exists.
		await HeadlessWait.mainQueueDrained()
		app = nil
	}

	private func session(settle: (@MainActor () async throws -> Void)? = nil) -> HeadlessSession {
		guard let settle else {
			return HeadlessSession(application: app, pollInterval: .milliseconds(5))
		}
		return HeadlessSession(application: app, pollInterval: .milliseconds(5), settle: settle)
	}

	private func perform(_ action: String, on session: HeadlessSession) async -> Response {
		await session.handle(Request(id: "1", command: .perform(action: action, arguments: [:])))
	}

	// MARK: - The drain

	func testMainQueueDrainedReturnsAfterWorkAlreadyEnqueuedHasRun() async {
		var ran = false
		DispatchQueue.main.async { ran = true }
		XCTAssertFalse(ran, "the block is only enqueued")
		await HeadlessWait.mainQueueDrained()
		XCTAssertTrue(ran)
	}

	// MARK: - The settle hook

	func testTheExistingInitializerKeepsItsSignatureAndSettlesNothing() {
		let make: @MainActor (any HeadlessApplication, Duration, Duration, AppMoves) -> HeadlessSession
			= HeadlessSession.init(application:defaultWaitTimeout:pollInterval:appMoves:)
		XCTAssertNil(make(app, .seconds(1), .milliseconds(5), .off).settle)
		XCTAssertNil(HeadlessSession(application: app).settle)
		XCTAssertNotNil(HeadlessSession(application: app, settle: {}).settle)
	}

	func testWithoutSettleAResponseCarriesTheStateTheHandlerLeftBehind() async {
		let response = await perform("bump", on: session())
		XCTAssertTrue(response.ok, String(describing: response.error))
		XCTAssertEqual(response.state, ["value": 0], "as in 1.0.0: the dispatched change has not run when the session reads")
		XCTAssertEqual(response.execution?.action, "bump")
	}

	func testWithoutSettleADispatchedMoveFailsTheLandingCheck() async {
		let response = await perform("move", on: session())
		XCTAssertEqual(response.error?.code, .undeclaredTransition)
		XCTAssertEqual(response.route, "a", "the response is read before the move too")
		XCTAssertEqual(response.state, ["value": 0])
	}

	func testSettleRunsBeforeTheResponseReadsState() async {
		let response = await perform("bump", on: session { await HeadlessWait.mainQueueDrained() })
		XCTAssertTrue(response.ok, String(describing: response.error))
		XCTAssertEqual(response.state, ["value": 1])
		XCTAssertEqual(response.execution, HeadlessExecution(action: "bump", origin: "a", milliseconds: response.execution?.milliseconds ?? -1))
	}

	func testSettleRunsBeforeTheLandingCheck() async {
		let response = await perform("move", on: session { await HeadlessWait.mainQueueDrained() })
		XCTAssertTrue(response.ok, String(describing: response.error))
		XCTAssertEqual(response.route, "b")
		XCTAssertEqual(response.state, ["value": 1])
		XCTAssertEqual(response.execution?.origin, "a")
	}

	func testGotoSettlesToo() async {
		let session = session { await HeadlessWait.mainQueueDrained() }
		let response = await session.handle(Request(id: "1", command: .goto("b")))
		XCTAssertTrue(response.ok, String(describing: response.error))
		XCTAssertEqual(response.route, "b")
		XCTAssertEqual(response.execution?.action, "move")
	}

	func testSettleIsNotTimedAsPartOfTheHandler() async throws {
		let response = await perform("bump", on: session { try await Task.sleep(for: .milliseconds(300)) })
		XCTAssertTrue(response.ok, String(describing: response.error))
		XCTAssertEqual(response.state, ["value": 1], "the settle ran")
		XCTAssertLessThan(try XCTUnwrap(response.execution?.milliseconds), 150, "execution covers the handler only")
	}

	func testSettleIsNotAwaitedWhenTheHandlerThrowsOrNothingIsPerformed() async {
		var settled = 0
		let session = session { settled += 1 }
		let failed = await perform("fail", on: session)
		XCTAssertEqual(failed.error?.code, .actionFailed)
		for command in [Command.state, .help, .map, .wait(condition: "route", arguments: ["route": "a"], timeout: 1)] {
			let response = await session.handle(Request(id: "2", command: command))
			XCTAssertTrue(response.ok, String(describing: response.error))
		}
		XCTAssertEqual(settled, 0)
		_ = await perform("bump", on: session)
		XCTAssertEqual(settled, 1, "and it is awaited once per action that returns")
	}

	func testASettleThatThrowsAHeadlessErrorAnswersWithIt() async {
		let error = HeadlessError(.timeout, "the app never came to rest")
		let response = await perform("bump", on: session { throw error })
		XCTAssertEqual(response.error, error)
		XCTAssertEqual(response.execution?.action, "bump", "the handler did run")
	}

	func testASettleThatThrowsAnythingElseBecomesActionFailed() async {
		let response = await perform("bump", on: session { throw Described() })
		XCTAssertEqual(response.error, HeadlessError(.actionFailed, "settle failed: The store is locked."))
		XCTAssertEqual(response.execution?.action, "bump")
	}

	// MARK: - The hint for a move that did not happen

	func testAMoveThatDidNotHappenSaysSoBeforeItSuggestsStays() async throws {
		let response = await perform("move", on: session())
		let message = try XCTUnwrap(response.error?.message)
		XCTAssertEqual(
			message,
			"'move' on 'a' landed on 'a'; declared: b; accepted after the app's own moves: none"
				+ "; the move did not happen: the app is still on 'a'. Either the handler's navigation had no effect,"
				+ " or the handler returned before it finished (await it, or settle)."
				+ " If staying is a real outcome, add .stays to the outcomes of 'move' on 'a'"
		)
		XCTAssertTrue(message.contains("the move did not happen"), message)
		XCTAssertFalse(message.contains("if the app may do this, add .stays"), message)
	}

	// MARK: - `open` is what `goto` would take

	func testATransitionIsOpenOnlyWhenGotoWouldTakeItsAction() async throws {
		let session = session()
		let map = await session.handle(Request(id: "1", command: .map))
		let entries = try XCTUnwrap(map.result?.value(at: "/routes/0/transitions")?.arrayValue)
		var marks: [String: [String: JSONValue]] = [:]
		for entry in entries {
			let fields = try XCTUnwrap(entry.objectValue)
			marks[try XCTUnwrap(fields["action"]?.stringValue)] = fields.filter { $0.key == "open" || $0.key == "available" }
		}
		XCTAssertEqual(marks["move"], ["open": true], "one parameterless action with that single target")
		XCTAssertEqual(marks["open"], ["available": true], "it needs an argument, so goto would not take it")
		XCTAssertEqual(marks["left"], ["available": true], "one of two that lead there")
		XCTAssertEqual(marks["right"], ["available": true])
		XCTAssertEqual(marks["refresh"], ["available": true], "its target is the current route, and goto there runs nothing")

		let needs = await session.handle(Request(id: "2", command: .goto("c")))
		XCTAssertEqual(needs.error, HeadlessError(.unreachable, "Cannot go to 'c': 'open' needs arguments; use perform"))
		let several = await session.handle(Request(id: "3", command: .goto("d")))
		XCTAssertEqual(several.error?.code, .unreachable)
		XCTAssertEqual(app.ran, [], "goto took none of them")
		let here = await session.handle(Request(id: "4", command: .goto("a")))
		XCTAssertTrue(here.ok, String(describing: here.error))
		XCTAssertNil(here.execution, "goto to the current route runs no action")
		XCTAssertEqual(app.ran, [], "so 'refresh' was not called")
	}

	// MARK: - actionFailed

	func testActionFailedReadsALocalizedErrorAndDescribesAnyOther() async {
		let localized = await perform("fail", on: session())
		XCTAssertEqual(localized.error, HeadlessError(.actionFailed, "The store is locked."))
		let plain = await perform("fail-plainly", on: session())
		XCTAssertEqual(plain.error, HeadlessError(.actionFailed, String(describing: Plain(code: 7))))
		XCTAssertEqual(plain.error?.message, "Plain(code: 7)")
	}
}

/// `LocalizedError` only, so `String(describing:)` would say `Described()`.
private struct Described: LocalizedError {
	var errorDescription: String? { "The store is locked." }
}

private struct Plain: Error {
	let code: Int
}

/// An app whose handlers return before their effect lands: each change is dispatched to the main
/// queue, as a UIKit app's navigation often is.
@MainActor
private final class DeferringApp: HeadlessApplication {

	var route: Route = "a"
	var value = 0
	/// The handlers that ran, in order.
	private(set) var ran: [String] = []

	let navigationMap = NavigationMap(routes: [
		RouteDeclaration(route: "a", summary: "", actions: [
			ActionSpec("bump", summary: ""),
			ActionSpec("move", summary: "", outcomes: [.route("b")]),
			ActionSpec("fail", summary: ""),
			ActionSpec("fail-plainly", summary: ""),
			ActionSpec("open", summary: "", parameters: [ParameterSpec("id", .string)], outcomes: [.route("c")]),
			ActionSpec("left", summary: "", outcomes: [.route("d")]),
			ActionSpec("right", summary: "", outcomes: [.route("d")]),
			ActionSpec("refresh", summary: "", outcomes: [.route("a")])
		]),
		RouteDeclaration(route: "b", summary: "", actions: []),
		RouteDeclaration(route: "c", summary: "", actions: []),
		RouteDeclaration(route: "d", summary: "", actions: [])
	])

	func currentScreen() -> any HeadlessScreen {
		DeferringScreen(route: route, value: value, offered: route == "a" ? actions() : [])
	}

	private func actions() -> [HeadlessAction] {
		[
			HeadlessAction("bump") { [unowned self] _ in
				self.ran.append("bump")
				DispatchQueue.main.async { self.value += 1 }
				return nil
			},
			HeadlessAction("move") { [unowned self] _ in
				self.ran.append("move")
				DispatchQueue.main.async {
					self.value += 1
					self.route = "b"
				}
				return nil
			},
			HeadlessAction("fail") { _ in throw Described() },
			HeadlessAction("fail-plainly") { _ in throw Plain(code: 7) },
			HeadlessAction("open", handler: landing(on: "c", as: "open")),
			HeadlessAction("left", handler: landing(on: "d", as: "left")),
			HeadlessAction("right", handler: landing(on: "d", as: "right")),
			HeadlessAction("refresh", handler: landing(on: "a", as: "refresh"))
		]
	}

	private func landing(on route: Route, as name: String) -> HeadlessAction.Handler {
		{ [unowned self] _ in
			self.ran.append(name)
			self.route = route
			return nil
		}
	}
}

private struct DeferringScreen: HeadlessScreen {
	let route: Route
	let value: Int
	let offered: [HeadlessAction]

	func state() -> JSONValue { ["value": .number(Double(value))] }
	func actions() -> [HeadlessAction] { offered }
}
