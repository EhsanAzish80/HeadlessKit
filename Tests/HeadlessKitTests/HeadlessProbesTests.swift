//
//  HeadlessProbesTests.swift
//  HeadlessKitTests
//

import Foundation
import SwiftUI
import XCTest
import HeadlessKit
@testable import HeadlessKitProbes

/// View probes: a screen served from what mounted views report. The registry is driven directly
/// for the composition rules, and a real window for the modifiers' lifecycle.
@MainActor
final class HeadlessProbesTests: XCTestCase {

	private func box(_ value: JSONValue) -> HeadlessProbeBox {
		let box = HeadlessProbeBox()
		box.read = { value }
		return box
	}

	private func screen(_ application: HeadlessProbeApplication) -> (route: Route, state: JSONValue, actions: [String]) {
		let screen = application.currentScreen()
		return (screen.route, screen.state(), screen.actions().map(\.name))
	}

	// MARK: - Composition

	func testTheLatestRouteOnScreenIsTheCurrentOne() {
		let registry = HeadlessProbeRegistry()
		let application = HeadlessProbeApplication(registry: registry)
		let list = UUID(), sheet = UUID()
		registry.addRoute(list, "list")
		let count = box(3)
		registry.add(count.token, .state(key: "count", box: count))
		XCTAssertEqual(screen(application).route, "list")
		XCTAssertEqual(screen(application).state, ["count": 3])

		// A sheet: its own route and probes replace the list's.
		registry.addRoute(sheet, "settings")
		let step = box(2)
		registry.add(step.token, .state(key: "step", box: step))
		XCTAssertEqual(screen(application).route, "settings")
		XCTAssertEqual(screen(application).state, ["step": 2])

		// Dismissed: the list's probes are back.
		registry.remove(sheet)
		registry.remove(step.token)
		XCTAssertEqual(screen(application).route, "list")
		XCTAssertEqual(screen(application).state, ["count": 3])
	}

	func testAProbeBelongsToTheRouteCurrentWhenItAppeared() {
		let registry = HeadlessProbeRegistry()
		let application = HeadlessProbeApplication(registry: registry)
		// The probe's onAppear first, then its view's route: modifier order does not matter.
		let query = box("a")
		registry.add(query.token, .state(key: "query", box: query))
		registry.addRoute(UUID(), "search")
		XCTAssertEqual(screen(application).route, "search")
		XCTAssertEqual(screen(application).state, ["query": "a"])
	}

	func testProbesUnderNoRouteJoinEveryScreen() {
		let registry = HeadlessProbeRegistry()
		let application = HeadlessProbeApplication(registry: registry)
		let signedIn = box(true)
		registry.add(signedIn.token, .state(key: "signedIn", box: signedIn))
		XCTAssertEqual(screen(application).route, HeadlessProbeApplication.defaultRoute)
		XCTAssertEqual(screen(application).state, ["signedIn": true])
		registry.addRoute(UUID(), "home")
		XCTAssertEqual(screen(application).route, "home")
		XCTAssertEqual(screen(application).state, ["signedIn": true])
	}

	func testWritableStateAndActionsBecomeTypedActions() async throws {
		let registry = HeadlessProbeRegistry()
		var text = "a"
		var submitted = 0
		registry.addRoute(UUID(), "search")
		let query = HeadlessProbeBox()
		query.read = { .string(text) }
		query.write = { text = try $0.string("value") }
		query.kind = .string
		registry.add(query.token, .state(key: "query", box: query))
		let submit = HeadlessProbeBox()
		submit.perform = { submitted += 1 }
		registry.add(submit.token, .action(name: "submit", summary: "Run the search.", leadsTo: [], box: submit))
		let open = HeadlessProbeBox()
		open.perform = {}
		registry.add(open.token, .action(name: "open", summary: "Open the first result.", leadsTo: ["detail"], box: open))

		let driver = InProcessDriver(session: HeadlessSession(application: HeadlessProbeApplication(registry: registry), pollInterval: .milliseconds(5)))
		let state = try await driver.send(.state)
		XCTAssertEqual(state.route, "search")
		XCTAssertEqual(state.actions.map(\.name), ["set-query", "submit", "open"])
		XCTAssertEqual(state.actions.first?.parameters.map(\.kind), [.string])
		XCTAssertEqual(state.actions.last?.outcomes, [.route("detail")])

		let set = try await driver.send(.perform(action: "set-query", arguments: ["value": "hello"]))
		XCTAssertTrue(set.ok, "\(String(describing: set.error))")
		XCTAssertEqual(text, "hello")
		XCTAssertEqual(set.state.value(at: "/query"), "hello")

		let ran = try await driver.send(.perform(action: "submit", arguments: [:]))
		XCTAssertTrue(ran.ok, "\(String(describing: ran.error))")
		XCTAssertEqual(submitted, 1)
	}

