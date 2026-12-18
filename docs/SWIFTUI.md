# SwiftUI integration

[HeadlessKit](../README.md) · [Adapter](#adopt-in-a-swiftui-app) · [View lifecycle](#what-headless-replaces) · [Live views](#keep-the-views--headlessviews-live) · [View state](#when-the-state-is-in-the-views) · [Navigation](#more-than-one-position-tabs-stacks-and-split-views) · [Timers](#timers)

## Adopt in a SwiftUI app

Link `HeadlessKit` and `HeadlessKitUI`. Then write an adapter over the model your views already
use, and swap the window's content when the app is launched with `-interface headless`. This is
all of `Examples/CounterApp`'s headless code, an iOS app with two screens (the counter and its
Settings sheet), a parameterized action and a navigation map whose catalog declares every action:

```swift
// CounterHeadless.swift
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
			RouteDeclaration(route: CounterRoute.counter, summary: "The count and its buttons.", actions: CounterScreen.catalog),
			RouteDeclaration(route: CounterRoute.settings, summary: "The step, in a sheet.", actions: SettingsScreen.catalog)
		])
	}
}

/// What the main view shows, and what its buttons do, calling the same model methods.
struct CounterScreen: HeadlessScreen {
	let counter: Counter
	var route: Route { Route(CounterRoute.counter) }
	func state() -> JSONValue { ["count": .number(Double(counter.count)), "step": .number(Double(counter.step))] }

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
	func state() -> JSONValue { ["step": .number(Double(counter.step))] }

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
```

```swift
// CounterApp.swift
import Observation
import SwiftUI
import HeadlessKitUI

// … Counter, CounterView, SettingsView …

@main
struct CounterApp: App {
	@State private var counter = Counter()

	var body: some Scene {
		WindowGroup {
			#if DEBUG
			CounterView(counter: counter)
				.headless { counter }
			#else
			CounterView(counter: counter)
			#endif
		}
	}
}
```

An adapter is about 30 lines per screen: this one is 84 lines for two screens and a map.
[docs/API.md](API.md) has every type it uses, and [docs/SCENARIOS.md](SCENARIOS.md) the
scenario format that drives it.

