# HeadlessKit

HeadlessKit lets tests and agents drive a SwiftUI or UIKit app through commands and read its
state as JSON. You define the screens and actions. The app runs its real models, persistence
and backends, so use test accounts and data you can reset.

[Quick start](#quick-start) · [Install](#install) · [SwiftUI](#adopt-in-a-swiftui-app) · [UIKit](docs/UIKIT.md) · [Scenarios](docs/SCENARIOS.md) · [CLI](#drive-it-from-the-command-line) · [Agent tools](docs/AUTOMATION.md) · [API](docs/API.md)

**Requirements** · Swift tools 6.1 (Xcode 16.3 or later), iOS 16 or macOS 14 and up. Serving runs on iOS 17 and up.
No third-party dependencies. App code uses the kit in Debug builds only.
[Check the Release footprint](#release-footprint).

**Version** · This guide tracks `main`. See the [1.3.0 guide](https://github.com/aiarcheology-com/HeadlessKit/blob/v1.3.0/README.md)
for the latest tag. [Live automation, MCP, Simulator sessions and resources](docs/AUTOMATION.md)
are [unreleased](CHANGELOG.md#unreleased). Use the same checkout for the app and CLI to try them.

## Quick start

On a Mac with Xcode selected, clone the repo and check the SwiftUI example's scenarios.
This first check builds the CLI and validates the scenarios against the checked-in navigation map.
It needs no Simulator.

```sh
git clone https://github.com/aiarcheology-com/HeadlessKit.git
cd HeadlessKit
scripts/check-example.sh --lint
```

With an iOS Simulator runtime installed, run either example from the repository root.
Each command creates a disposable Simulator and removes it when the run finishes.

```sh
scripts/check-example.sh --session auto
scripts/check-example.sh UIKitCounterApp --session auto
```

[CounterApp](Examples/CounterApp) tests counter actions, deep links and live SwiftUI views.
[UIKitCounterApp](Examples/UIKitCounterApp) tests a chain of animations and its completion.

## Choose the app products

| Product | Depends on | Purpose |
|-|-|-|
| `HeadlessKit` | Foundation | Screen/action model, `HeadlessSession`, wire types, `InProcessDriver` |
| `HeadlessKitTransport` | Network.framework | `HeadlessServer` (loopback JSON Lines) and `HeadlessClient` |
| `HeadlessScenario` | `HeadlessKit` | Declarative JSON scenarios, `ScenarioRunner` and `HeadlessRouteLint` |
| `HeadlessKitUI` | SwiftUI | `.headless(when:)` and `HeadlessServerView`: the in-app wiring for a SwiftUI app |
| `HeadlessKitUIKit` | UIKit | `HeadlessUIKit.serve`, `HeadlessUIKit.settle` and the counted `HeadlessUIView` animations: the in-app wiring for a UIKit app |
| `HeadlessSimulatorLauncher` | `HeadlessKitTransport`, `HeadlessScenario` | macOS host library: `HeadlessProject` and `HeadlessTool` drive an app in the Simulator |
| `headless` (executable) | `HeadlessSimulatorLauncher` | The command line over `headless.json`: build, up, exec, down, reset, test, help |

A SwiftUI app links `HeadlessKit` and `HeadlessKitUI`. A UIKit app links `HeadlessKit` and
`HeadlessKitUIKit`, and so does a UIKit app that hosts SwiftUI views
([docs/UIKIT.md](docs/UIKIT.md#a-uikit-app-that-hosts-swiftui-views)). The other products are for
host tools and tests.

The two kinds of app are driven differently. In a SwiftUI app, `.headless` replaces the views with
one status line, so the views do not run and the adapter drives the model; launched with
`-headlessViews live`, it keeps them and their lifecycle callbacks run
([Keep the views](#keep-the-views--headlessviews-live)). A UIKit app keeps its
views on screen, and the adapter drives the live view controllers: see
[docs/UIKIT.md](docs/UIKIT.md).

**What adopting costs depends on where the state is.** The adapter reads and drives models. An
app whose state is in models needs the adapter and little else. An app whose state is all view
`@State` (loads, search text, navigation paths, query results) must first move it into models the
views bind to, and that is most of the work: in one such app, about 1,100 lines of state moved for
14 routes ([When the state is in the views](#when-the-state-is-in-the-views)). Live views do not
avoid it: the kit still reads only what the adapter reads.

## Try it in your app

**On `main`, `headless init` does steps 3 to 5 for you**: from the app's directory, with the kit
cloned into `.build/HeadlessKit`, run `swift run --package-path .build/HeadlessKit headless init`.
It writes `headless.json`, a smoke scenario and a starter adapter, and prints what to link and
where to serve it. Then `headless doctor` checks the setup.

1. Add the package to the app's Xcode project ([Install](#install)) and link `HeadlessKit` and
   `HeadlessKitUI` to the app target. (A UIKit app: `HeadlessKit` and `HeadlessKitUIKit`, then
   follow [docs/UIKIT.md](docs/UIKIT.md) for step 2.)
2. Write an adapter over your model, and serve it from the window:
   `CounterView(counter: counter).headless { counter }`, under `#if DEBUG`. The smallest is one
   screen whose actions declare themselves inline:

```swift
#if DEBUG
import HeadlessKit

extension Counter: HeadlessApplication {
	func currentScreen() -> any HeadlessScreen { CounterScreen(counter: self) }
}

struct CounterScreen: HeadlessScreen {
	let counter: Counter
	var route: Route { "counter" }
	func state() -> JSONValue { ["count": .number(Double(counter.count))] }
	func actions() -> [HeadlessAction] {
		[HeadlessAction("increment", summary: "Add the step.") { [counter] _ in counter.increment(); return nil }]
	}
}
#endif
```

   An action that declares no outcomes stays on its screen; one that moves says where:
   `outcomes: [.route("settings")]`. CounterApp's two-screen adapter is in
   [Adopt in a SwiftUI app](#adopt-in-a-swiftui-app).

3. Beside the Xcode project, describe the app in `headless.json`. This is `Examples/CounterApp`'s,
   without its `map` key ([headless.json](#headlessjson)). Without a map, `test --lint` checks
   no route or action name: a misspelt action then fails only in the run:

```json
{
  "app": ".build/headless/Build/Products/Debug-iphonesimulator/CounterApp.app",
  "build": ["xcodebuild", "-project", "CounterApp.xcodeproj", "-scheme", "CounterApp",
    "-configuration", "Debug", "-destination", "platform=iOS Simulator,id={destination}",
    "-derivedDataPath", ".build/headless", "-quiet", "build"],
  "devicePrefix": "headlesskit-counter-"
}
```

4. Write a scenario in `HeadlessScenarios/`, say `counter.json`:

```json
{ "schemaVersion": 1, "name": "counter", "installations": { "a": {} },
  "steps": [
    { "on": "a", "perform": { "action": "increment" },
      "expect": [ { "route": "counter" }, { "equals": { "pointer": "/state/count", "value": 1 } } ] } ] }
```

5. From the app directory, clone the kit into `.build/` and run the scenario. Add `.build/`
   to the app's `.gitignore`. Use the tag matching the version Xcode or SwiftPM resolved
   for the app. The example below uses 1.3.0. **Choose a unique device prefix first.**
   This command erases any Simulator named `headlesskit-counter-a` with the sample configuration.

```sh
git clone --branch v1.3.0 https://github.com/aiarcheology-com/HeadlessKit.git .build/HeadlessKit
swift run --package-path .build/HeadlessKit headless test
```

   On `main`, run `swift run --package-path .build/HeadlessKit headless doctor` first: it reports
   a deployment target below 16.0, a missing link, kit API used outside `#if DEBUG` or a lint phase that would
   see `.build` before a build trips on it.

   If you already have the matching checkout, pass it to `--package-path`.
   [Drive it from the command line](#drive-it-from-the-command-line) covers read-only checkouts.

`test` builds the app, then runs each scenario in the iOS Simulator, on devices named
`<devicePrefix><installation>` (here `headlesskit-counter-a`). The tool creates and erases those
devices and touches no other. A device it creates is an iPhone, never an iPad: on the newest
installed iOS runtime the active Xcode's SDK can drive, the iPhone model that needs the newest
runtime. `headless.json` has no key for it, but the tool uses a device of that name when one
exists, and erases it without replacing it. For an iPad layout, create it first:
`xcrun simctl create headlesskit-counter-a <an iPad device type>`.

## Install

**The deployment target first.** The package needs iOS 16 or macOS 14, and that floor applies to
the whole target that links it, Release included, even though a Release build carries nothing of
the kit. An app with a lower deployment target must raise it to 16.0 in every configuration.
Serving needs iOS 17 at run time: below it, `.headless` shows the view as it is and
`HeadlessUIKit.serve` does nothing. The tool's Simulators always run a newer iOS, so an app that
supports iOS 16 is driven as any other; `HeadlessServerView` itself is `@available(iOS 17.0, *)`.

In a `Package.swift`:

```swift
.package(url: "https://github.com/aiarcheology-com/HeadlessKit.git", from: "1.0.0")
```

In an app's Xcode project, with no manifest:

1. In Xcode, choose File > Add Package Dependencies… and enter
   `https://github.com/aiarcheology-com/HeadlessKit.git`.
2. Set Dependency Rule to Up to Next Major Version, from `1.0.0`, and add the package.
3. Add `HeadlessKit` and `HeadlessKitUI` to the app target only; in a UIKit app, `HeadlessKit` and
   `HeadlessKitUIKit`. Do not add them to a widget, extension or test target unless that target
   uses them.

**Before the first build, exclude `.build` from every tool of the app that scans or rewrites the
repository.** A lint run-script phase sees the package checkouts under `.build/headless`, and one
that fixes (`swiftlint --fix`) rewrote about 80 files there in one adoption, the kit's among them.
`headless build` and `test` warn before building when a checkout under the build's
`-derivedDataPath` has modified files.

Every 1.x release keeps the 1.0.0 Swift API ([Versioning](#versioning)), so the range is safe. To
pin one release exactly, for a reproducible build, write `exact: "<version>"`, or Exact Version in
Xcode.

### Without the Xcode GUI

An agent or a script adds the package by editing `<App>.xcodeproj/project.pbxproj`. These are the
entries, for a SwiftUI app; a UIKit app writes `HeadlessKitUIKit` where this says `HeadlessKitUI`.
Each goes into the section or the list its comment names. Create a section, or a list, that the
file does not have yet; the sections sit inside `objects = { … }`.

```
/* Begin PBXBuildFile section */
		AD0000000000000000000011 /* HeadlessKit in Frameworks */ = {isa = PBXBuildFile; productRef = AD0000000000000000000002 /* HeadlessKit */; };
		AD0000000000000000000012 /* HeadlessKitUI in Frameworks */ = {isa = PBXBuildFile; productRef = AD0000000000000000000003 /* HeadlessKitUI */; };

/* The app target's PBXFrameworksBuildPhase: in files = ( … ) */
				AD0000000000000000000011 /* HeadlessKit in Frameworks */,
				AD0000000000000000000012 /* HeadlessKitUI in Frameworks */,

/* The app's PBXNativeTarget: in packageProductDependencies = ( … ) */
				AD0000000000000000000002 /* HeadlessKit */,
				AD0000000000000000000003 /* HeadlessKitUI */,

/* The PBXProject object: in packageReferences = ( … ) */
				AD0000000000000000000001 /* XCRemoteSwiftPackageReference "HeadlessKit" */,

/* Begin XCRemoteSwiftPackageReference section */
		AD0000000000000000000001 /* XCRemoteSwiftPackageReference "HeadlessKit" */ = {
			isa = XCRemoteSwiftPackageReference;
			repositoryURL = "https://github.com/aiarcheology-com/HeadlessKit.git";
			requirement = {
				kind = upToNextMajorVersion;
				minimumVersion = 1.0.0;
			};
		};

/* Begin XCSwiftPackageProductDependency section */
		AD0000000000000000000002 /* HeadlessKit */ = {
			isa = XCSwiftPackageProductDependency;
			package = AD0000000000000000000001 /* XCRemoteSwiftPackageReference "HeadlessKit" */;
			productName = HeadlessKit;
		};
		AD0000000000000000000003 /* HeadlessKitUI */ = {
			isa = XCSwiftPackageProductDependency;
			package = AD0000000000000000000001 /* XCRemoteSwiftPackageReference "HeadlessKit" */;
			productName = HeadlessKitUI;
		};
```

- The five ids are any 24 hexadecimal characters that no other object in the file uses.
- A list the file lacks is written whole, as a key of the object its comment names, each entry
  ending with a comma: `packageReferences = ( … );` in the `PBXProject` object,
  `packageProductDependencies = ( … );` in the app's `PBXNativeTarget`.
- **A new source file**, the adapter. A target with `fileSystemSynchronizedGroups` compiles
  every file in those folders: add nothing. An older project lists each file, in four places:

  ```
  /* Begin PBXBuildFile section */
  		AD0000000000000000000021 /* AppHeadless.swift in Sources */ = {isa = PBXBuildFile; fileRef = AD0000000000000000000020 /* AppHeadless.swift */; };

  /* Begin PBXFileReference section */
  		AD0000000000000000000020 /* AppHeadless.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppHeadless.swift; sourceTree = "<group>"; };

  /* The PBXGroup of the folder that holds the file: in children = ( … ) */
  				AD0000000000000000000020 /* AppHeadless.swift */,

  /* The app target's PBXSourcesBuildPhase: in files = ( … ) */
  				AD0000000000000000000021 /* AppHeadless.swift in Sources */,
  ```
- A project file from before Swift packages may need a newer format: if Xcode rejects the entries,
  set `objectVersion = 52;` or higher at the top of the file.
- To pin one release exactly, the requirement is `kind = exactVersion; version = "<version>";`
  in place of the two `upToNextMajorVersion` lines (quoted, since a version may hold a hyphen).
- To follow a branch, or to pin one commit, of a kit that is not released yet, the requirement
  is one of these, again in place of those two lines:

  ```
  			requirement = {
  				kind = branch;
  				branch = "feature/my-branch";
  			};

  			requirement = {
  				kind = revision;
  				revision = 1c6264905e9f39ca2e4a9f54463eb09f57b62fb9;
  			};
  ```

  `branch = main;` needs no quotes; Xcode writes a name that holds a `-` in quotes, as above. A
  revision is the full 40-character commit hash. A branch moves: the build takes what
  `Package.resolved` recorded until the packages are resolved again. In a `Package.swift` the
  same two are `.package(url: …, branch: "main")` and `.package(url: …, revision: "<hash>")`.
- Resolving is optional: the next build resolves the package. To do it on its own, into the
  derived data the build uses, run
  `xcodebuild -resolvePackageDependencies -project <App>.xcodeproj -scheme <App> -derivedDataPath <the build's path>`;
  `-derivedDataPath` needs `-scheme`, and without both the packages go to Xcode's default
  location. It uses the GitHub credentials above.
- For a checkout on disk instead of the URL, the reference is an `XCLocalSwiftPackageReference`
  with `relativePath = <path to the kit>;` in place of `repositoryURL` and `requirement`, and the
  two product dependencies carry no `package =` line. The examples' project files are written
  this way.

### Screens in a local Swift package

When the app target is a few lines and the views and models live in a local package, add the kit
to that package, not to the Xcode project. The dependency goes in the package's `Package.swift`,
and each target links the products it imports: `HeadlessKit` in the target that holds the adapter,
and `HeadlessKitUI` (or `HeadlessKitUIKit`) in the target that calls `.headless` (or
`HeadlessUIKit.serve`).

```swift
dependencies: [
	.package(url: "https://github.com/aiarcheology-com/HeadlessKit.git", from: "1.0.0")
],
targets: [
	.target(name: "Screens", dependencies: [
		.product(name: "HeadlessKit", package: "HeadlessKit"),
		.product(name: "HeadlessKitUI", package: "HeadlessKit")
	])
]
```

Put the adapter in the module that owns the model, so it reaches internal types. The app target
links nothing of the kit when the call site is in the package; a target links only the products
whose modules it imports. The package's own `platforms` must be iOS 16 and macOS 14 or later. The Release footprint is unchanged: the check below passed on an app
that links the kit only through a local package.

**An app split over several packages.** The adapter needs models that are `internal` to
different packages. Keep one adapter, in the app target or the package with the call site, and
give each other package a small `public` facade it can call: a type that owns or reaches that
package's model and offers the few reads and calls the adapter needs. A facade that only passes
values needs nothing of the kit; one that returns `JSONValue` or builds actions links
`HeadlessKit` in its own `Package.swift`. Widening a few declarations to `public` is the
alternative when a package has little to expose.

- Every place that names the kit (the Xcode project and each `Package.swift`) must state the same
  requirement, or the packages do not resolve.
- A view model held in a view's `@State` has no instance the adapter can reach. Hoist it into a
  model the view and the adapter share
  ([When the state is in the views](#when-the-state-is-in-the-views)). An adapter or a facade
  that owns a second instance is the last resort: it re-enacts what the view does with its own,
  and it forecloses live views, where the view's instance is the one on screen.
- A package that links the kit carries it into every Debug target that links the package, a
  widget or an extension included. Release stays empty; to keep such a target clean in Debug too,
  put the adapter in a target the extension does not link.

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
[docs/API.md](docs/API.md) has every type it uses, and [docs/SCENARIOS.md](docs/SCENARIOS.md) the
scenario format that drives it.

An action declares where it can end, in one of two places. **Inline**, as in [Try it in your app](#try-it-in-your-app),
the action carries its own `summary`, `parameters` and `outcomes`; that needs no map. **In a
catalog**, as here, the map lists every route's actions as `ActionSpec`s, and the screen
references each by name with its handler. A catalog is more to write, and it makes the map the
app's inventory: `test --lint` checks the scenarios' actions and arguments against it, and
`test --coverage` reports which of its actions the scenarios ran. An app uses one or the other,
never both; see [docs/API.md](docs/API.md#moves).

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
- Drive it with `headless` (below), `HeadlessClient` or `ScenarioRunner`, or in-process with
  `InProcessDriver`. `Tests/HeadlessKitTests/CounterApp.swift` exercises every shape the session
  handles.

## What `.headless` replaces

`.headless` replaces the whole view subtree it is applied to with one status line. Nothing in
those views runs: no `body`, no modifiers. What the app does in its views must move where the
adapter reaches it. This section is about SwiftUI: a UIKit app keeps its views
([docs/UIKIT.md](docs/UIKIT.md)).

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
  ([docs/API.md](docs/API.md#wait-conditions)).
- **Handlers that dispatch to the main queue.** When a model method hops through
  `DispatchQueue.main.async`, or a binding delivers on the main queue (Combine's
  `receive(on: DispatchQueue.main)`), the handler returns before the effect and the response
  shows the old state with `ok: true`. End the handler with
  `await HeadlessWait.mainQueueDrained()`, which returns once everything already enqueued on the
  main queue has run ([docs/API.md](docs/API.md#headlesswait)).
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
  ([docs/SCENARIOS.md](docs/SCENARIOS.md#installations-and-launch)). For `URLSession.shared`,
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
  [An app that does not answer](#an-app-that-does-not-answer).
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
  ([docs/API.md](docs/API.md#wait-conditions)) for its end:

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
  ([docs/API.md](docs/API.md#headlessapplication)). Call the load where the app makes the move,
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
project's, in [headless.json](#headlessjson), or one scenario's:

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
  ([An app that will not serve](#drive-it-from-the-command-line)):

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
  live, and write the screens by [docs/UIKIT.md](docs/UIKIT.md)'s patterns: casts for the route,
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
  ([What you add for headless must be gated](#what-you-add-for-headless-must-be-gated)).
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
  underneath now ([docs/API.md](docs/API.md#two-places-to-declare-one-at-a-time)):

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
loop off ([gated](#what-you-add-for-headless-must-be-gated)). A timer inside a library's view
(a toast that hides itself) is the same case: replaced, it never fires, and the toast stays in
state for good. Give its expiry a model method that the view's timer and an action both call,
and assert nothing on a toast still being shown. An app that already has a clock type substitutes the clock instead.

## Drive it from the command line

`headless` builds the app, installs it on a Simulator device of its own and sends it commands.
Run it from the directory that holds `headless.json`:
`swift run --package-path <kit checkout> headless <command>`.

`swift run` writes its `.build` into the package directory, so do not point it at a shared or
read-only checkout. Clone the kit into the app's own ignored build directory, as in
[Try it in your app](#try-it-in-your-app). For example, to read the CLI help for 1.3.0 run

```sh
git clone --branch v1.3.0 https://github.com/aiarcheology-com/HeadlessKit.git .build/HeadlessKit
swift run --package-path .build/HeadlessKit headless help
```

For a checkout you must not write into, give `swift run` a build directory of your own:
`swift run --package-path <kit checkout> --scratch-path <dir> headless <command>`.

`swift run` adds a few seconds to every call. For a series of `exec` commands, run the binary it
built: `.build/HeadlessKit/.build/debug/headless exec state`.

The table covers `main`. The [live automation commands](docs/AUTOMATION.md) from `mcp`
through `device-port`, `exec capabilities` and the new target selection options are unreleased.

| Command | What it does |
|-|-|
| `mcp` | Serve agent tools over stdio for a running app. |
| `watch` | Subscribe to command completions, route changes and adapter events. |
| `run` | Run one scenario against the current app, keeping its data. |
| `upload` / `download` | Transfer binary artifacts by opaque ID. Use `download <id> --output <file>`. |
| `record` | Save successful commands as a scenario. Use `start [--include <key,key>]`, `stop --output <file>` or `cancel`. |
| `device-port` | Read a developer app's listening port for USB forwarding. |
| `init` | Sets an app up for its first run, from the Xcode project or workspace in the directory and `xcodebuild -list`: writes `headless.json` (build argv, app path from the scheme's build settings, a device prefix from the scheme's name), `HeadlessScenarios/smoke.json`, a starter `HeadlessAdapter.swift` under `#if DEBUG` in the app's source folder, and `.build/` in `.gitignore`, then prints how to link and serve it. `--project <name>` and `--scheme <name>` choose when there are several; `--force` replaces an existing `headless.json`. It never replaces a source file or a scenario, and edits no Xcode project. [Unreleased](CHANGELOG.md#unreleased). |
| `doctor` | Checks the machine and the app before a run: the selected Xcode, the installed iOS Simulator runtimes, `headless.json`, which targets of each `.xcodeproj` beside it link the kit, their deployment targets in every configuration, SwiftLint or SwiftFormat run-script phases that would see `.build`, kit API used outside `#if DEBUG`, and `.gitignore`. Reads only. Each line is `ok`, `warn` or `FAIL`; exits non-zero on a `FAIL`. Works without a `headless.json`. [Unreleased](CHANGELOG.md#unreleased). |
| `build` | Runs the project's build for installation `a`'s device. |
| `up` | Installs and launches the headless app on an installation's device, keeping its data. Prints one JSON object: `device`, `endpoint` (`host:port`, never the token), `protocolVersion`, `routes` (how many the app declares) and `metadata` (the app's handshake metadata). With a `headless.json` whose launch block is not empty, also `launch`: the block the launch used, with `environment` as the variables' names only. |
| `exec <command>` | Sends one command to a running app and prints the JSON response on one line: `help`, `state`, `actions`, `map`, `goto <route>`, `perform <action> [k=v…]`, `wait <condition> [k=v…] [timeout=s]`; `wait route <name>` is short for `wait route route=<name>`. `perform` takes only an action the current screen offers (`state` lists them); `goto` first. |
| `open <url>` | Opens a URL in the running app, as a deep link arrives (`simctl openurl` on the installation's device). Prints nothing; follow with `exec wait route <name>`. |
| `down` | Quits the app and shuts the device down. A named device retains data. A disposable device is removed. |
| `reset` | Erases the device: the next launch is a fresh install. |
| `test [file…]` | Builds, then runs each scenario on freshly erased devices. With no files, every `*.json` in the scenarios directory, sorted by name. `--launch <file>` runs them with another launch block; `--step-timeout <seconds>` bounds each step. |
| `help` | Prints the commands and options; so do `-h` and `--help`. |

[Agent tools and running targets](docs/AUTOMATION.md) covers `exec capabilities`, the new commands
and target selection. Put `--session <name>`, `--endpoint <file>` or `--device <UDID> <bundle> <port>`
immediately after the command. `up --session auto` creates a disposable device. Save the returned
session name and use `down --session <name>` to remove it. `test --session auto` cleans up at exit.
If your project defines its own `--session` option for `up`, select the Simulator first with
`up --simulator-session agent-1 --session app-value`.

- `--state <name>` selects the installation for `up`, `open`, `down`, `reset` and commands on a running Simulator app. The default is `a`. Names are
  1 to 40 lowercase letters, digits or `-`.
- `--app-moves oneHop|off` (`up`, `test`): `off` accepts only declared transitions, to audit the
  navigation map. The default run is the gate.
- `--launch <file>` (`up`) launches the app the way a scenario does, so `exec` explores the same
  app the scenarios test: `up --launch HeadlessScenarios/counter.json`. The file, relative to the
  working directory, is one of two things. A scenario: `up` takes the `launch` block of the
  installation that `--state` names (default `a`), and `{}` when it has none. Or a JSON object
  that is the launch block itself. See [launch fields](docs/SCENARIOS.md#installations-and-launch).
  `stage` sources resolve against the `headless.json` directory. Without `--launch`, `up`
  launches with the project-wide block, `launch` in [headless.json](#headlessjson), and without
  one, with no arguments, no environment and nothing staged. A field the file's block has
  replaces the project's; a field it leaves out is the project's.
- `--launch <file>` (`test`) runs the scenarios with another launch block, without editing
  `headless.json`: `test --launch live.json`, where `live.json` is
  `{ "arguments": ["-backend", "fixture", "-headlessViews", "live"] }`. The file, relative to the
  working directory, is a JSON object that is the launch block itself; a scenario file is
  refused, since a run launches every installation of every scenario. It sits between the two
  blocks a run already has, **project < `--launch` < scenario**, with the one rule they share: a
  field the file has replaces the project's whole, a field it leaves out is the project's, and
  an installation's own block is laid over both. So the file restates the project's arguments
  it wants to keep, and a scenario that states its own `arguments`, or opts out with
  `"stage": {}`, keeps them: `test` prints a `note:` under such a scenario, naming the fields
  the file did not reach. The file is read and checked before the build. It cannot be combined
  with `--lint`, which launches nothing.
- `--step-timeout <seconds>` (`test`, `exec`) is how long the tool waits for the app to answer
  one command, in place of the project's `stepTimeout` ([headless.json](#headlessjson)); the
  default is 660 s. See [An app that does not answer](#an-app-that-does-not-answer).
- `up` keeps the device's data, so after a `test` it serves what the last scenario left. Run
  `reset` first for a fresh install.
- **Deep links.** `open` hands a URL to the device, and the app receives it in its own
  `onOpenURL` or scene delegate: `headless open 'counter://settings?step=3'`, then
  `headless exec wait route settings`. The adapter needs no action for it. `open` works only on
  an app that `up` is serving and answers: a link that starts the app is refused, since the
  device would launch it without headless mode. For a custom scheme the tool first records the
  scheme's approval on the device, so the Simulator's "Open in “App”?" alert does not hold the
  link: a Simulator preference written on the tool's own device, verified on iOS 27.0 only.
  `open` asks the app again after the delivery, and fails, terminating the app, when the
  process that answered before is gone. Errors name the link with its query values
  replaced by `…`. In a scenario the same thing is the step `openURL`; see
  [docs/SCENARIOS.md](docs/SCENARIOS.md#openurl), which also says where `onOpenURL` must go in a
  SwiftUI app.
- **A launch that is retried.** On a device just erased, `simctl launch` can fail with
  `NSPOSIXErrorDomain` 3 while the device settles, and the tool tries again, up to five times.
  Each retry is one line on standard error: `  launch on headless-a: attempt 1 failed (the device
  is still settling); retrying`. A failed attempt may have started the app all the same, and the
  app then wrote what it writes once (a first-launch default, a Keychain item). So on an
  installation that starts pristine the tool uninstalls the app and installs, grants and stages
  again before the next attempt: the app starts on a first launch whichever attempt succeeds.
  Pristine means `test`'s first launch of an installation, which erases the device (the Keychain
  is reset again there too), and `up` on a device the app is not on: a new device, or one
  `reset` erased. `up` over an installed app and a `relaunch` step keep the data they find and
  only launch again; so does `up` when `simctl` cannot say whether the app is installed. `--report` counts the retries (`launches[].retries`).
- **A launch that exits.** When the app exits before it listens, `up` and `test` say why: first
  the `reason:` its standard error gives (the `*** Terminating app due to uncaught exception …,
  reason: …` line of an Objective-C exception up to its call stack, or the last `Fatal error:`
  line), then the last
  20 lines of the app's standard error (a dyld error lands there), then
  the path of the newest crash report for the app's executable (the launched process's, when the
  report names its process) with its exception, termination and application-specific lines, and
  `raised at` or `crashed at <file>:<line> in <symbol>`: the first frame with a source file. The
  tool waits up to 15 s for the report, which the system writes seconds after the exit, and
  only for an app that exited.
  Neither is printed when there is nothing to read; the hint to check the launch arguments and
  the device log always is. The standard error of a headless launch goes to
  `tmp/headless-launch/stderr.log` in the device's data directory and is replaced on each launch.
  If a launch fails with that redirection, the tool launches once more without it and says so on
  stderr; that launch has no standard error to show.
- **The app's standard error.** `up` prints the log's path on the host as `stderr` in its JSON.
  The file is inside the device and goes when the device shuts down, so `down` first copies a
  non-empty log to `$TMPDIR/headless-launch/<device>.stderr.log` and prints where; `test` does
  the same for each installation a failed scenario launched, under its failure lines, to
  `<device>.<scenario>-<checksum>.stderr.log`. A later copy of the same name replaces the earlier
  one.
- **An app that will not serve.** When the application closure throws a `HeadlessRefusal`, or the
  server cannot start, the app says so in `status.json` beside its endpoint file. `up` and `test`
  stop as soon as they see it: `the app on <device> refused to serve: <reason>`, or
  `… failed to start headless mode: <reason>`. A launch that only times out prints the app's
  standard error so far.
- `--format json|dot|declaration` (`exec`): `json`, the default, prints the response; `dot`
  renders a `map` result as a Graphviz graph; `declaration` prints the map the app declares,
  without the live fields, as a map file. `dot` and `declaration` render only `map`. Options go
  before the app's command: `exec --format declaration map > HeadlessMap.json` writes the map
  file.
- `--no-build` (`test`) uses the app already built.
- `test` keeps a build that succeeds quiet: it prints `Building…`, and the build's output only
  when the build fails, all of it. `headless build` passes the output through. (A `HeadlessProject`
  of your own prints whatever its `build` prints.)
- `exec` prints the response with the members a reader looks for first: `ok`, `error`, `route`,
  `state`, `result`, `execution`, `context`, then `id`, and the long `actions` array last.
  `exec --no-actions <command>` leaves `actions` out (JSON only; the option goes before the
  command).
- `exec perform <action> name=` sends the empty string for a string parameter. A value the
  command line cannot convert to the declared kind is rejected by the tool, in text on stderr.
- `--lint` (`test`) only checks the scenarios, with no build and no Simulator: the schema, JSON
  pointer syntax, and that every `${name}` is captured by an earlier step, with or without a map;
  routes against the map only when `headless.json` names one; and, when the map has a catalog,
  every `perform`'s action and arguments and the `expect route`s no landing can meet. It says
  which checks it skipped, and refuses a map file with problems. It cannot know the app's state
  keys; those fail only in a run ([docs/SCENARIOS.md](docs/SCENARIOS.md#the-static-check)).
- `--report <file>` (`test`) also writes every scenario's report to `<file>` as a JSON array,
  failures included. It cannot be combined with `--lint`.
- `--coverage` (`test`) prints, after the run, which `(route, action)` pairs of the map's catalog
  the scenarios executed, and which were rejected, skipped or never reached. It needs a map with
  a catalog, cannot be combined with `--lint`, and does not change the exit status
  ([docs/SCENARIOS.md](docs/SCENARIOS.md#--coverage)).
- `test` prints one line per step: its mark, where it is, its command, and where the handler that
  ran started and where the app was after; `→ <route>` alone when no handler ran:
  `✓ steps[4] goto settings via open-settings: counter → settings`. See
  [docs/SCENARIOS.md](docs/SCENARIOS.md#output) for the marks and the report's fields.
- Exit codes: 0 on success; 64 for a usage error: a bad command line (an unknown command or
  option, a missing or bad option value, `--report` or `--coverage` with `--lint`, `--coverage`
without a map that has a catalog), a `headless.json` that is
  missing or cannot be read (an unknown key included), or a step the tool cannot take yet (no
  build, no device, the app not running, no scenarios); 1 for everything else: a failed scenario,
  a non-ok `exec` response, an `exec` command the command line rejects (`exec frob`,
  `exec --format dot state`), a refused handshake.

### An app that does not answer

The tool waits up to the **step timeout** for the answer to each command it sends: a scenario
step, an `exec`, the reads around `open`. The default is **660 s**: a `wait` may run for 600 s,
the most a session accepts, and must still end in the app, with its own `timeout` response, so
the tool waits a minute longer than that. The default is deliberately not lower: a long `wait`
or a slow action that passes today would start to fail.

An app that hangs therefore costs 11 minutes per step, unless the project says how long its
slowest step is: `"stepTimeout": 60` in `headless.json`, or `--step-timeout 60` on `test` or
`exec` for one run. Keep it above the longest `wait` timeout and the slowest action the
scenarios use: a command still running in a working app when it passes fails the same way.
`test` prints a `note:` under a scenario whose `wait` step is given as long as the step timeout
or longer. When it passes, the step fails with what the tool knows:

```
  ✗ steps[1] perform hang
❌ hang
   steps[1]: the app on headlesskit-counter-a did not answer `perform hang` within 10 s, and the connection stayed open: the process is running. Either its main thread is blocked (a deadlock, a synchronous wait, a loop that does not end), or the command is still waiting in the app for something that has not happened (a handler's `await` that does not return)
     to see which, sample the process while it is still running: sample 62279 3
     a blocked main thread shows in `com.apple.main-thread`, the first in the call graph; one that is idle there means something else is being waited for. `headless test` terminates the app when the scenario ends: to keep it, run `headless up`, send the command with `headless exec`, then sample
```

- **Open and silent is not a crash.** An app that exits closes its connection, and the step
  fails at once, as a closed or failed connection. A timeout means the process is alive. It
  does not say why it is silent. The session runs on the main actor, so an app whose main
  thread is blocked answers nothing, a `state` included; a handler that awaits something that
  never happens leaves the main thread idle and its own command unanswered. The sample tells
  the two apart.
- **The first line says what was being waited for.** The limit covers each wait of a command:
  for the connection, for the hello when the command has to connect first, for the request to
  be written, and for the response. Only the last reads "did not answer `<command>`". The
  others say the command was not sent: `accepted a connection but did not answer the hello`,
  `stopped reading: … could not be sent whole`, `no connection … was made`.
- **`sample` reads it.** A Simulator app is a process of the Mac, so the Mac's own
  `sample <pid> <seconds>` works on it, with no `simctl`. The call graph of
  `com.apple.main-thread` shows the frame it waits in.
- **`test` has terminated the app by the time you read the failure.** Start it with `up`, send
  the same command with `exec --step-timeout 10 …`, and sample while it hangs or after `exec`
  gave up: `up` leaves the app running. `exec` did not launch the app and knows no pid, so the
  command it prints finds the process by the device's path and the app's executable:
  `sample $(pgrep -f '<device UDID>/.*\.app/<executable>( |$)') 3`. When the tool cannot name
  the executable either (the build is gone), it prints no command, only how to find the pid: a
  pattern without the executable would match any app on the device.
- **`open` fails the same way.** Its read before the link and its read after it have the step
  timeout and the same text; an app that is only silent is not terminated.
- **Each teardown step waits again.** The run's steps stop at the first failure, but teardown
  still runs. The tool dropped the connection when the step timed out, so each teardown step
  for that installation connects again and waits out the timeout once more while the app stays
  blocked.
- **A launch has its own deadline, not the step timeout.** `up` and each scenario launch wait
  120 s for the app to publish its endpoint and answer the hello, however short or long the
  step timeout is. An app that accepted the connection and never answered the hello fails the
  launch when those 120 s have passed:
  `published its endpoint and accepted a connection, but did not answer the hello within the 120 s a launch has`,
  with the `sample` command; the failed launch leaves the app running, so it can be sampled.
- A `HeadlessProject` of your own returns `stepTimeout`; a `HeadlessClient` of your own takes
  the limit per command, `send(_:timeout:)`, or for all of them, `requestTimeout:`
  ([docs/API.md](docs/API.md#driving-it-in-process-inprocessdriver)).

### headless.json

Relative paths resolve against the file's directory; an unknown key is an error.

| Key | Default | Meaning |
|-|-|-|
| `app` | required | The iOS Simulator `.app` bundle to install. |
| `build` | none: `build` and `test` refuse; use `test --no-build` | An argv array, run without a shell in the file's directory. `{destination}` in any element becomes the device's UDID. The build does not inherit `SDKROOT`, `CPATH` or `LIBRARY_PATH`, which `swift run` sets for the Mac. |
| `bundleIdentifier` | `CFBundleIdentifier` from the app's Info.plist | The app to launch. |
| `devicePrefix` | `headless-` | Names every device the tool uses; must end with `-`. |
| `scenarios` | `HeadlessScenarios` | The directory `test` reads. |
| `launch` | none: a launch uses only its own block | The project-wide launch block, the same shape as a scenario's: `arguments`, `environment`, `privacy`, `stage`, `resources`, `requires`. Every launch starts from it: `up`, `up --launch`, `test --launch`, each scenario's installations, relaunches. See below. |
| `stepTimeout` | `660` | Seconds the tool waits for the app to answer one command, a number above 0: each scenario step, each `exec`, the reads around `open`. `test --step-timeout` and `exec --step-timeout` replace it for one run. Keep it above the longest `wait` timeout and the slowest action; see [An app that does not answer](#an-app-that-does-not-answer). |
| `map` | none: the route checks before a run are skipped | A checked-in copy of the navigation map the app declares (`{"routes": […]}`), written with `exec --format declaration map > HeadlessMap.json`. `test` and `test --lint` check every route the scenarios name against it before anything is built, and, when it has a catalog, every `perform`'s action and arguments. Regenerate it when the adapter's map changes. |

A launch block can prepare Simulator `resources` and name capabilities it `requires`.
It also takes `arguments` for the app, `environment`, variables for the app's process,
`privacy`, the services granted with `simctl privacy` so no permission prompt appears
(`["location"]`), and `stage`, fixture files or whole directories copied into the app's data
container before every launch, relaunches included; see
[docs/SCENARIOS.md](docs/SCENARIOS.md#installations-and-launch). A block belongs to a scenario's
installation, to the file `up --launch` names, or, as `launch` here, to the whole project:

```json
{ "app": ".build/Debug-iphonesimulator/Countries.app",
  "launch": { "arguments": ["-countriesBackend", "fixture"],
              "stage": { "Documents/fixtures": "Fixtures/countries" } } }
```

One rule joins the two. **A field the scenario's block leaves out is the project's; a field it
has replaces the project's whole**, `[]` and `{}` included. Nothing is merged inside a field and
there is no syntax to delete one entry: a scenario that adds one staged file restates the
project's entries, and a scenario that wants none of them writes `"stage": {}`. An empty `stage`
stops the copying; it does not erase what an earlier launch staged on a device that kept its
data. The project's block is checked when `headless.json` is read, before anything is built.
`up` prints the block a launch used as `launch` in its JSON, with `environment` as the
variables' names, never their values. `test --launch <file>` puts one more block between the
two, for one run: project < `--launch` < scenario, by the same rule
([Drive it from the command line](#drive-it-from-the-command-line)).

**Pin the locale.** A device the tool creates takes the Mac's language and region, so on a Mac
with a European region a price reads `1.000.000,00 €`, and a scenario that expects
`€1,000,000.00` passes on one machine and fails on the next. Pin both in the project-wide
block, where every launch gets them:

```json
{ "app": "…", "launch": { "arguments": ["-AppleLocale", "en_US", "-AppleLanguages", "(en)"] } }
```

`-AppleLocale` takes a locale identifier. `-AppleLanguages` takes a list, and the parentheses
are part of the value: `"(en)"`. With this pair the same price reads `€1,000,000.00`. (In the
one run made, on the iOS 27.0 Simulator, a bare `"en"` left the device's first language as it
was.) A scenario that states its own `arguments` replaces
the project's whole, so it restates the two.

A build with a build-tool plugin (the SwiftLint plugin, say) fails at "Validate plug-in" in a
non-interactive build without `-skipPackagePluginValidation` in the `build` argv. A tool that
scans the repository sees the package checkouts under an in-repository `-derivedDataPath`:
exclude `.build` in its configuration ([Install](#install)).

### An unsigned build: entitlements and app groups

A `build` argv with `CODE_SIGNING_ALLOWED=NO` makes an app without its entitlements: no app
group, no iCloud container. The app's lookups for them then fail, and many apps fall back in
silence, to another container or an in-memory store; one adoption ended on an in-memory store,
and its CloudKit code raised an exception. Leave signing on when the Simulator build works
with it. Otherwise make the fallback explicit under `#if DEBUG`, report in `state()` which store is
in use, and prove persistence with a `relaunch`, which an in-memory store fails.

### More than a file: conform to `HeadlessProject`

A project that needs more writes its own tool: a macOS executable that links
`HeadlessSimulatorLauncher` and conforms a type to `HeadlessProject`. Only `app` is required;
every other requirement has the default `headless.json` uses. `upOptions` adds `up` options that
fill the launch block, on top of the block `--launch <file>` gave. A project option named
`launch` replaces the tool's `--launch`: the tool's is then hidden, and `up` and `help` say so.
`prepareLaunch` turns that block, or a scenario's `launch`, into a `HeadlessLaunchPreparation`:
the app's `arguments`, its `environment`, the `privacy` services to grant it, and a `stage`
closure that writes into the app's data container before every launch.
`accept` checks the handshake; throw to refuse, and the tool closes the connection and terminates
the app. `build(destination:)` runs your build; call `destination()` only when you need the
device, since it may create one. `willInstall` runs before every install,
`validateWorkingDirectory` before every command, and `invocation` names the tool in hints.
`stepTimeout` is how long the tool waits for one answer, 660 s by default; `test` and `exec`
take `--step-timeout` whatever the project.

```swift
do {
    try await HeadlessTool.run(Array(CommandLine.arguments.dropFirst()), project: MyProject())
} catch {
    if let message = HeadlessTool.message(for: error) {
        FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
    }
    exit(HeadlessTool.exitCode(for: error))
}
```

`HeadlessTool.message(for:)` is nil when the command already reported the failure. For a unit
test that every committed scenario names declared routes, use `HeadlessRouteLint` from
`HeadlessScenario`: `HeadlessRouteLint(mapFile:)` then `check(_:)` on the scenario files.

## Release footprint

An app's Release build carries nothing of the kit, with no workaround in the app. Every source
file compiles only under `#if DEBUG || HeadlessHost`, so in Release its modules are empty:
`import HeadlessKit` still resolves, and there is no server, no listener and no `Network` import
to link. Xcode links package products into every configuration, and dead-stripping keeps Swift
type metadata, so gating the app's own calls alone would not remove the kit.

- **Host tools.** A command-line tool or scenario runner that needs the client and runner in a
  `-c release` build enables the `HeadlessHost` trait:
  `.package(url: …, exact: "<version>", traits: ["HeadlessHost"])`.
- **The launcher and `headless` are gated too.** They are host products an app never links. A
  release build of `headless` needs `--traits HeadlessHost`; without it, `headless` exits 1 and
  says so. `swift run` builds in debug and needs nothing.
- **Never enable `HeadlessHost` in an app.** Traits are unified across a package graph: if any
  package the app depends on enables it, the kit compiles into the app's Release build too.
- **Build configurations.** Only a configuration that defines `DEBUG` compiles the kit: Xcode's
  `Debug`, or SwiftPM's `-c debug`. Xcode is understood to define it for package targets only in
  a configuration named `Debug`; any other name (a custom `Staging`, say) gets empty modules. Only
  `Debug` and `Release` are tested.
- **Tests** build in Debug. A release test build needs the trait:
  `swift test -c release --traits HeadlessHost`.

### What you add for headless must be gated

The kit removes itself from Release; what you add to the app for it does not. State moved from a
view into a model is the app's code now: it ships, and must behave as the `@State` did. What
exists only so that the adapter can wait, read or substitute (a counter, a flag, a seam, an
accessor) compiles under `#if DEBUG`, and Release stays as it was:

```swift
@MainActor @Observable
final class Editor {
	#if DEBUG
	private(set) var saveAttempts = 0   // a counter only the adapter's wait reads
	#endif

	func saveTapped() {
		#if DEBUG
		saveAttempts += 1
		#endif
		Task { await save() }
	}
}

@MainActor
enum Sync {
	#if DEBUG
	static var isEnabled = HeadlessLaunch.isRequested == false   // a flag or a seam: a variable in Debug,
	#else
	static let isEnabled = true                                  // the constant it was in Release
	#endif
}
```

An accessor to a private control is a `#if DEBUG` extension
([docs/UIKIT.md](docs/UIKIT.md#reaching-private-controls)). Never switch a service off with an
ungated constant: `localOnly = true` takes sync and purchases out of Release too.

### Check it

`scripts/check-footprint.sh <Release product> --control <Debug product>` reads every Mach-O file
in a product (an `.app`, an `.xcarchive`, a directory or one file) and prints one line per file,
then the totals. **It counts the kit's symbols and strings only**: a `PASS` says nothing about
your own counters, flags and seams, whose gating is yours to review. This is its output for
`Examples/CounterApp`:

```
release: …/Release-iphonesimulator/CounterApp.app (1 Mach-O files)
  CounterApp: symbols 0, imports 0, modules 0, "Headless/endpoint.json" 0 (symbols from dSYM)
  total symbols 0
  total imports 0
  total modules 0
  total string:Headless/endpoint.json 0
control: …/Debug-iphonesimulator/CounterApp.app (3 Mach-O files)
  CounterApp.debug.dylib: symbols 8064, imports 28, modules 82, "Headless/endpoint.json" 2
  __preview.dylib: symbols 0, imports 0, modules 0, "Headless/endpoint.json" 0 (STRIPPED, no dSYM: symbols cannot be counted)
  CounterApp: symbols 0, imports 0, modules 0, "Headless/endpoint.json" 0
  total symbols 8064
  total imports 28
  total modules 82
  total string:Headless/endpoint.json 2
PASS: no HeadlessKit footprint (control above 0 in every judged count).
```

- `symbols`: defined symbols that name a kit module, plain or mangled, `HeadlessSimulatorLauncher`
  included, read from the file's dSYM when there is one.
- `imports`: imported `NWListener` and `nw_listener` symbols. Counted and printed, but not judged:
  another dependency of your app may use `NWListener` too.
- `modules`: strings that name a kit module, which survive stripping.
- Then one count per string: the kit's endpoint path, `Headless/endpoint.json`, and each
  `--string` you pass, such as your own endpoint path.

The Release product passes when its `symbols`, `modules` and string counts are all 0; otherwise
the check prints a `FAIL:` line on stderr and exits 1. The control must be above 0 in every count
but the kit's endpoint path, which an app that publishes to its own file may never reference;
otherwise `FAIL:` too. `PASS:` comes last on success. Exit status 2 is a usage or inspection
error.

Run it on an `.xcarchive`, or on a build product beside its dSYMs: a Release product is
stripped, so symbols come from the dSYM, and a stripped Release file without one fails the check.
In the control such a file is only marked, like Xcode's `__preview.dylib` above.

CI runs it on `Examples/CounterApp` and `Examples/UIKitCounterApp`
(`scripts/check-example-footprint.sh [example]`), which link the products an app does; it also
requires 0 imports there, since the examples link nothing else. It checks
the trait build too (`scripts/check-host-build.sh`), which shows every module, `HeadlessScenario`
included, empty in a release build without the trait. `SourceGateTests` fails when a source file
under `Sources/` is not gated from its first line of code to its last.

## Versioning

From 1.0.0 the Swift API follows [Semantic Versioning](https://semver.org), and every 1.x release
speaks wire protocol version 1 (`HeadlessProtocol.version`). An additive wire change stays
version 1, so a peer ignores fields it does not know and accepts error codes it does not know.
Only a change an older peer would misread makes version 2. A server that cannot serve the
client's version answers its hello with a `protocolMismatch` error and closes the connection; a
version 2 server may still serve a version 1 client at version 1. See [CHANGELOG.md](CHANGELOG.md).

The package requirement `from: "1.0.0"` allows SwiftPM to resolve compatible 1.x versions.
Use the corresponding Git tag for the CLI.

To release, move the **Unreleased** entries into a section headed `X.Y.Z` in `CHANGELOG.md`.
Update the version links and CLI examples in this guide, then run
`scripts/check-version.sh <tag>` before creating the tag. It fails when this README or a file in
`docs/` names a pre-release version (any `X.Y.Z-identifier`) or a version newer than the tag's
`X.Y.Z`, or when the changelog's first versioned heading is not the tag's `X.Y.Z`. A release candidate's
tag (`vX.Y.Z-rc.1`) is checked by its `X.Y.Z`, like the final tag. CI runs it again on the pushed tag.

## Test

```sh
scripts/test.sh                     # swift test, checks the minimum count and rejects skips
scripts/check-example.sh --session auto              # SwiftUI scenarios, view-free and live
scripts/check-example.sh UIKitCounterApp --session auto  # UIKit scenario
scripts/check-example-footprint.sh                   # builds CounterApp in Debug and Release; checks the Release footprint
scripts/check-example-footprint.sh UIKitCounterApp   # the same for the UIKit example
scripts/check-host-build.sh         # -c release with and without the HeadlessHost trait, headless included
scripts/check-version.sh <tag>      # before a release: the docs and the changelog agree with the tag
```

CI runs `scripts/check-example.sh` with `--lint` for both examples. Run the full scenarios
with an iOS Simulator runtime before a release and after a change to `HeadlessKitUI` or
`HeadlessKitUIKit`: CounterApp's `live-views` scenario is the only check that a live session
waits for a transition on iOS, since the unit tests run on macOS, without UIKit.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) to report a bug or test a change.
For sensitive reports, follow [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).
