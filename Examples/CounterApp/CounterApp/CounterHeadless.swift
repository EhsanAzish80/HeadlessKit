//
//  CounterHeadless.swift
//  CounterApp
//
//  The whole adapter: the app's model as a HeadlessApplication, two screens and a navigation map
//  whose catalog declares every action the screens offer.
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

	/// For a sheet nothing performed: a deep link raises it, and a scenario waits here until the
	/// sheet's own `.task` has counted it. It holds only with live views.
	func waitConditions() -> [WaitCondition] {
		[
			WaitCondition("settings-shown", summary: "The settings sheet's .task has run this many times.",
						  parameters: [ParameterSpec("times", .integer, minimum: 1)]) { [self] arguments in
				settingsShown >= (try arguments.integer("times"))
			}
		]
	}

	var navigationMap: NavigationMap {
		NavigationMap(routes: [
			RouteDeclaration(route: CounterRoute.counter, summary: "The count and its buttons.", actions: CounterScreen.catalog),
			RouteDeclaration(route: CounterRoute.settings, summary: "The step, in a sheet.", actions: SettingsScreen.catalog)
		])
	}
}

extension Counter {
	/// What only the views' own lifecycle callbacks write. No handler below calls those methods:
	/// with live views that would count twice, and without them nothing should count.
	var viewsState: JSONValue {
		["appeared": .bool(hasAppeared), "settingsShown": .number(Double(settingsShown)), "settingsHidden": .number(Double(settingsHidden))]
	}
}

/// What the main view shows, and what its buttons do, calling the same model methods.
struct CounterScreen: HeadlessScreen {
	let counter: Counter
	var route: Route { Route(CounterRoute.counter) }
	func state() -> JSONValue {
		["count": .number(Double(counter.count)), "step": .number(Double(counter.step)), "views": counter.viewsState]
	}

	/// What the screen can offer and how each action can end: the map's catalog for this route.
	static let catalog: [ActionSpec] = [
		ActionSpec("increment", summary: "Add the step."),
		ActionSpec("reset", summary: "Back to zero."),
		ActionSpec("open-settings", summary: "Show the settings.",
				   outcomes: [.route(CounterRoute.settings, when: "Settings is always shown.")])
	]

	func actions() -> [HeadlessAction] {
		[
			HeadlessAction("increment") { [counter] _ in counter.increment(); return nil },
			HeadlessAction("reset") { [counter] _ in counter.reset(); return nil },
			HeadlessAction("open-settings") { [counter] _ in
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
	func state() -> JSONValue { ["step": .number(Double(counter.step)), "views": counter.viewsState] }

	static let catalog: [ActionSpec] = [
		ActionSpec("set-step", summary: "How much increment adds, 1 to 10.",
				   parameters: [ParameterSpec("value", .integer, minimum: Double(Counter.steps.lowerBound), maximum: Double(Counter.steps.upperBound))]),
		ActionSpec("done", summary: "Close the settings.", outcomes: [.route(CounterRoute.counter, when: "Done closes the sheet.")])
	]

	func actions() -> [HeadlessAction] {
		[
			// The session refuses a value outside the declared bounds before this runs.
			HeadlessAction("set-step") { [counter] arguments in
				counter.setStep(try arguments.integer("value"))
				return nil
			},
			HeadlessAction("done") { [counter] _ in
				counter.closeSettings()
				return nil
			}
		]
	}
}
#endif