An action declares where it can end, in one of two places. **Inline**, as in [Try it in your app](INSTALL.md#try-it-in-your-app),
the action carries its own `summary`, `parameters` and `outcomes`; that needs no map. **In a
catalog**, as here, the map lists every route's actions as `ActionSpec`s, and the screen
references each by name with its handler. A catalog is more to write, and it makes the map the
app's inventory: `test --lint` checks the scenarios' actions and arguments against it, and
`test --coverage` reports which of its actions the scenarios ran. An app uses one or the other,
never both; see [docs/API.md](API.md#moves).

- **`HeadlessApplication` is `@MainActor` and `AnyObject`**: conform a class. CounterApp's state
  is one `@MainActor` `Counter`, so the model conforms. When the app's state spans several
  objects, write a separate `@MainActor final class` that holds them and conforms, and return it
  from `.headless { … }`.
- `currentScreen()` derives the screen from app state on every call, here from the sheet's flag.
  Each screen gives its `route`, its `state()` and the `actions()` legal now; each action calls
  the same model methods the view calls, and returns once their effect has completed.
- **Checklist: an action is offered only while its control is visible and enabled.** Before the
  first scenario, read each view again for its `if`, `.disabled` and empty states, and repeat
  them in `actions()`. A client that performs an absent action gets `unknownAction`.

  ```swift
  func actions() -> [HeadlessAction] {
      var actions = [HeadlessAction("add") { … }]
      if model.items.isEmpty == false {              // an empty list shows no row to tap
          actions.append(HeadlessAction("open") { … })
          if model.swipeToDelete { actions.append(HeadlessAction("delete") { … }) }   // off: no swipe
      }
      return actions
  }
  ```
- **Where to put `.headless`: at the composition root**, wherever the app builds its
  dependencies and its root view. In CounterApp that is the `App`. In an app with a dependency
  container or an app delegate, it is the function that makes the root view; `HeadlessLaunch.isRequested`
  is safe to read there. The postfix form avoids writing the view twice:

  ```swift
  RootView(container: container)
      #if DEBUG
      .headless { AppHeadless(container: container) }
      #endif
  ```

- **Where the model comes from the environment** (SwiftData's `modelContext`, an `@Environment`
  object), apply `.headless` inside whatever provides it: in the root view that reads
  `@Environment(\.modelContext)`, not on the `WindowGroup` content in the `App`, where the
  environment's values are not yet in reach.
- `.headless` replaces the view with one status line (see
  [What `.headless` replaces](#what-headless-replaces)) and serves the application over a
  loopback `HeadlessServer`. It publishes `{host, port, token}` to `HeadlessEndpoint.defaultFile`
  (`Headless/endpoint.json` in Application Support), where the launching tool reads it. An iOS
  app keeps that default: its container is its own. An unsandboxed Mac app shares that directory
  with every other app, so it passes its own `endpointFile:`.
- The server belongs to the process: it starts once, the first time the view appears, and runs
  until the process ends. A second window shows the same status. `onStatus` reports each status
  change for your own logging.
- **The `application` closure** is `@MainActor () throws -> any HeadlessApplication`: synchronous,
  run once, when the server starts. Return the application; throw `HeadlessRefusal` to refuse
  serving (say, against a production backend). It is also where a headless launch does what the
  root view would have done on appear: see
  [Loads on appear](#loads-on-appear-on-disappear-and-at-launch). The modifier in full:

  ```swift
  func headless(
      when requested: Bool = HeadlessLaunch.isRequested,
      endpointFile: URL = HeadlessEndpoint.defaultFile,
      onStatus: @escaping @MainActor (HeadlessStatus) -> Void = { _ in },
      application: @escaping @MainActor () throws -> any HeadlessApplication
  ) -> some View
  ```
- An app with a separate headless `App` uses `HeadlessServerView { … }` as its window's content.
- `HeadlessLaunch` reads `-interface ui|headless` and `-headlessAppMoves oneHop|off`;
  `HeadlessLaunch.isRequested` says whether this process runs headless, and `arguments` are what
  a launching tool passes.
- **One `#if DEBUG` at the call site.** In Release the kit compiles to nothing, so `.headless`
  does not exist there, and neither do your adapter types. The kit offers no Release no-op
  stand-in on purpose: a stub that compiled in Release would put kit symbols back into the
  binary, and it would still need your adapter types, which are Debug-only too.
- **`import HeadlessKitUI` needs no guard.** In Release the module is empty but still exists, so
  its import resolves and brings in nothing.
- Drive it with [`headless`](CLI.md), `HeadlessClient` or `ScenarioRunner`, or in-process with
  `InProcessDriver`. `Tests/HeadlessKitTests/CounterApp.swift` exercises every shape the session
  handles.

## What `.headless` replaces

`.headless` replaces the whole view subtree it is applied to with one status line. Nothing in
those views runs: no `body`, no modifiers. What the app does in its views must move where the
adapter reaches it. This section is about SwiftUI: a UIKit app keeps its views
([docs/UIKIT.md](UIKIT.md)).

- **Navigation.** A selected tab, a navigation path or a sheet's flag kept in a view's `@State`
  must move to a model. The adapter derives the route from model state; CounterApp's
  `isShowingSettings` lives in `Counter`, and the sheet binds to it.
- **A flag is not the route.** A presentation flag counts only where the view that presents it
  is on screen. When `.sheet(isPresented:)` is attached to the loaded details view, the flag set
  over a list or a failed load shows no sheet: repeat the view's condition in `currentScreen()`.
- **A one-shot trigger is not the navigation fact.** Routing state that a view consumes and
  clears (a deep link's `countryCode` that the view pushes onto its own path, then sets back to
  `nil`) is a command. Derive the route from state that stays in step with the stack both ways:
  set when the screen opens, cleared when it closes.
- **View-owned effects.** `.task`, `.onAppear`, `.onDisappear`, `.onChange` (say, `dismiss()` when
  a model flag turns true), and alert or sheet bindings that clear themselves all vanish. Move
  them into the model, and have the adapter's handlers call the same methods: see
  [Loads on appear](#loads-on-appear-on-disappear-and-at-launch).
- **Readiness.** A handler returns only once its effect has completed: it awaits a readiness
  signal, never a duration. For state the app changes on its own, such as a load or a write
  reaching disk, declare a wait condition and `wait` for it in the scenario
  ([docs/API.md](API.md#wait-conditions)).
- **Handlers that dispatch to the main queue.** When a model method hops through
  `DispatchQueue.main.async`, or a binding delivers on the main queue (Combine's
  `receive(on: DispatchQueue.main)`), the handler returns before the effect and the response
  shows the old state with `ok: true`. End the handler with
  `await HeadlessWait.mainQueueDrained()`, which returns once everything already enqueued on the
  main queue has run ([docs/API.md](API.md#headlesswait)).
- **Dependencies.** Substitute what nobody can answer headless (a clock, speech, the network, a
  permission prompt) at the composition root, before the models are built. In an app with one
  `App`, that is its `init`:

  ```swift
  init() {
      #if DEBUG
      if HeadlessLaunch.isRequested {
          // Substitute the clock, speech, network or permission prompts here.
      }
      #endif
  }
  ```

- **The clock is the dependency adopters skip.** An app that reads `Date()` gives a scenario
  nothing exact to expect: "tomorrow at 3 pm" becomes a regular expression, and the run differs
  at midnight and at a month's end. Give the app one clock that a headless launch pins.
- **So is randomness.** A shuffled deck or a random opponent move gives a scenario nothing exact
  to expect. Give the app one generator, and seed it in a headless launch:

  ```swift
  /// SplitMix64: the same seed, the same numbers, on every run.
  struct SeededGenerator: RandomNumberGenerator {
      private var state: UInt64
      init(seed: UInt64) { state = seed }
      mutating func next() -> UInt64 {
          state &+= 0x9E37_79B9_7F4A_7C15
          var z = state
          z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
          z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
          return z ^ (z >> 31)
      }
  }

  final class Game {
      private var random: any RandomNumberGenerator
      init(random: any RandomNumberGenerator = SystemRandomNumberGenerator()) { self.random = random }
      func deal() -> [Int] { Array(1...52).shuffled(using: &random) }
  }

  // At the composition root, beside the clock:
  var game = Game()
  #if DEBUG
  if HeadlessLaunch.isRequested { game = Game(random: SeededGenerator(seed: 42)) }
  #endif
  ```

  Draw every random value through it, `Int.random(in:using:)` included.
- **A launch argument substitutes a dependency, never a state.** One that puts the app where no
  user path leads makes scenarios that test the override. Reach the state as a user does, or
  leave it out.
- **Persistence and `relaunch`.** A scenario's `relaunch` terminates the app with
  `simctl terminate` and launches it again with its data. Do not count on a graceful shutdown:
  before a `relaunch`, wait with a wait condition until the app's writes have landed.
- **The network.** Stub a networked app at the session, and stage its fixtures. A `URLProtocol`
  subclass answers from files that the launch block's `stage` copies into the app's container
  ([docs/SCENARIOS.md](SCENARIOS.md#installations-and-launch)). For `URLSession.shared`,
  whose configuration cannot be changed, register it with `URLProtocol.registerClass` in a
  headless launch; a session with its own `URLSessionConfiguration` is not covered by that and
  takes the class in its `protocolClasses`. Make a request with no fixture fail and record it, so
  a launch with nothing staged does not look like a broken backend. In a target whose default
  isolation is the main actor, the subclass must be `nonisolated`. The app's own request, parsing
  and persistence code still runs, and a run does not depend on a live backend.
- **A stub answers later, never inside the call that started the request.** A real response
  arrives after the app's call has returned. A stub that calls its client back from
  `startLoading()` itself answers before that, and can deadlock an app on its own locks: code
  that holds a lock while it starts a request, and takes it again in the completion, has only
  ever met a network that answers later. Schedule the answer a little later, on the thread
  `startLoading()` runs on, and cancel it in `stopLoading()`:

  ```swift
  final class FixtureProtocol: URLProtocol {
      // … canInit(with:), canonicalRequest(for:), fixture(for:) …

      override func startLoading() {
          // Later, and here: on the protocol's client thread, the loading system's own, where it
          // expects its callbacks. It is never the thread of the app's code that started the request.
          perform(#selector(deliver), with: nil, afterDelay: 0.05, inModes: [RunLoop.current.currentMode ?? .default, .default])
      }

      override func stopLoading() {
          // A request that was cancelled gets nothing more.
          NSObject.cancelPreviousPerformRequests(withTarget: self)
      }

      @objc private func deliver() {
          let (response, data) = fixture(for: request)   // your own lookup
          client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
          client?.urlProtocol(self, didLoad: data)
          client?.urlProtocolDidFinishLoading(self)
      }
  }
  ```

  Two threads are in play, and neither is the other. The **app's calling thread** is where its
  code started the request; `URLSession` never runs a protocol there. The **protocol's client
  thread** is the loading system's, where `startLoading()` and `stopLoading()` are called and
  where every `client` callback must be made, none of them after `stopLoading()`. The example
  stays on it, so the class needs no `Sendable` conformance.

  The delay is not there to be waited for: handlers and scenarios still wait for a named
  condition. An instant answer can also expose a race the real network hides, such as a
  completion that runs before the caller has stored the task it just started. That is the app's
  bug, and worth fixing, but a fixture should not be the first thing to find it. An app that
  stops answering altogether is reported as such: see
  [An app that does not answer](CLI.md#an-app-that-does-not-answer).
- **What still runs.** `.headless` removes one view subtree, nothing else. `App.init`, the app
  delegate, Scene-level modifiers such as `.onChange(of: scenePhase)`, SDK start-up, WebSocket
  tasks and sessions with their own configuration all run in a headless launch. Read them once
  and gate what must not contact a third party; the kit cannot show that nothing left the device.
  **The stub sees `URLSession` only.** The iCloud key-value store (`NSUbiquitousKeyValueStore`)
  and CloudKit are not `URLSession`: they are neither substituted nor among the stub's recorded
  misses. Substitute the type of yours that wraps them.
- **Foreground.** iOS may suspend a backgrounded app, so keep the app in the foreground in the
  Simulator while it is driven.

### Loads on appear, on disappear and at launch

A view that loads in `.task` or `.onAppear`, or saves in `.onDisappear`, does neither in headless
mode. Give the work one home: a model method that both the view modifier and the adapter's
handler call.

```swift
// The dependency the model loads from: the app's own persistence or network.
protocol BookStore: Sendable { func books() async -> [Book] }

// The model owns the load and its result.
@MainActor @Observable
final class Library {
	private(set) var books: [Book] = []
	private(set) var isLoaded = false
	var openBook: Book?
	private let store: BookStore

	init(store: BookStore) { self.store = store }

	func load() async {
		books = await store.books()
		isLoaded = true
	}
}

// The view calls it on appear …
List(library.books) { … }
	.task { await library.load() }

// … and so does the handler of the action that arrives on that screen. It awaits the load, so
// the response already shows the loaded list.
HeadlessAction("back") { [library] _ in
	library.openBook = nil
	await library.load()
	return nil
}
```

- **At launch**, what the root view does on appear goes in the `application` closure. The closure
  is synchronous, so start the load there and give scenarios a wait condition
  ([docs/API.md](API.md#wait-conditions)) for its end:

  ```swift
  .headless {
      Task { await library.load() }   // what the root view's .task does
      return LibraryHeadless(library: library)
  }
  ```

  `LibraryHeadless` is the adapter, the `HeadlessApplication` that holds `library`.

- **On disappear**, the handler of each action that leaves the screen calls the teardown method,
  after the navigation change, as the view would.
- **An `.onAppear` that navigates** (a signed-out tab that raises a sheet whenever it appears) is
  the same case with more callers: one model method, called by the view, by the `application`
  closure when that screen is the first, and by every handler that lands there.
- **An arrival the app makes on its own** (a deep link, a push after sign-in) has no handler to
  call the destination's load, and `currentScreen()` must not: it only reads
  ([docs/API.md](API.md#headlessapplication)). Call the load where the app makes the move,
  with replaced views only, and give the scenario a wait condition for its end:

  ```swift
  .onOpenURL { url in
      router.open(url)
      #if DEBUG
      if HeadlessLaunch.isRequested, HeadlessLaunch.current.views == .replaced {
          Task { await router.loadTop() }   // the destination's .task, which no view runs
      }
      #endif
  }
  ```
- **What stays unobservable.** A handler returns once the load has finished, so a response never
  shows the loading state in between. Keep the load's status in the model anyway (`isLoaded`, an
  error), so `state()` can report how it ended.
- **What the kit cannot check.** Nothing verifies that the adapter calls the same methods, in the
  same order, as the views do: which pops run `.onAppear`, whether `.onDisappear` runs after a
  self-dismiss. The copy is yours to keep true; cover each such callback with one UI test, or
  run the views themselves: [Keep the views](#keep-the-views--headlessviews-live).

### Keep the views: `-headlessViews live`

Everything above is the default mode, `replaced`. A launch that also passes
`-headlessViews live` keeps the views `.headless` is applied to and serves beside them. The
server view sits behind them, hidden, and the screen shows the app's real UI. SwiftUI then mounts
each destination as the model navigates, and the views' own `.task`, `.onAppear` and
`.onDisappear` run: for a push, a pop, a sheet coming up and going away, and a view that dismisses
itself. The adapter no longer re-enacts them.

The call site does not change. The mode is a launch argument, so it goes in a launch block: the
project's, in [headless.json](CLI.md#headlessjson), or one scenario's:

```json
{ "app": "…", "launch": { "arguments": ["-headlessViews", "live"] } }
```

`-headlessViews replaced`, or no argument, is the default. Any other value stops the launch with
the reason. Examples/CounterApp's `live-views` scenario runs this way, and asserts on counters
that only its sheet's `.task` and `.onDisappear` write.

What holds in this mode, and what it costs:

- **An adapter is written for one mode.** With live views, a handler changes the model and stops:
  it must not call a lifecycle body, and the `application` closure must not start the root view's
  load, or that work runs twice. With replaced views they must, as above. An adapter that serves
  both branches on `HeadlessLaunch.current.views`. One that serves a single mode refuses the
  other, so a launch in the wrong mode stops with the reason
  ([An app that will not serve](CLI.md#drive-it-from-the-command-line)):

  ```swift
  .headless {
      guard HeadlessLaunch.current.views == .live else {
          throw HeadlessRefusal("this adapter reads the live views: launch with -headlessViews live")
      }
      return AppHeadless(navigation: navigation)
  }
  ```
- **A SwiftUI `@main` whose screens are UIKit controllers** (in `UIViewControllerRepresentable`s)
  needs this mode: replaced, the controllers are never made. Serve with `.headless`, launch
  live, and write the screens by [docs/UIKIT.md](UIKIT.md)'s patterns: casts for the route,
  what a control sends for an action, and dismiss, settle, then the shared method for an alert
  button. `import HeadlessKitUIKit` is sanctioned there, for `HeadlessUIKit.settle()`: add that
  product to the target too. (It resolves without, since `HeadlessKitUI` depends on it; link
  what you import.) Do not call `HeadlessUIKit.serve` as well.
- **On iOS, the session waits for the transition.** `.onAppear` and `.task` of a destination run
  within milliseconds of the model change, but `.onDisappear` of a popped or dismissed view runs
  when the transition ends, about half a second later. So without a `settle:` of your own, a
  live session on a UIKit platform awaits `HeadlessUIKit.settle()` after each handler: the
  response of a pop already shows what `.onDisappear` wrote. Each navigating command costs that
  transition, about 0.5 s, and one that has not ended after 10 s fails the command with
  `timeout`. A `settle:` you pass replaces it; `HeadlessWait.mainQueueDrained()` alone is not
  enough there, and commands sent faster than the transitions then coalesce (25 sheet flips
  showed one sheet).
- **On macOS there is no such wait.** The kit observes no transition there: the live default
  only lets the main queue drain, with no timeout, and the response of a dismissal can come
  before its `.onDisappear`. Pass a `settle:` that awaits your own readiness when that is not
  enough, or `wait` for a condition in the scenario. Live views on macOS were not run.
- **View `@State` stays unreadable.** The kit still reads only what the adapter reads. State may
  now stay in a view when no scenario asserts on it and no action sets it (a running meeting's
  timer, say); a form's fields, or anything `state()` reports, still move to a model
  ([When the state is in the views](#when-the-state-is-in-the-views)). Navigation still lives in
  a model: the handler pushes by changing it.
- **A covered screen runs again.** A screen under a pushed one gets `.onDisappear`, and its
  `.task` is cancelled, when the push ends; on the pop back it gets `.onAppear` and a new
  `.task`. That is what a person's taps cause too, and a load written for one appearance runs
  again.
- **Work a `.task` starts and does not finish** before the transition ends (a network load) is
  not waited for. Give it a wait condition, or have the handler use `HeadlessWait.untilChanged`.
- **The app must be frontmost.** Transitions do not run in a backgrounded scene.
- **Not tested.** `@Query` and SwiftData, `@FocusState` and the keyboard, confirmation dialogs,
  `fullScreenCover`, `TabView`, more than one window, a runtime other than iOS 27 in the
  Simulator (a device, macOS), and a transition longer than the iOS settle's 10 s timeout. It
  was run on a `NavigationStack` with a path in a model, `.sheet(item:)` and
  `.sheet(isPresented:)`. `NavigationSplitView`, alerts and UIKit pushes inside a sheet worked
  in one adoption on iOS 27.0; no test of the kit holds them.


### When the state is in the views

An app whose loads, search text, navigation path and query results are all view `@State` has no
model for the adapter to read. It has to grow one first, and that is most of such an adoption:

```swift
@MainActor @Observable
final class CountriesModel {
	var searchText = ""
	var path: [Country.ID] = []
	private(set) var countries: Loadable<[Country]> = .notRequested
	func load() async { /* what the view's .task did */ }
}
```

- Move the `@State` into the model and bind the views to it; the adapter reads the same object.
  The moved state ships in Release; what you add only for the adapter must not
  ([What you add for headless must be gated](RELEASE.md#what-you-add-for-headless-must-be-gated)).
- **A computed property keeps the view's body as it was.** Where the `@State` stood, a shim of
  the same name forwards to the model, so every read and assignment in the body still compiles.
  Only a `$searchText` binding changes, to `$model.searchText`:

  ```swift
  struct LogView: View {
      @Bindable var model: LogModel

      // Was `@State private var searchText = ""`.
      private var searchText: String {
          get { model.searchText }
          nonmutating set { model.searchText = newValue }
      }
      // body: `Button("Clear") { searchText = "" }` is untouched.
  }
  ```
- **A view model per destination**, made in the destination's `@State`, moves into the path:
  each stack entry carries its own identity and its own model, made by the push and released
  with the pop, as the `@State` was. The same post pushed twice is two entries and two models.
  The push is a model method that the row's button and the handler both call. Hoist logic the
  same way: a button's body becomes a model method, never a copy in the handler.

  ```swift
  struct CommentsEntry: Hashable, Identifiable {
      let id = UUID()
      let model: CommentsModel
      static func == (a: CommentsEntry, b: CommentsEntry) -> Bool { a.id == b.id }
      func hash(into hasher: inout Hasher) { hasher.combine(id) }
  }

  @MainActor @Observable
  final class Navigation {
      var path: [CommentsEntry] = []      // a pop, by the view or by a handler, releases the model
      func push(_ post: Post) { path.append(CommentsEntry(model: CommentsModel(post: post))) }
  }

  // The view:     Button(post.id) { navigation.push(post) }
  //               .navigationDestination(for: CommentsEntry.self) { CommentsView(model: $0.model) }
  // The adapter:  navigation.path.last?.model
  ```
- **Nothing extracts it for you, in either views mode.** The kit does not read or drive a view's
  `@State`, `@Query`, `@FocusState` or a path a view owns: that would take view introspection.
  With replaced views the state has no instance at all; with
  [live views](#keep-the-views--headlessviews-live) it exists and the adapter still cannot reach
  it. What `state()` reports, and what an action sets, lives in a model.
- **`@Query`** results exist only in a view. Share one `FetchDescriptor` between the view's
  `Query` and the adapter, so the two cannot drift:

  ```swift
  extension FetchDescriptor where T == Country {
      static var favourites: FetchDescriptor<Country> {
          FetchDescriptor(predicate: #Predicate { $0.isFavourite }, sortBy: [SortDescriptor(\.name)])
      }
  }

  // The view:     @Query(.favourites) private var favourites: [Country]
  // The adapter:  try modelContainer.mainContext.fetch(.favourites)
  ```

  The container's `mainContext` is reachable from the composition root; `.headless` does not
  have to move inside a view for it. Core Data's **`@FetchRequest`** is the same case: one
  factory, `static func recent() -> NSFetchRequest<Entry>`, for the view's
  `@FetchRequest(fetchRequest: Entry.recent())` and the adapter's
  `try container.viewContext.fetch(Entry.recent())`, never a predicate restated in the adapter.
- **Focus is intent.** `@FocusState` cannot leave the view. Keep the field the app wants focused
  in the model, and let the view mirror it both ways; the adapter reads and sets the model's:

  ```swift
  @MainActor @Observable
  final class SignInModel {
      enum Field: Hashable { case email, password }
      var focus: Field?
  }

  // In the view, beside `@FocusState private var focused: SignInModel.Field?`:
  //   .focused($focused, equals: .email)
  //   .onChange(of: model.focus) { _, field in focused = field }
  //   .onChange(of: focused) { _, field in model.focus = field }
  ```

  Headless, the model says which field the app asked for, not that a keyboard came up.
- **Typed destinations.** A path of values the adapter can switch over, not a type-erased
  `NavigationPath`, which cannot be read back:

  ```swift
  enum Destination: Hashable { case country(Country.ID), settings }
  // In the model:  var path: [Destination] = []
  // In the view:   NavigationStack(path: $model.path) { … }
  //                    .navigationDestination(for: Destination.self) { … }
  ```
- View tests written against the old initializers will need changing.

### More than one position: tabs, stacks and split views

An app with a tab bar keeps a stack per tab, and may have a sheet over all of them. The route is
still one name: **the position the user is looking at**, the top of the selected tab's stack, or
the sheet over it. `currentScreen()` derives it from the model as before.

- **The other positions go in `context()`**, which every response carries:

  ```swift
  func context() -> JSONValue {
      ["navigation": [
          "selectedTab": .string(model.selectedTab.rawValue),
          "stacks": .object(model.stacks.mapValues { stack in .array(stack.map { .string($0.route.rawValue) }) }),
          "sheet": model.sheet.map { .string($0.route.rawValue) } ?? .null
      ]]
  }
  ```

  Here `model.stacks` is `[String: [Destination]]`, keyed by tab, and `route` is your own mapping
  from a destination to its `Route`. A scenario reads `/context/navigation/stacks/home/1`.
- **The screen a pop or a dismissal uncovers** depends on what is underneath. Declare every
  place `back` can land in the catalog, and narrow it on the live screen to the one that is
  underneath now ([docs/API.md](API.md#two-places-to-declare-one-at-a-time)):

  ```swift
  HeadlessAction("back", narrowedTo: [.route(model.routeUnderneath)]) { [model] _ in
      model.pop()
      return nil
  }
  ```

  There is no "whatever is underneath" outcome: it would make the landing check accept any
  screen, which is the check gone.
- **The same destination in several tabs is one route.** A profile pushed from Home and from
  Search is `profile` both times, with one catalog entry; `context()` says which tab holds it.
  A route per tab is right only when the screens differ.
- **A split view is one container screen.** Both panes are on screen at once, so the route names
  the container (`mail`), `state()` reports both panes, and the actions say which pane they act
  in: `sidebar-select`, `detail-archive`.
- **A screen that hosts another screen's model** (a browser with a comments sheet over it) is
  still two routes. The sheet's screen reads its model through the host (`browser.comments`),
  the instance the view shows; the adapter makes no second one.
- **Assert more than the route.** Two `profile` screens deep, `back` lands on `profile` again:
  route equality cannot prove a pop. Assert the depth or the identity as well, from `state()` or
  `/context/navigation/stacks/<tab>`.

This is a way to write the adapter, not less of it: every destination still gets its screen and
its catalog entry.


### Timers

A timer does not run in headless mode when a view starts it (`.task`, `TimelineView`), and a
scenario must not wait real minutes anyway. Keep the timer's beat as a model method. The view's
loop calls it once a second; an action calls it as many times as the scenario asks:

```swift
// Its catalog entry: the meeting may end on the last beat.
ActionSpec("tick", summary: "Let seconds pass.",
		   parameters: [ParameterSpec("seconds", .integer, minimum: 1)],
		   outcomes: [.stays, .route("detail")])

HeadlessAction("tick") { [meeting] arguments in
	for _ in 0..<(try arguments.integer("seconds")) { meeting.tick() }
	return nil
}
```

When the model itself starts the loop, give it a flag that a headless launch sets to leave the
loop off ([gated](RELEASE.md#what-you-add-for-headless-must-be-gated)). A timer inside a library's view
(a toast that hides itself) is the same case: replaced, it never fires, and the toast stays in
state for good. Give its expiry a model method that the view's timer and an action both call,
and assert nothing on a toast still being shown. An app that already has a clock type substitutes the clock instead.