	func testAnActionWhoseViewHasGoneFails() async throws {
		let registry = HeadlessProbeRegistry()
		registry.addRoute(UUID(), "list")
		let delete = HeadlessProbeBox()
		delete.perform = {}
		registry.add(delete.token, .action(name: "delete", summary: "Delete.", leadsTo: [], box: delete))
		let screen = HeadlessProbeApplication(registry: registry).currentScreen()
		registry.remove(delete.token)
		let handler = try XCTUnwrap(screen.actions().first { $0.name == "delete" }).handler
		do {
			_ = try await handler(Arguments())
			XCTFail("ran an action that is no longer on screen")
		} catch let error as HeadlessError {
			XCTAssertEqual(error.code, .invalidArgument)
		}
	}

	// MARK: - With an adapter

	final class Adapter: HeadlessApplication {
		var route: Route = "list"
		func currentScreen() -> any HeadlessScreen { Screen(route: route) }

		struct Screen: HeadlessScreen {
			let route: Route
			func state() -> JSONValue { ["count": 1, "source": "adapter"] }
			func actions() -> [HeadlessAction] {
				[
					HeadlessAction("refresh", summary: "Reload.") { _ in nil },
					HeadlessAction("submit", summary: "The adapter's submit.") { _ in nil }
				]
			}
		}
	}

	func testTheAdapterIsServedWhenNoProbeIsOnScreen() {
		let application = HeadlessProbeApplication(registry: HeadlessProbeRegistry(), fallback: Adapter())
		XCTAssertEqual(screen(application).route, "list")
		XCTAssertEqual(screen(application).actions, ["refresh", "submit"])
	}

	func testProbesMergeIntoTheAdaptersScreenOnTheSameRoute() {
		let registry = HeadlessProbeRegistry()
		let adapter = Adapter()
		let application = HeadlessProbeApplication(registry: registry, fallback: adapter)
		registry.addRoute(UUID(), "list")
		let source = box("probe")
		registry.add(source.token, .state(key: "source", box: source))
		let submit = HeadlessProbeBox()
		submit.perform = {}
		registry.add(submit.token, .action(name: "submit", summary: "The view's submit.", leadsTo: [], box: submit))

		XCTAssertEqual(screen(application).state, ["count": 1, "source": "probe"], "a probe wins on a key")
		XCTAssertEqual(screen(application).actions, ["refresh", "submit"], "one action per name, the probe's")

		// The adapter elsewhere: the probes' route alone.
		adapter.route = "settings"
		XCTAssertEqual(screen(application).route, "list")
		XCTAssertEqual(screen(application).state, ["source": "probe"])
		XCTAssertEqual(screen(application).actions, ["submit"])
		XCTAssertEqual(application.metadata["probes"], true)
	}

	// MARK: - Mounted

	#if canImport(AppKit)
	struct SearchView: View {
		@State var query = "a"

		var body: some View {
			Text(verbatim: query)
				.headlessRoute("probe-search")
				.headlessState("query", $query)
				.headlessState("length", query.count)
				.headlessAction("clear", summary: "Clear the query.") { query = "" }
		}
	}

	/// The modifiers on a real view: they report on appear, a write reaches the view's @State, a
	/// value follows the view's next body, and the view's probes leave with it.
	func testMountedViewsReportTheirStateAndActions() async throws {
		let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: SearchView())
		window.orderFront(nil)

		let registry = HeadlessProbeRegistry.shared
		let mounted = try await HeadlessWait.until(timeout: .seconds(10)) { registry.currentRoute == "probe-search" }
		XCTAssertTrue(mounted, "the route never appeared")
		let driver = InProcessDriver(session: HeadlessSession(application: HeadlessProbeApplication(), pollInterval: .milliseconds(5)))

		let first = try await driver.send(.state)
		XCTAssertEqual(first.route, "probe-search")
		XCTAssertEqual(first.state, ["query": "a", "length": 1])
		XCTAssertEqual(Set(first.actions.map(\.name)), ["set-query", "clear"])

		let set = try await driver.send(.perform(action: "set-query", arguments: ["value": "hello"]))
		XCTAssertTrue(set.ok, "\(String(describing: set.error))")
		let followed = try await HeadlessWait.until(timeout: .seconds(10)) {
			HeadlessProbeApplication().currentScreen().state() == ["query": "hello", "length": 5]
		}
		XCTAssertTrue(followed, "the length probe did not follow the view's next body")

		let cleared = try await driver.send(.perform(action: "clear", arguments: [:]))
		XCTAssertTrue(cleared.ok, "\(String(describing: cleared.error))")
		let empty = try await HeadlessWait.until(timeout: .seconds(10)) {
			HeadlessProbeApplication().currentScreen().state() == ["query": "", "length": 0]
		}
		XCTAssertTrue(empty)

		window.contentView = nil
		window.close()
		let gone = try await HeadlessWait.until(timeout: .seconds(10)) { registry.currentRoute == nil }
		XCTAssertTrue(gone, "the probes stayed after the view left")
	}
	#endif
}
