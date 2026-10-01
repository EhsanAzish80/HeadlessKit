//
//  CounterHeadless.swift
//  CounterApp
//
//  The whole adapter: the app's model as a HeadlessApplication, two screens and a navigation map.
//

#if DEBUG
import HeadlessKit

enum CounterRoute: String { case counter, settings }

extension Counter: HeadlessApplication {
	var metadata: [String: JSONValue] { ["app": "counter"] }

	/// Derived from the model on every call: the sheet's flag decides the screen.
	func currentScreen() -> any HeadlessScreen {
		isShowingSettings ? SettingsScreen(counter: self) : CounterScreen(counter: self)
	}

	var navigationMap: NavigationMap {
		NavigationMap(routes: [
			RouteDeclaration(route: CounterRoute.counter, summary: "The count and its buttons.", transitions: [
				TransitionDeclaration(action: "open-settings", to: CounterRoute.settings, condition: "Settings is always shown.")
			]),
			RouteDeclaration(route: CounterRoute.settings, summary: "The step, in a sheet.", transitions: [
				TransitionDeclaration(action: "done", to: CounterRoute.counter, condition: "Done closes the sheet.")
			])
		])
	}
}

/// What the main view shows, and what its buttons do, calling the same model methods.
struct CounterScreen: HeadlessScreen {
	let counter: Counter
	var route: Route { Route(CounterRoute.counter) }
	func state() -> JSONValue { ["count": .number(Double(counter.count)), "step": .number(Double(counter.step))] }

	func actions() -> [HeadlessAction] {
		[
			HeadlessAction("increment", summary: "Add the step.") { [counter] _ in counter.increment(); return nil },
			HeadlessAction("reset", summary: "Back to zero.") { [counter] _ in counter.reset(); return nil },
			HeadlessAction("open-settings", summary: "Show the settings.", navigatesTo: CounterRoute.settings) { [counter] _ in
				counter.openSettings()
				return nil
			}
		]
	}
}

/// The settings sheet: its stepper and its Done button.
struct SettingsScreen: HeadlessScreen {
	let counter: Counter
	var route: Route { Route(CounterRoute.settings) }
	func state() -> JSONValue { ["step": .number(Double(counter.step))] }

	func actions() -> [HeadlessAction] {
		[
			HeadlessAction("set-step", summary: "How much increment adds, 1 to 10.",
						   parameters: [ParameterSpec("value", .integer)]) { [counter] arguments in
				let value = try arguments.integer("value")
				guard Counter.steps.contains(value) else {
					throw HeadlessError(.invalidArgument, "'value' must be 1 to 10, got \(value)")
				}
				counter.setStep(value)
				return nil
			},
			HeadlessAction("done", summary: "Close the settings.", navigatesTo: CounterRoute.counter) { [counter] _ in
				counter.closeSettings()
				return nil
			}
		]
	}
}
#endif
