//
//  CounterHeadless.swift
//  UIKitCounterApp
//
//  The whole adapter: the app's live view controllers as a HeadlessApplication. The route is read
//  from the controllers on screen, and every action sends what the control sends. No handler waits
//  for UIKit: `HeadlessUIKit.serve` gives the session a settle that does, after each action.
//

#if DEBUG
import HeadlessKit
import HeadlessKitUIKit
import UIKit

enum CounterRoute: String {
	case counter, settings
	case resetConfirm = "counter/reset-confirm"
}

/// A failure of the wiring: the status is `failed`. Not a `HeadlessRefusal`, which says this
/// process must not be served.
struct NotWired: Error, CustomStringConvertible {
	let description = "the window does not show the counter"
}

@MainActor
final class CounterHeadless: HeadlessApplication {
	let navigation: UINavigationController
	let counter: CounterViewController

	init(window: UIWindow) throws {
		guard let navigation = window.rootViewController as? UINavigationController,
			  let counter = navigation.viewControllers.first as? CounterViewController else {
			throw NotWired()
		}
		self.navigation = navigation
		self.counter = counter
	}

	var metadata: [String: JSONValue] { ["app": "uikit-counter"] }

	/// Derived from the controllers on every call, by their types: an alert that is up, then
	/// whatever the navigation stack shows.
	func currentScreen() -> any HeadlessScreen {
		if let alert = navigation.presentedViewController as? UIAlertController, alert.isBeingDismissed == false {
			return ResetConfirmScreen(alert: alert, counter: counter)
		}
		if let settings = navigation.topViewController as? SettingsViewController {
			return SettingsScreen(settings: settings)
		}
		return CounterScreen(counter: counter)
	}

	var navigationMap: NavigationMap {
		NavigationMap(routes: [
			RouteDeclaration(route: CounterRoute.counter, summary: "The count and its buttons.", actions: CounterScreen.catalog),
			RouteDeclaration(route: CounterRoute.resetConfirm, summary: "The alert that confirms a reset.", actions: ResetConfirmScreen.catalog),
			RouteDeclaration(route: CounterRoute.settings, summary: "The step, pushed on the navigation stack.", actions: SettingsScreen.catalog)
		])
	}
}

/// The root controller: its buttons, tapped as a finger taps them.
struct CounterScreen: HeadlessScreen {
	let counter: CounterViewController
	var route: Route { Route(CounterRoute.counter) }
	func state() -> JSONValue {
		[
			"count": .number(Double(counter.counter.count)), "step": .number(Double(counter.counter.step)),
			"label": .string(counter.countLabel.text ?? ""), "finishedAdds": .number(Double(counter.finishedAdds))
		]
	}

	static let catalog: [ActionSpec] = [
		ActionSpec("add", summary: "Tap Add: the count goes up by the step."),
		ActionSpec("reset", summary: "Tap Reset: an alert asks first.",
				   outcomes: [.route(CounterRoute.resetConfirm, when: "The alert is always shown.")]),
		ActionSpec("open-settings", summary: "Tap Settings in the navigation bar.",
				   outcomes: [.route(CounterRoute.settings, when: "Settings is always pushed.")])
	]

	func actions() -> [HeadlessAction] {
		[
			HeadlessAction("add") { [counter] _ in
				counter.addButton.sendActions(for: .touchUpInside)
				return nil
			},
			HeadlessAction("reset") { [counter] _ in
				counter.resetButton.sendActions(for: .touchUpInside)
				return nil
			},
			HeadlessAction("open-settings") { [counter] _ in
				guard let item = counter.navigationItem.rightBarButtonItem, let action = item.action else {
					throw HeadlessError(.actionFailed, "the counter has no Settings button")
				}
				UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
				return nil
			}
		]
	}
}

/// The reset alert. UIKit runs an alert button's handler once the alert is gone, so `confirm`
/// does the same: the one handler here that settles in the middle.
struct ResetConfirmScreen: HeadlessScreen {
	let alert: UIAlertController
	let counter: CounterViewController
	var route: Route { Route(CounterRoute.resetConfirm) }
	func state() -> JSONValue { ["title": .string(alert.title ?? ""), "count": .number(Double(counter.counter.count))] }

	static let catalog: [ActionSpec] = [
		ActionSpec("confirm", summary: "Tap Reset: back to zero.", outcomes: [.route(CounterRoute.counter, when: "The alert closes.")]),
		ActionSpec("cancel", summary: "Tap Cancel: the count stays.", outcomes: [.route(CounterRoute.counter, when: "The alert closes.")])
	]

	func actions() -> [HeadlessAction] {
		[
			HeadlessAction("confirm") { [alert, counter] _ in
				alert.dismiss(animated: true)
				try await HeadlessUIKit.settle()
				counter.confirmReset()
				return nil
			},
			HeadlessAction("cancel") { [alert] _ in
				alert.dismiss(animated: true)
				return nil
			}
		]
	}
}

/// The pushed settings: its stepper, and the way back.
struct SettingsScreen: HeadlessScreen {
	let settings: SettingsViewController
	var route: Route { Route(CounterRoute.settings) }
	func state() -> JSONValue { ["step": .number(Double(settings.counter.step))] }

	static let catalog: [ActionSpec] = [
		ActionSpec("set-step", summary: "How much Add adds, 1 to 10.",
				   parameters: [ParameterSpec("value", .integer, minimum: Double(Counter.steps.lowerBound), maximum: Double(Counter.steps.upperBound))]),
		ActionSpec("back", summary: "Go back to the counter.", outcomes: [.route(CounterRoute.counter, when: "The settings are popped.")])
	]

	func actions() -> [HeadlessAction] {
		[
			// The session refuses a value outside the declared bounds before this runs.
			HeadlessAction("set-step") { [settings] arguments in
				settings.stepper.value = Double(try arguments.integer("value"))
				settings.stepper.sendActions(for: .valueChanged)
				return nil
			},
			HeadlessAction("back") { [settings] _ in
				settings.navigationController?.popViewController(animated: true)
				return nil
			}
		]
	}
}
#endif
