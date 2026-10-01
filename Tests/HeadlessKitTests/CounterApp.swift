//
//  CounterApp.swift
//  HeadlessKitTests
//

import Foundation
import HeadlessKit

/// A minimal adopter: a counter with a drawer. Small enough to reason about, but with every shape
/// the session must handle — transitions, typed parameters, async effects, failures, ambiguity.
@MainActor
final class CounterApp: HeadlessApplication {

	var count = 0
	var isDrawerOpen = false
	/// Transitions the app actually took, in order.
	var performed: [String] = []

	var metadata: [String: JSONValue] { ["app": "counter"] }

	/// The declaration a test can replace — with `.empty` for an app that declares none.
	var navigationMap = CounterApp.declaredMap

	/// Every real move of the app, as a catalog. `about` is declared as `broken-transition`'s
	/// target, so the session still reaches — and fails — the arrival check; `settings` and
	/// `profile` exist but this fake never shows them.
	static let declaredMap = NavigationMap(routes: [
		RouteDeclaration(route: "home", summary: "The counter.", actions: HomeScreen.catalog),
		RouteDeclaration(route: "drawer", summary: "The drawer.", actions: DrawerScreen.catalog),
		RouteDeclaration(route: "settings", summary: "Settings.", actions: []),
		RouteDeclaration(route: "profile", summary: "A profile.", actions: []),
		RouteDeclaration(route: "about", summary: "About the app.", actions: [])
	])

	/// The live action `name` of a screen whose entries are `catalog`: a reference when the app's
	/// map has a catalog, the same spec inline when it has none — so a test can swap in `.empty`,
	/// or a map without a catalog, and the screens still declare their actions in the one valid place.
	func offer(_ name: String, from catalog: [ActionSpec], handler: @escaping HeadlessAction.Handler) -> HeadlessAction {
		if navigationMap.hasCatalog {
			return HeadlessAction(name, handler: handler)
		}
		guard let spec = catalog.first(where: { $0.name == name }) else {
			preconditionFailure("'\(name)' has no entry in its screen's catalog")
		}
		return HeadlessAction(name, summary: spec.summary, parameters: spec.parameters, outcomes: spec.outcomes ?? [], handler: handler)
	}

	func currentScreen() -> any HeadlessScreen {
		isDrawerOpen ? DrawerScreen(app: self) : HomeScreen(app: self)
	}

	/// Context members a test adds, as an app reports state the fake does not model.
	var extraContext: [String: JSONValue] = [:]

	func context() -> JSONValue {
		.object(["count": .number(Double(count)), "drawerOpen": .bool(isDrawerOpen)].merging(extraContext) { _, extra in extra })
	}

	func waitConditions() -> [WaitCondition] {
		[
			WaitCondition(
				"count-at-least",
				summary: "The count reached a value.",
				parameters: [ParameterSpec("value", .integer)]
			) { [unowned self] arguments in
				self.count >= (try arguments.integer("value"))
			}
		]
	}
}

struct TestFailure: Error, CustomStringConvertible {
	var description: String { "the fake action failed" }
}

@MainActor
struct HomeScreen: HeadlessScreen {

	let app: CounterApp

	var route: Route { "home" }

	func state() -> JSONValue {
		["count": .number(Double(app.count))]
	}

	static let catalog: [ActionSpec] = [
		ActionSpec("open-drawer", summary: "Open the drawer.", outcomes: [.route("drawer", when: "Always.")]),
		ActionSpec("increment", summary: "Add to the count.", parameters: [ParameterSpec("by", .integer, required: false)]),
		ActionSpec("increment-later", summary: "Add one after a delay."),
		ActionSpec("increment-slowly", summary: "Add one, taking a while."),
		ActionSpec("broken-transition", summary: "Claims to open About.", outcomes: [.route("about", when: "Always.")]),
		ActionSpec("reject", summary: "Fails with a coded error."),
		ActionSpec("crash", summary: "Fails with an arbitrary error."),
		ActionSpec("rename", summary: "Takes typed parameters.", parameters: [
			ParameterSpec("name", .string),
			ParameterSpec("loud", .boolean, required: false),
			ParameterSpec("weight", .number, required: false)
		])
	]

	func actions() -> [HeadlessAction] {
		func offer(_ name: String, handler: @escaping HeadlessAction.Handler) -> HeadlessAction {
			app.offer(name, from: Self.catalog, handler: handler)
		}
		return [
			offer("open-drawer") { [app] _ in
				app.performed.append("open-drawer")
				app.isDrawerOpen = true
				return nil
			},
			offer("increment") { [app] arguments in
				let step = arguments["by"] == nil ? 1 : try arguments.integer("by")
				app.count += step
				return ["count": .number(Double(app.count))]
			},
			// Completes its effect later, as a model load does.
			offer("increment-later") { [app] _ in
				Task { @MainActor in
					do {
						try await Task.sleep(for: .milliseconds(60))
					} catch {
						return // Cancelled with the test; nothing to add.
					}
					app.count += 1
				}
				return nil
			},
			// Awaits its own effect before returning, as the rule for handlers requires.
			offer("increment-slowly") { [app] _ in
				try await Task.sleep(for: .milliseconds(60))
				app.count += 1
				return nil
			},
			// Declares a transition it never makes: the drift the session must refuse to hide.
			offer("broken-transition") { _ in
				nil
			},
			offer("reject") { _ in
				throw HeadlessError(.invalidArgument, "not today")
			},
			offer("crash") { _ in
				throw TestFailure()
			},
			offer("rename") { arguments in
				["name": .string(try arguments.string("name")), "arguments": .object(arguments.values)]
			}
		]
	}
}

@MainActor
struct DrawerScreen: HeadlessScreen {

	let app: CounterApp

	var route: Route { "drawer" }

	static let catalog: [ActionSpec] = [
		ActionSpec("close", summary: "Close the drawer.", outcomes: [.route("home", when: "Always.")]),
		// Two ways to one place: `goto settings` must refuse to pick one.
		ActionSpec("settings-from-header", summary: "", outcomes: [.route("settings", when: "Always.")]),
		ActionSpec("settings-from-footer", summary: "", outcomes: [.route("settings", when: "Always.")]),
		ActionSpec("profile", summary: "", parameters: [ParameterSpec("id", .string)],
				   outcomes: [.route("profile", when: "Given a profile id.")])
	]

	func actions() -> [HeadlessAction] {
		func offer(_ name: String, handler: @escaping HeadlessAction.Handler) -> HeadlessAction {
			app.offer(name, from: Self.catalog, handler: handler)
		}
		return [
			offer("close") { [app] _ in
				app.isDrawerOpen = false
				return nil
			},
			offer("settings-from-header") { _ in nil },
			offer("settings-from-footer") { _ in nil },
			offer("profile") { _ in nil }
		]
	}
}
