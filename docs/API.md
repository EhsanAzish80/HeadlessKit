# HeadlessKit adapter API

The Swift API an app uses to be driven headless, and the parts of the transport and the launch an
app or a test touches. The examples come from `Examples/CounterApp`: a counter with a Settings
sheet, two routes, a parameterized action and a navigation map. `docs/SCENARIOS.md` covers the
scenario files that drive it.

Everything here compiles only in a configuration that defines `DEBUG` (or with the `HeadlessHost`
trait); see "Release footprint" in the README. Write the adapter inside `#if DEBUG`.

## HeadlessApplication

The app as the session drives it. `@MainActor` and `AnyObject`: a class, read on the main actor.

| Requirement | Default | Read |
|-|-|-|
| `func currentScreen() -> any HeadlessScreen` | required | For every response, and after every action. |
| `var metadata: [String: JSONValue]` | `[:]` | Once, in the handshake. `headless up` prints it. |
| `func context() -> JSONValue` | `{}` | For every response, as its `context`. |
| `func waitConditions() -> [WaitCondition]` | `[]` | For every `wait` and `help`. |
| `var navigationMap: NavigationMap` | `.empty` | In the handshake, and by `goto`, `wait route`, `map` and every action's landing check. |

`currentScreen()` derives the screen from the app's own state on every call. Keep no separate
navigation stack in the adapter: it would drift from the app. Views do not run in headless mode,
so every navigation fact the adapter reads (a selected tab, a navigation path, a sheet's flag) must
live in a model, not in a view's `@State`. CounterApp keeps its sheet's flag in the model, and the
view binds to it:

```swift
@MainActor @Observable
final class Counter {
	private(set) var count = 0
	private(set) var step = 1
	var isShowingSettings = false
	// increment(), reset(), setStep(_:), openSettings(), closeSettings()
}

extension Counter: HeadlessApplication {
	var metadata: [String: JSONValue] { ["app": "counter"] }

	func currentScreen() -> any HeadlessScreen {
		isShowingSettings ? SettingsScreen(counter: self) : CounterScreen(counter: self)
	}
}
```

The conformance need not be on a model. When the app's state spans several objects, write a
separate `@MainActor final class` that holds them and conforms; the `.headless { … }` closure
returns it.

`metadata` and `navigationMap` hold for a whole connection: do not change them while a client is
connected. Put nothing secret in `metadata`, `state()` or `context()`: they leave the app as
plain JSON.

## HeadlessScreen

One screen as a client sees it. `@MainActor`.

| Requirement | Default |
|-|-|
| `var route: Route` | required |
| `func state() -> JSONValue` | `{}` |
| `func actions() -> [HeadlessAction]` | required |

`route` names the screen. `Route` is a string: a literal (`"settings"`), `Route("settings")`, or
`Route(CounterRoute.settings)` for any `RawRepresentable<String>`, such as a `String`-backed enum.

`state()` is what the screen shows, with a stable shape so a scenario can address it by JSON
pointer (`/state/count`). Leave out images and secrets.

`actions()` lists what a user could do here now. An action the UI would disable is absent, not
present and failing.

```swift
enum CounterRoute: String { case counter, settings }

struct SettingsScreen: HeadlessScreen {
	let counter: Counter
	var route: Route { Route(CounterRoute.settings) }
	func state() -> JSONValue { ["step": .number(Double(counter.step))] }
	func actions() -> [HeadlessAction] { … }
}
```

`JSONValue` is an enum (`.string`, `.number`, `.bool`, `.array`, `.object`, `.null`) that takes
literals: `["count": 3, "name": "a", "items": []]`. A number is a `Double`; `.number(Double(n))`
wraps an `Int`. Its accessors (`stringValue`, `numberValue`, `intValue`, `boolValue`,
`arrayValue`, `objectValue`) are `nil` for another kind, and `value(at:)` reads a JSON pointer.

## HeadlessAction

```swift
HeadlessAction(_ name: String, summary: String, parameters: [ParameterSpec] = [],
	navigatesTo: Route? = nil, handler: @escaping Handler)
// Handler = @MainActor @Sendable (Arguments) async throws -> JSONValue?
```

`navigatesTo:` also takes a `RawRepresentable<String>`, such as `CounterRoute.settings`. It
declares that the action moves to that route; see [Navigation in 1.0.0-rc.2](#navigation-in-100-rc2).

The handler calls the same model methods the view calls for this action, and returns once their
effect has completed. When the effect is asynchronous, await it: a readiness signal, never a
duration. `HeadlessWait.until(timeout:pollInterval:_:)` polls a condition on the main actor and
returns `false` on timeout, for a handler that has nothing better to await. The response is built
after the handler returns, so its `state` is the state after the action.

What the handler returns lands in the response's `result`; `nil` leaves `result` out. Throwing
fails the command (see [Errors](#errors)), and the effect the handler already had stays.

```swift
HeadlessAction("set-step", summary: "How much increment adds, 1 to 10.",
			   parameters: [ParameterSpec("value", .integer)]) { [counter] arguments in
	let value = try arguments.integer("value")
	guard Counter.steps.contains(value) else {
		throw HeadlessError(.invalidArgument, "'value' must be 1 to 10, got \(value)")
	}
	counter.setStep(value)
	return nil
}
```

A handler that creates something can return its identity, for a scenario to capture:
`return ["id": .string(order.id)]` puts it at `/result/id`.

`ActionSpec` is what a client sees of an action: `name`, `summary`, `parameters` and
`navigatesTo`, never the handler.

## ParameterSpec

```swift
ParameterSpec(_ name: String, _ kind: Kind, required: Bool = true, summary: String = "")
```

On the wire a parameter is `{"name", "type", "required", "summary"}`. The session checks every
argument against the action's parameters before the handler runs: an unknown name, a missing
required value, or a value of the wrong JSON type fails with `invalidArgument`, and the handler
never sees it. A JSON `null` counts as absent. Types are strict; nothing is converted:

| Kind | Accepts |
|-|-|
| `.string` | a JSON string; `7` is refused |
| `.integer` | a JSON number with no fractional part; `"3"` and `2.5` are refused |
| `.number` | a finite JSON number |
| `.boolean` | `true` or `false` |

A kind does not express a range or a set of values. Check those in the handler and throw
`invalidArgument`, and say the allowed values in `summary`.

`headless exec perform set-step value=3` reads the current screen's parameters first and converts
`3` to the declared kind, so the command line can type text; a scenario writes JSON values.

## Arguments

The validated arguments of one action or wait.

| Accessor | Missing value | Value of another kind |
|-|-|-|
| `string(_:)` | throws `invalidArgument` | throws `invalidArgument` |
| `integer(_:)` | throws `invalidArgument` | throws `invalidArgument`, also for `2.5` |
| `number(_:)` | throws `invalidArgument` | throws `invalidArgument` |
| `boolean(_:)` | throws `invalidArgument` | throws `invalidArgument` |
| `subscript(name:)`, `arguments["name"]` | `nil` | the raw `JSONValue` |
| `values` | not a key | the raw `JSONValue` |

For a declared parameter the session has already checked presence and type, so a typed accessor
only throws for an optional parameter the client left out, or for a name the action does not
declare. For an optional parameter, read `arguments["name"]` and handle `nil`. Thrown from the
handler, the accessor's `invalidArgument` reaches the client as is.

## Errors

A failed command still answers with the whole current screen, plus `ok: false` and
`error: {"code", "message"}`. `HeadlessError(_ code: Code, _ message: String)` is that error.
`Code` is an open set: a client accepts a code it does not know.

| Code | Sent by | When |
|-|-|-|
| `malformedRequest` | the transport | The first line is not a hello, or a line is longer than 4 MiB: in the hello's error line, then the connection closes. A request line that cannot be read: a response, with its `id` when one can be read, and the connection stays. |
| `unknownCommand` | the server, reading the request | A readable request names a command this build does not have. A response; the connection stays. |
| `unknownAction` | the session | `perform` names an action the current screen does not offer now. |
| `unknownCondition` | the session | `wait` names a condition neither the app nor the built-in `route` defines. |
| `unreachable` | the session | `goto`: no offered action, or several, has that `navigatesTo`, or the one that does has a required parameter. |
| `invalidArgument` | the session, `Arguments`, a handler | An argument the parameters refuse; a `wait` timeout that is not positive or exceeds 600 s; a route the navigation map does not declare, in `goto` or `wait route`; a handler refusing a value. |
| `actionFailed` | the session | A handler or a wait condition threw an error that is not a `HeadlessError`. The message is `String(describing: error)`. |
| `undeclaredTransition` | the session | An action's handler returned and the app landed on a route the action does not declare. |
| `invalidDeclaration` | the session | The adapter's declaration is wrong: the navigation map has problems, a live action's spec is not where the map says it must be or does not resolve, or a wait condition's parameters are invalid. Refused before any handler runs. |
| `timeout` | the session | A `wait` condition did not hold within the timeout. |
| `unauthorized` | the transport | A wrong token, or no hello within the handshake timeout (10 s by default). In the hello's error line, then the connection closes. |
| `protocolMismatch` | the transport | The client's protocol version is not the server's. In the hello's error line, then the connection closes. |
| `busy` | the transport | Another client is connected: one controller at a time. In the hello's error line, then the connection closes. |

A handler throws a `HeadlessError` to choose the code, and the client receives it unchanged.
Usually that is `invalidArgument`: the input is refused and nothing happened. Any other error a
handler throws becomes `actionFailed`. Throw neither a transport code nor `undeclaredTransition`:
the client would read it as something the kit detected.

## context() and metadata

`context()` is app-wide state that belongs to no single screen, such as the signed-in account or a
banner. It is read for every response and sent as `context`, so `/context/…` works in every step.

`metadata` describes the process: build, environment, launch options. It is sent once, in the
handshake, and `headless up` prints it with the device, the endpoint, the protocol version and
the number of declared routes. A launcher's `HeadlessProject.accept` can refuse a handshake by
it.

## Wait conditions

```swift
WaitCondition(_ name: String, summary: String, parameters: [ParameterSpec] = [],
	isSatisfied: @escaping @MainActor @Sendable (Arguments) throws -> Bool)
```

A condition is a named state a client can wait for: "the list finished loading", "the save reached
disk". `wait` evaluates it every 50 ms until it holds or the timeout passes. The default timeout
is 30 s, a request may set its own, and none may exceed 600 s. When it does not hold in time, the
response is `timeout`. Its arguments are checked like an action's. A wait runs no handler, so its
response has no `execution`.

The built-in condition `route`, with one string parameter `route`, holds when the current screen
has that route: `wait route route=settings` on the command line,
`{"wait": {"condition": "route", "arguments": {"route": "settings"}}}` in a scenario. With a
navigation map, a route the map does not declare is refused at once with `invalidArgument`
rather than waited out.

## Responses and execution

Every command answers with the whole current screen, so a client never needs a second round trip:

| Field | Meaning |
|-|-|
| `id` | The request's id. |
| `ok` | `true` when there is no `error`. |
| `route` | Where the app is after the command: for an action, where it landed. |
| `state`, `actions`, `context` | The current screen's state, its actions' specs, and the app's context. |
| `result` | What the handler returned, or the result of `help` or `map`; absent when there is none. |
| `error` | `{"code", "message"}` when the command failed. |
| `execution` | The handler that ran, when one did: `{"action", "origin", "milliseconds"}`. |

`execution.action` is the action that ran; for `goto`, the action it took. `origin` is the route it
ran on, so `origin` and `route` together say where it went. `milliseconds` times the handler's
await only, rounded, including any readiness it awaited. `execution` is present when the handler
failed too. It is absent when no handler ran: `state`, `help`, `map`, `wait`, a `goto` to the
route the app is already on, and a `perform` refused before its handler (`unknownAction`, an
argument the parameters refuse).

The commands, as `Command` in Swift and on the wire: `help` (the commands, the protocol version
and the wait conditions), `state` (the wire word `actions` is the same command), `map`,
`perform` (`action`, `arguments`), `goto` (`route`) and `wait` (`condition`, `arguments`,
`timeout` in seconds).

## Serving it: HeadlessKitUI

```swift
import SwiftUI
import HeadlessKitUI   // no #if needed: in Release the module is empty

WindowGroup {
	#if DEBUG
	CounterView(counter: counter)
		.headless { counter }
	#else
	CounterView(counter: counter)
	#endif
}
```

`.headless(when:endpointFile:onStatus:application:)` returns the view unchanged, or, when `when`
is true, a `HeadlessServerView` in its place. `when` defaults to `HeadlessLaunch.isRequested`.
Apply it where the application's objects are in reach: when a model lives in the SwiftUI
environment (a SwiftData `ModelContext`, an `@Environment` object), put the modifier inside the
view that reads it, not on the `WindowGroup`.

`HeadlessServerView(appMoves:endpointFile:onStatus:application:)` is the same thing as a view, for
an app with a separate headless `App`. `appMoves` defaults to the launch's `-headlessAppMoves`.

- `application` runs once, on the main actor, when the server starts. Throw `HeadlessRefusal(_:)`
  from it to refuse serving, for example against a production backend.
- `endpointFile` is where the server publishes `{host, port, token}`; by default
  `HeadlessEndpoint.defaultFile`, `Headless/endpoint.json` in Application Support. An iOS app
  keeps the default. An unsandboxed Mac app passes its own file.
- `onStatus` receives every status change, for the app's own logging.
- The server belongs to the process: it starts the first time the view appears and runs until the
  process ends. A second window shows the same status. The first view's arguments are the ones
  used.

`HeadlessStatus` is what the view shows, one line:

| Case | Meaning |
|-|-|
| `.starting` | The server is starting. |
| `.listening(HeadlessEndpoint)` | Serving. The line names host and port, never the token. |
| `.refused(String)` | `application` threw a `HeadlessRefusal`. Final. |
| `.failed(String)` | `application` threw another error, the server did not start, or it stopped after listening. Final. |

## HeadlessServer

The loopback JSON Lines server `HeadlessServerView` runs, for an app that serves without SwiftUI:

```swift
let server = HeadlessServer(
	session: HeadlessSession(application: counter, appMoves: HeadlessLaunch.current.appMoves),
	endpointFile: HeadlessEndpoint.defaultFile,
	onTermination: { error in log("headless server stopped: \(error)") }
)
let endpoint = try await server.start()
```

`start()` binds an ephemeral port on 127.0.0.1, publishes the endpoint file (readable only by its
owner) and returns the endpoint; concurrent and repeated calls share one listener. `stop()` closes
every connection and removes the file. `onTermination` is called at most once per listener, when a
listener that was ready fails or the system cancels it; by then the server has stopped, its
connections are closed and the endpoint file is removed. It is not called for `stop()`, and
nothing is retried. `HeadlessServerView` reports it as `.failed`.

`HeadlessSession(application:defaultWaitTimeout:pollInterval:appMoves:)` runs the commands, one
at a time; the defaults are 30 s, 50 ms and `.oneHop`.

## HeadlessLaunch

How the process was launched, read from its arguments:

- `-interface headless` asks for headless mode; `-interface ui`, or none, is the UI. The last one
  wins.
- `-headlessAppMoves oneHop|off` sets `AppMoves`, read only in headless mode; absent is `oneHop`.

| Member | Meaning |
|-|-|
| `HeadlessLaunch.current` | This process's launch, read once. A malformed `-interface` or `-headlessAppMoves`, or headless mode in an XCTest host, stops the process with the reason (`fatalError`): a run on a misread configuration would pass or fail for the wrong reason. |
| `HeadlessLaunch.isRequested` | `current.isRequested`: whether this process runs headless. |
| `isRequested`, `appMoves` | The launch's two facts. |
| `arguments` | The launch arguments that ask for this launch, as a host passes them; `[]` for a UI launch. |
| `init(arguments:environment:)` | Reads a launch, throwing `HeadlessRefusal` where `current` stops. |

Use `HeadlessLaunch.isRequested` to substitute what nobody can answer headless, such as a system
permission prompt, a clock the adapter must control, or a backend: under `#if DEBUG`, in the
`App`'s `init`, before the models are built.

## Driving it in-process: InProcessDriver

`InProcessDriver(session:)` drives a session in the same process, with no transport, for a unit
test of the adapter:

```swift
@MainActor
func testStepIsRefusedOutsideItsRange() async throws {
	let driver = InProcessDriver(session: HeadlessSession(application: Counter()))
	_ = try await driver.send(.goto("settings"))
	let refused = try await driver.send(.perform(action: "set-step", arguments: ["value": 0]))
	XCTAssertEqual(refused.error?.code, .invalidArgument)
	let set = try await driver.send(.perform(action: "set-step", arguments: ["value": 3]))
	XCTAssertEqual(set.state.value(at: "/step"), 3)
}
```

`send(_:)` throws only when the app cannot be reached; a refused command is a `Response` whose
`error` is set. `HeadlessClient` (`HeadlessKitTransport`) is the same `HeadlessDriving` over the
socket: `connect()`, `send(_:)`, `close()`. A `ScenarioRunner` takes an `InstallationLauncher`
that returns either.

## Navigation in 1.0.0-rc.2

This section describes navigation as 1.0.0-rc.2 implements it. The next release replaces it with a
different model of moves (aiarcheology#1017); expect this section to change.

### Declaring moves

- **`navigatesTo`** on a `HeadlessAction` is a single route: the action moves there when it
  succeeds. It is what `goto` uses, and what the landing check holds the action to.
- **`NavigationMap`** declares every route and the transitions possible between them:
  `NavigationMap(routes: [RouteDeclaration])`. A `RouteDeclaration(route:summary:transitions:)`
  lists its `TransitionDeclaration(action:to:condition:)`s. `action` is the action that takes the
  edge, or `nil` for a move the app makes on its own (launching to home once loaded, a prompt it
  raises). `condition` is one line saying when the edge applies. Both take `Route` or a
  `RawRepresentable<String>`.

```swift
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
```

A non-empty map also makes `goto` and `wait route` refuse a route it does not declare
(`invalidArgument`), sends the route names in the handshake so a scenario run checks its routes
before its first step, and fills the `map` command's result. Without a map, `exec map` answers
`routes: []`, and nothing is checked against routes.

### goto

`goto <route>` takes exactly one action the current screen offers whose `navigatesTo` is that
route, and only when that action has no required parameter. It is one hop: it never chains
actions, and it never reads the map's edges. Zero or several such actions, or a required
parameter, is `unreachable`; use `perform` instead. A `goto` to the route the app is already on
does nothing and succeeds. An action without `navigatesTo` cannot be reached by `goto`, even when
the map declares its edge.

### Where an action may land

After a handler returns, the session reads `currentScreen().route` and checks it against the
routes the action may land on. A handler that throws is not checked: its error is the answer.

Without a map, only `navigatesTo` is checked: the app must be exactly on that route. An action
without `navigatesTo` is not checked.

With a map, let hop1(S) be the targets of the action-less edges declared on the routes in S: one
hop of the app's own moves, never a chain.

1. The action has `navigatesTo` t: it may land on t or hop1({t}), but not on its origin. The map's
   edges for the same action are not consulted.
2. Otherwise, when the map declares edges for this action on the origin route: their targets or
   hop1 of them, but not the origin.
3. Otherwise the action stays: the origin or hop1({origin}).

A declared transition that does not move fails. That includes an action whose `navigatesTo` is
its own route: it lands on its origin and fails, though the same action passes without a map. An
action that sometimes stays and sometimes moves cannot be declared; split it, or leave it out of
the map and without `navigatesTo`, so that rule 3 checks it.

The hop comes from `AppMoves`. `.oneHop`, the default, adds hop1 as above. `.off` adds nothing,
so only what the action declares is accepted: a map audit, where every failure is a missing
declaration or a race the hop would have absorbed. Set it with `headless up --app-moves off` or
`headless test --app-moves off` (the launch argument `-headlessAppMoves off`), or
`HeadlessSession(appMoves:)`. The default run is the gate.

A landing outside the accepted set fails the command with `undeclaredTransition`, after the
handler's effect: the response shows where the app landed, and the message says what was
accepted:

```
'done' on 'settings' landed on 'settings'; declared: counter; accepted after the app's own moves: none
```

### The map command and the checked-in map file

`map` answers the declaration marked against the present: each route's `current`, and on the
current route each transition's `open` (offered now, leading there) or `available` (offered now
without `navigatesTo`, so the destination is decided when it runs). `undeclared` lists the current
screen's `navigatesTo` actions the map lacks.

`headless test` and `headless test --lint` check scenarios against a checked-in copy of the map,
named by `headless.json`'s `map` key. Produce it from the running app, without the live fields:

```sh
swift run --package-path <kit> headless up
swift run --package-path <kit> headless exec --format declaration map > HeadlessMap.json
swift run --package-path <kit> headless down
```

Regenerate it whenever the adapter's map changes.
