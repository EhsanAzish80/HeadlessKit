# HeadlessKit

Operate a real app **without its UI**. An agent or a test sends commands and reads JSON back,
while the app runs its real models, persistence and backends.

| Product | Depends on | Purpose |
|-|-|-|
| `HeadlessKit` | Foundation | Screen/action model, `HeadlessSession`, wire types, `InProcessDriver` |
| `HeadlessKitTransport` | Network.framework | `HeadlessServer` (loopback JSON Lines) and `HeadlessClient` |
| `HeadlessScenario` | `HeadlessKit` | Declarative JSON scenarios, `ScenarioRunner` and `HeadlessRouteLint` |
| `HeadlessKitUI` | SwiftUI | `.headless(when:)` and `HeadlessServerView`: the in-app wiring |
| `HeadlessSimulatorLauncher` | `HeadlessKitTransport`, `HeadlessScenario` | macOS host library: `HeadlessProject` and `HeadlessTool` drive an app in the Simulator |
| `headless` (executable) | `HeadlessSimulatorLauncher` | The command line over `headless.json`: build, up, exec, down, reset, test, help |

An app links `HeadlessKit` and `HeadlessKitUI`. The other products are for host tools and tests.
No third-party dependencies. iOS 17 and macOS 14 or later; Swift tools 6.1 (Xcode 16.3 or later).

This README gets an app from zero to a passing scenario. Two references hold the detail:
[docs/API.md](docs/API.md), the adapter API (parameters, errors, wait conditions, the navigation
map), and [docs/SCENARIOS.md](docs/SCENARIOS.md), every scenario key and expectation.

## Quick start

To see it work first, run the example from a checkout of the kit:

```sh
cd Examples/CounterApp && swift run --package-path ../.. headless test
```

`scripts/check-example.sh`, from the kit's root, does the same. It builds the `headless` tool and
the example app, then runs the example's one scenario on a Simulator device named
`headlesskit-counter-a`, which it creates and erases; the tool uses only devices named
`headlesskit-counter-*` here. Once both are built, the scenario takes 30 to 40 s and the whole
command under a minute, most of it the first boot of the freshly erased device.

To adopt it in your app:

