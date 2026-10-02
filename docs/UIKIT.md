# Adopt in a UIKit app

A UIKit app keeps its views. A headless launch shows the same window and the same view
controllers, and the adapter drives them through what their controls call. Nothing is replaced,
so no navigation state has to move into a model: the adapter reads the route from the controllers
on screen.

This differs from SwiftUI's `.headless`, which removes the views unless the launch passes
`-headlessViews live` (README, "Keep the views"). The README's "views do not run"
rule, and its advice to move navigation into a model, are for `.headless` only.

`Examples/UIKitCounterApp` is the worked example: a navigation stack, a pushed screen, an alert, a
bar button and a stepper, in 150 lines of adapter. Run it from the kit's root with
`scripts/check-example.sh UIKitCounterApp`; it needs Xcode and an iOS Simulator runtime.

This page covers what differs for UIKit: linking, serving, routes, actions and settling. The
adapter itself (`HeadlessApplication`, screens, actions; all on the main actor), `headless.json`,
scenarios and `headless test` are the same as for SwiftUI: see the README's
[Quick start](../README.md#quick-start), steps 3 to 5, and [API.md](API.md).

Everything here compiles only in a configuration that defines `DEBUG`. Write the adapter and the
call below inside `#if DEBUG`; see "Release footprint" in the [README](../README.md).

## Link the products

Link `HeadlessKit` and `HeadlessKitUIKit` to the app target ([Install](../README.md#install)).
Do not link `HeadlessKitUI`: it is the SwiftUI wiring. `HeadlessKitUIKit` is empty where there is
no UIKit, macOS included.

## Start serving

Call `HeadlessUIKit.serve` once the window and its root view controller exist. In an app with a
scene delegate that is `scene(_:willConnectTo:options:)`:

```swift
import UIKit
#if DEBUG
import HeadlessKitUIKit
#endif

func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
	// … make the window and its root view controller, or let the storyboard do it …
	#if DEBUG
	if let window { HeadlessUIKit.serve { try AppHeadless(window: window) } }
	#endif
}
```

`serve` does nothing unless the app was launched with `-interface headless`, so the call stays in
every Debug launch. Its full declaration:

```swift
@MainActor
public static func serve(
	when requested: Bool = HeadlessLaunch.isRequested,
	appMoves: AppMoves? = nil,
	endpointFile: URL = HeadlessEndpoint.defaultFile,
	onStatus: @escaping @MainActor (HeadlessStatus) -> Void = { print($0) },
	application: @escaping @MainActor () throws -> any HeadlessApplication
)
```

It gives a UIKit app what `.headless` gives a SwiftUI one:

- **The server, kept alive.** The first call starts the process's one server, and the kit keeps
  it and your application object until the process ends. A later call, from a second scene,
  starts nothing; the first call's arguments are the ones used.
- **Status.** `onStatus` receives every `HeadlessStatus` change. There is no status view here, so
  the default prints the line (`Headless: listening on 127.0.0.1:52644`), which never contains the
  token. A failed start is printed too, as `Headless: failed, …`.
- **Refusal.** `application` runs at most once, on the main actor, shortly after the call. Throw
  `HeadlessRefusal("…")` from it to refuse serving this process, say against a production
  backend. Any other error it throws, such as a window that does not show what the adapter
  expects, is a failure (`Headless: failed, …`). A refusal or a failure is final for the process.
- **Settling.** The session awaits `HeadlessUIKit.settle()` after each action's handler, so a
  response describes the app once the main-queue work the handler enqueued has run and no view
  controller is in transition. See [Settling](#settling) for what that does not cover.
- `appMoves: nil` takes the launch's `-headlessAppMoves`. `endpointFile` is where the launching
  tool finds the server; an iOS app keeps the default.

The default `when` reads `HeadlessLaunch.isRequested`, so the rules of
[HeadlessLaunch](API.md#headlesslaunch) apply here too: a malformed `-interface`, or headless mode
in an XCTest host, stops the process with the reason.

### When the root arrives later

In a coordinator app the window exists in `scene(_:willConnectTo:options:)`, but its root view
controller is assigned later: after a keychain restore, an async boot, a coordinator's `start()`.
Call `serve` where the window exists, and have the adapter look the root up on every call
instead of requiring it in its initializer:

```swift
func currentScreen() -> any HeadlessScreen {
	guard let navigation = window.rootViewController as? UINavigationController else { return LaunchingScreen() }
	// … derive the screen from `navigation`, as below …
}
```

`LaunchingScreen` is a screen of your own with a route such as `"launching"` and no actions.
Declare the routes the app reaches on its own from it as its app moves in the map, and make
`wait` for the expected route the first step of every scenario.

### Without a scene delegate

An app that has only an app delegate calls `serve` from
`application(_:didFinishLaunchingWithOptions:)`. When the app delegate makes the window itself,
pass it as above. When a storyboard makes it later, the window may not exist yet, so the adapter
reads the app delegate's `window` on every call instead of keeping it:

```swift
#if DEBUG
@MainActor
final class AppHeadless: HeadlessApplication {
	/// Looked up on every call: at launch there may be no window yet. An app without scenes has
	/// its window on the app delegate, not in `connectedScenes`.
	private var root: UIViewController? {
		(UIApplication.shared.delegate?.window ?? nil)?.rootViewController
	}

	func currentScreen() -> any HeadlessScreen {
		guard let navigation = root as? UINavigationController else { return LaunchingScreen() }
		// … derive the screen from `navigation`, as below …
	}
}
#endif
```

`LaunchingScreen` is as in [When the root arrives later](#when-the-root-arrives-later).

## Keep the window attached

Leave the app's window and root view controller as they are. Do not swap the root for an empty
controller to "hide" the UI: `present(_:animated:)` from a controller that is not in a window does
nothing, so an action that shows an alert or a sheet would land on the route it started on and
fail with `undeclaredTransition`. Pushes, pops and table data sources work detached; presentation
does not.

As with any driven app, keep it in the foreground in the Simulator.

## Derive the route from the controllers

`currentScreen()` reads what UIKit shows, on every call. Check a presented controller first, then
the navigation stack, then the selected tab. Tell controllers apart with `as?` casts to their
classes, never by a class-name string: names can be mangled or stripped in a build.

```swift
func currentScreen() -> any HeadlessScreen {
	if let alert = navigation.presentedViewController as? UIAlertController, alert.isBeingDismissed == false {
		return ResetConfirmScreen(alert: alert, counter: counter)
	}
	if let settings = navigation.topViewController as? SettingsViewController {
		return SettingsScreen(settings: settings)
	}
	return CounterScreen(counter: counter)
}
```

- **Navigation stack.** `topViewController` is the screen. It changes at once on a push.
- **Tab bar.** `tabBarController.selectedViewController` is the tab; when it is a
  `UINavigationController`, read its `topViewController` next.
- **Presented controllers.** `presentedViewController`, cast to the class you expect, comes first:
  it covers whatever is under it. An alert or a sheet is a route of its own
  (`counter/reset-confirm`), with the alert's title and message as its state.
- **The `isBeingDismissed` trap.** `presentedViewController` stays set until a dismissal's
  animation ends. Without the `isBeingDismissed == false` check, the route still reads as the alert
  after it was dismissed.
- **Outlets.** A controller that is on the stack may not have loaded its view. Call
  `loadViewIfNeeded()` before reading an outlet or a control:
  `navigation.topViewController?.loadViewIfNeeded()`.

Keep no navigation state of your own in the adapter. Hold the controllers, and read them.

## What an action calls

An action sends what the control sends, so the app's own target-action methods, delegates and
bindings run. Reactive bindings on a control (RxCocoa's `rx.tap`, `rx.text`, `rx.itemDeleted`) observe
these same events.

| The user | The handler calls |
|-|-|
| taps a `UIButton` | `button.sendActions(for: .touchUpInside)` |
| types in a `UITextField` | set `field.text`, then `field.sendActions(for: .editingChanged)`. Setting `text` alone fires nothing. |
| changes a `UIStepper`, `UISwitch` or `UISlider` | set its value, then `sendActions(for: .valueChanged)` |
| taps a `UIBarButtonItem` | `UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)`, with `action` unwrapped from `item.action` |
| follows a storyboard segue | `controller.performSegue(withIdentifier:sender:)`. The segue needs an identifier: add one in the storyboard. |
| taps a table row | `tableView.delegate?.tableView?(tableView, didSelectRowAt: indexPath)` |
| swipes to delete a row | `tableView.dataSource?.tableView?(tableView, commit: .delete, forRowAt: indexPath)` |
| drags a row | `tableView.dataSource?.tableView?(tableView, moveRowAt: from, to: to)` |

The bar button, as the example writes it:

```swift
HeadlessAction("open-settings") { [counter] _ in
	guard let item = counter.navigationItem.rightBarButtonItem, let action = item.action else {
		throw HeadlessError(.actionFailed, "the counter has no Settings button")
	}
	UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
	return nil
}
```

**Availability.** Do not count on `sendActions(for:)` to respect a disabled control. Read the
control and leave the action out of `actions()` when the user could not use it:

```swift
func actions() -> [HeadlessAction] {
	var actions: [HeadlessAction] = []
	if controller.saveButton.isEnabled {
		actions.append(HeadlessAction("save") { [controller] _ in
			controller.saveButton.sendActions(for: .touchUpInside)
			return nil
		})
	}
	return actions
}
```

A client that performs it anyway gets `unknownAction`, as it should. Read `isEditing` the same way
for actions that exist only in a table's edit mode.

**What cannot be called: a `UIAlertAction`'s handler.** UIKit has no public way to run it. Extract
the handler's body into a method that both the alert and the adapter call. UIKit runs an alert
button's handler once the alert is gone, so the adapter does the same: dismiss first, then apply.

```swift
// In the view controller: the alert's button and the adapter both call confirmReset().
alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { [self] _ in confirmReset() })

// In the adapter.
HeadlessAction("confirm") { [alert, counter] _ in
	alert.dismiss(animated: true)
	try await HeadlessUIKit.settle()
	counter.confirmReset()
	return nil
}
```

### Reaching private controls

The examples read `controller.saveButton` as if the adapter could see it. In most apps the
outlets, controls and view models are `private`, and the adapter is another type. Expect to widen
access, and keep it narrow: `private(set)` on the property, or a `#if DEBUG` extension in the
controller's own file that exposes what the adapter needs:

```swift
#if DEBUG
extension LoginViewController {
	var headlessSignInButton: UIButton { signInButton }   // same file, so `private` is in reach
}
#endif
```

The extension changes nothing in Release and leaves the declarations as they are; `private(set)`
is less to write. Either is fine; do not make a control `public` for this.

## Settling

UIKit navigation is not finished when the call that starts it returns. A push sent straight after
a pop may not take effect, and a handler that dispatches to the main queue returns before its effect.
This is true with animations disabled too.

`serve` installs `HeadlessUIKit.settle()` as the session's settle, so handlers do not wait for
UIKit themselves: the session awaits it after each action's handler returns (for `perform`, and
for the action `goto` takes), before it reads where the app landed and what it shows. It is not
awaited when the handler throws.

```swift
@MainActor
public static func settle(in root: UIViewController? = nil, timeout: Duration = .seconds(10)) async throws
```

What it waits for, and nothing else:

- blocks enqueued on the main queue before the call, such as a target-action that hops through
  `DispatchQueue.main.async` or a binding scheduled on the main queue, as
  `HeadlessWait.mainQueueDrained()` does;
- view-controller transitions: a push or a pop, a presentation or a dismissal, a controller moving
  to or from its parent.

What it does not wait for:

- work on a background queue;
- a timer;
- an animation that is not a view-controller transition (`UIView.animate`, a layer animation).

A handler that starts one of those waits for its own named condition with
[`HeadlessWait.until`](API.md#headlesswait).

`settle` returns only after two samples in a row found every controller idle, with one turn of
the main queue between them: what a finished transition's completion enqueued runs in that turn,
and a transition it starts is seen by the second sample. Each sample lays the windows out first,
so a transition that starts on the next layout pass has started.

`root` is the controller whose hierarchy is watched; `nil` is the root view controller of every
window of every connected window scene and, for an app without scenes, of the app delegate's
window. `timeout` bounds the waiting between samples while a controller is in transition, never
the thing waited for: when one is still in transition after it, `settle` throws a `HeadlessError`
with the code `timeout` that names the controller, and the command answers with that error. It
cannot pre-empt work that is blocking the main queue: a turn of the main queue returns only when
that work has run.

**A control that starts a `Task`.** `settle` does not wait for Swift concurrency. When a button's
target is `Task { await viewModel.signIn() }`, `sendActions` returns at once, the main queue is
empty, no controller is in transition, and `settle` reports idle before the task has done
anything. The handler waits for the model's own condition with `HeadlessWait.until`
([API.md](API.md#headlesswait)).

The trap is a condition that is already true. Right after the tap nothing has started, so "not
loading, and an error is shown" still holds from the previous attempt, and the handler returns
the old result. Wait for something this attempt changes: read a counter or a value before the
tap, and wait until it differs and the work is over. `HeadlessWait.untilChanged` is that, in one
call: it reads the value, runs the trigger, and waits until the value differs and `until` holds.

```swift
HeadlessAction("sign-in") { [login] _ in
	guard try await HeadlessWait.untilChanged(
		timeout: .seconds(10),
		{ login.viewModel.attempts },          // a count the view model raises per attempt
		after: { login.signInButton.sendActions(for: .touchUpInside) },
		until: { login.viewModel.isLoading == false }
	) else { throw HeadlessError(.timeout, "sign-in did not finish") }
	return nil
}
```

The value read must belong to this operation and stay changed: a count per attempt, not
`isLoading`, which may go `false → true → false` between two polls and is then never seen to
change. When the model has no such value, add one, or await the model's own async method from
the handler instead of pressing the button. The kit does not find "the tasks this action
started": that would need Task introspection.

**In the middle of a handler.** Call `try await HeadlessUIKit.settle()` yourself when a handler
needs UIKit to finish one step before it takes the next, as `confirm` does above between the
dismissal and the reset.

**Animations.** They may stay enabled; the example runs with them on. In a headless launch,
`UIView.setAnimationsEnabled(false)` makes every transition end sooner, so a run is faster. It is
optional, and it does not remove the need to settle.

**System permission prompts** belong to the system: the adapter cannot see or answer one. For a
service `simctl privacy` knows (location, photos, contacts, calendar, microphone, …), grant it
before the launch with `"privacy": ["location"]` in the launch block, per scenario or for the
whole project ([SCENARIOS.md](SCENARIOS.md#installations-and-launch)), and the prompt never
appears. For one it does not know (notifications, speech), substitute the service that asks, so
a headless launch never raises the prompt.

## Substitute dependencies

Substitute what nobody can answer headless (the network, a clock, a random result, a permission)
before the app builds the objects that use the dependency, and before their first use. That is
`application(_:didFinishLaunchingWithOptions:)`, or `application(_:willFinishLaunchingWithOptions:)`,
when the root view controller's view has not loaded yet. A storyboard app should verify that: a
request the first screen starts in `viewDidLoad` must already meet the substitute.

```swift
func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
	#if DEBUG
	if HeadlessLaunch.isRequested {
		URLProtocol.registerClass(FixtureProtocol.self)
	}
	#endif
	return true
}
```

`HeadlessLaunch` is in `HeadlessKit`. The import needs no guard, since the module is empty in
Release; the use of `HeadlessLaunch` does, as above.

`URLProtocol.registerClass` is the network stub that needs no change in the app: a `URLProtocol`
subclass of yours answers the requests of `URLSession.shared` from fixture files, and the app's
own request and parsing code still runs. A session made with its own `URLSessionConfiguration`
takes the class in `configuration.protocolClasses` instead. Stage the fixture files with the
launch block's `stage` ([docs/SCENARIOS.md](SCENARIOS.md#installations-and-launch)). Inside a
`URLProtocol`, a `URLSession` request's body is in `request.httpBodyStream`; `httpBody` is nil.
Make a request with no fixture fail, so a miss is seen.

Anything else needs a seam in the app: a `static let` that becomes a `static var`, or a closure
the launch replaces.

## When the app has no model layer

The view-free mode, where a status line replaces the UI, needs a model the adapter can call. Many
UIKit apps have none: state lives in outlets, in bindings made in `viewDidLoad`, in a stream owned
by a view controller. Do not rewrite the app to get one. Serve beside the live UI as described
here; no behavior has to move.

An app that does have a model layer can drive it directly from its handlers and still keep the
window: the two styles mix per action.