1. Add the package to the app's Xcode project ([Install](#install)) and link `HeadlessKit` and
   `HeadlessKitUI` to the app target.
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
   without its `map` key ([headless.json](#headlessjson)):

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

5. Run it from the app's directory. Clone the kit into the app's own build directory, which git
   ignores (add `.build/` to the app's `.gitignore` if it is not there); the repository is
   private. `swift run` keeps your working directory, so the tool finds your files.

```sh
gh repo clone aiarcheology-com/HeadlessKit .build/HeadlessKit -- --branch v1.0.0-rc.3
swift run --package-path .build/HeadlessKit headless test
```

`test` builds the app, then runs each scenario in the iOS Simulator, on devices named
`<devicePrefix><installation>` (here `headlesskit-counter-a`). The tool creates and erases those
devices and touches no other.

## Install

In a `Package.swift`:

```swift
.package(url: "https://github.com/aiarcheology-com/HeadlessKit.git", exact: "1.0.0-rc.3")
```

In an app's Xcode project, with no manifest:

1. In Xcode, choose File > Add Package Dependencies… and enter
   `https://github.com/aiarcheology-com/HeadlessKit.git`.
2. Set Dependency Rule to Exact Version, `1.0.0-rc.3`, and add the package.
3. Add `HeadlessKit` and `HeadlessKitUI` to the app target only. Do not add them to a widget,
   extension or test target unless that target uses them.

The repository is private: resolving it needs GitHub credentials for git over HTTPS.
`gh auth setup-git` sets them up for the system git, which `swift` uses. Xcode resolves packages
with its own git: add your GitHub account in Xcode > Settings > Accounts, or make Xcode use the
system git and its credentials with
`defaults write com.apple.dt.Xcode IDEPackageSupportUseBuiltinSCM -bool NO`.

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

An action declares where it can end, in one of two places. **Inline**, as in the Quick start,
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
  until the process ends. A second window shows the same status. `application` runs once; throw
  `HeadlessRefusal` from it to refuse serving (say, against a production backend). `onStatus`
  reports each status change for your own logging.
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
adapter reaches it.

- **Navigation.** A selected tab, a navigation path or a sheet's flag kept in a view's `@State`
  must move to a model. The adapter derives the route from model state; CounterApp's
  `isShowingSettings` lives in `Counter`, and the sheet binds to it.
- **View-owned effects.** `.task`, `.onAppear`, `.onChange` (say, `dismiss()` when a model flag
  turns true), and alert or sheet bindings that clear themselves all vanish. Move them into the
  model, or have the adapter's handlers do the same.
- **Readiness.** A handler returns only once its effect has completed: it awaits a readiness
  signal, never a duration. For state the app changes on its own, such as a load or a write
  reaching disk, declare a wait condition and `wait` for it in the scenario
  ([docs/API.md](docs/API.md#wait-conditions)).
- **Dependencies.** Substitute what nobody can answer headless (a clock, speech, the network, a
  permission prompt) in the `App`'s `init`, before the models are built:

  ```swift
  init() {
  	#if DEBUG
  	if HeadlessLaunch.isRequested {
  		// Substitute the clock, speech, network or permission prompts here.
  	}
  	#endif
  }
  ```

- **Persistence and `relaunch`.** A scenario's `relaunch` terminates the app with
  `simctl terminate` and launches it again with its data. Do not count on a graceful shutdown:
  before a `relaunch`, wait with a wait condition until the app's writes have landed.
- **Foreground.** iOS may suspend a backgrounded app, so keep the app in the foreground in the
  Simulator while it is driven.

A generic per-screen lifecycle hook, a headless `.task`, is not part of 1.0.0.

## Drive it from the command line

`headless` builds the app, installs it on a Simulator device of its own and sends it commands.
Run it from the directory that holds `headless.json`:
`swift run --package-path <kit checkout> headless <command>`.

`swift run` writes its `.build` into the package directory, so do not point it at a shared or
read-only checkout. Clone the kit into the app's own ignored build directory, as in the
[Quick start](#quick-start), and run it from there:

```sh
gh repo clone aiarcheology-com/HeadlessKit .build/HeadlessKit -- --branch v1.0.0-rc.3
swift run --package-path .build/HeadlessKit headless <command>
```

For a checkout you must not write into, give `swift run` a build directory of your own:
`swift run --package-path <kit checkout> --scratch-path <dir> headless <command>`.

| Command | What it does |
|-|-|
| `build` | Runs the project's build for installation `a`'s device. |
| `up` | Installs and launches the headless app on an installation's device, keeping its data. Prints one JSON object: `device`, `endpoint` (`host:port`, never the token), `protocolVersion`, `routes` (how many the app declares) and `metadata` (the app's handshake metadata). |
| `exec <command>` | Sends one command to a running app and prints the JSON response: `help`, `state`, `actions`, `map`, `goto <route>`, `perform <action> [k=v…]`, `wait <condition> [k=v…] [timeout=s]`. `perform` takes only an action the current screen offers (`state` lists them); `goto` first. |
| `down` | Quits the app and shuts the device down, keeping its data. |
| `reset` | Erases the device: the next launch is a fresh install. |
| `test [file…]` | Builds, then runs each scenario on freshly erased devices. With no files, every `*.json` in the scenarios directory, sorted by name. |
| `help` | Prints the commands and options; so do `-h` and `--help`. |

- `--state <name>` (`up`, `exec`, `down`, `reset`) names the installation; default `a`. Names are
  1 to 40 lowercase letters, digits or `-`.
- `--app-moves oneHop|off` (`up`, `test`): `off` accepts only declared transitions, to audit the
  navigation map. The default run is the gate.
- `--format json|dot|declaration` (`exec`): `json`, the default, prints the response; `dot`
  renders a `map` result as a Graphviz graph; `declaration` prints the map the app declares,
  without the live fields, as a map file. `dot` and `declaration` render only `map`. Options go
  before the app's command: `exec --format declaration map > HeadlessMap.json` writes the map
  file.
- `--no-build` (`test`) uses the app already built.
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

### headless.json

Relative paths resolve against the file's directory; an unknown key is an error.

| Key | Default | Meaning |
|-|-|-|
| `app` | required | The iOS Simulator `.app` bundle to install. |
| `build` | none: `build` and `test` refuse; use `test --no-build` | An argv array, run without a shell in the file's directory. `{destination}` in any element becomes the device's UDID. The build does not inherit `SDKROOT`, `CPATH` or `LIBRARY_PATH`, which `swift run` sets for the Mac. |
| `bundleIdentifier` | `CFBundleIdentifier` from the app's Info.plist | The app to launch. |
| `devicePrefix` | `headless-` | Names every device the tool uses; must end with `-`. |
| `scenarios` | `HeadlessScenarios` | The directory `test` reads. |
| `map` | none: the route checks before a run are skipped | A checked-in copy of the navigation map the app declares (`{"routes": […]}`), written with `exec --format declaration map > HeadlessMap.json`. `test` and `test --lint` check every route the scenarios name against it before anything is built, and, when it has a catalog, every `perform`'s action and arguments. Regenerate it when the adapter's map changes. |

A scenario installation's `launch` block takes `arguments` for the app and `stage`, fixture files
copied into the app's data container before every launch, relaunches included; see
[docs/SCENARIOS.md](docs/SCENARIOS.md#installations-and-launch).

### More than a file: conform to `HeadlessProject`

A project that needs more writes its own tool: a macOS executable that links
`HeadlessSimulatorLauncher` and conforms a type to `HeadlessProject`. Only `app` is required;
every other requirement has the default `headless.json` uses. `upOptions` adds `up` options that
fill the launch block. `prepareLaunch` turns that block, or a scenario's `launch`, into the app's
arguments and a `stage` closure that writes into the app's data container before every launch.
`accept` checks the handshake; throw to refuse, and the tool closes the connection and terminates
the app. `build(destination:)` runs your build; call `destination()` only when you need the
device, since it may create one. `willInstall` runs before every install,
`validateWorkingDirectory` before every command, and `invocation` names the tool in hints.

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
  `.package(url: …, exact: "1.0.0-rc.3", traits: ["HeadlessHost"])`.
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

### Check it

`scripts/check-footprint.sh <Release product> --control <Debug product>` reads every Mach-O file
in a product (an `.app`, an `.xcarchive`, a directory or one file) and prints one line per file,
then the totals. This is its output for `Examples/CounterApp`:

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

CI runs it on `Examples/CounterApp` (`scripts/check-example-footprint.sh`), which links the
products an app does and also requires 0 imports, since the example links nothing else. It checks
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

## Test

```sh
scripts/test.sh                     # swift test, at least 260 tests, none skipped
scripts/check-example.sh            # builds CounterApp and runs its scenarios in the Simulator
scripts/check-example-footprint.sh  # builds the iOS example in Debug and Release; checks the Release footprint
scripts/check-host-build.sh         # -c release with and without the HeadlessHost trait, headless included
```

`scripts/check-example.sh` needs Xcode and an iOS Simulator runtime, so `scripts/test.sh` does
not run it.

## License

MIT. See [LICENSE](LICENSE).
