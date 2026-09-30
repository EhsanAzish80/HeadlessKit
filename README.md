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
| `headless` (executable) | `HeadlessSimulatorLauncher` | The command line over `headless.json`: build, up, exec, down, reset, test |

An app links `HeadlessKit` and `HeadlessKitUI`. The other products are for host tools and tests.
No third-party dependencies. iOS 17 and macOS 14 or later; Swift tools 6.1 (Xcode 16.3 or later).

## Quick start

1. Add the package to the app's Xcode project ([Install](#install)) and link `HeadlessKit` and
   `HeadlessKitUI` to the app target.
2. Write an adapter over your model, like `CounterHeadless.swift` in
   [Adopt in a SwiftUI app](#adopt-in-a-swiftui-app), and serve it from the window:
   `CounterView(counter: counter).headless { counter }`, under `#if DEBUG`.
3. Beside the Xcode project, describe the app in `headless.json`. This is `Examples/CounterApp`'s:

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

5. Run it from the app's directory. Any checkout of the kit at the pinned version will do; the
   repository is private. `swift run` keeps your working directory, so the tool finds your files.

```sh
gh repo clone aiarcheology-com/HeadlessKit ../HeadlessKit -- --branch v1.0.0
swift run --package-path ../HeadlessKit headless test
```

`test` builds the app, then runs each scenario in the iOS Simulator, on devices named
`<devicePrefix><installation>` (here `headlesskit-counter-a`). The tool creates and erases those
devices and touches no other.

## Install

```swift
.package(url: "https://github.com/aiarcheology-com/HeadlessKit.git", exact: "1.0.0")
```

The repository is private: resolving it needs GitHub credentials for git over HTTPS, for
example `gh auth setup-git`.

## Adopt in a SwiftUI app

Link `HeadlessKit` and `HeadlessKitUI`. Then write an adapter over the model your views already
use, and swap the window's content when the app is launched with `-interface headless`. This is
all of `Examples/CounterApp`'s headless code, an iOS app:

```swift
// CounterHeadless.swift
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
        [
            HeadlessAction("increment", summary: "Add one.") { [counter] _ in
                counter.increment()
                return nil
            },
            HeadlessAction("reset", summary: "Back to zero.") { [counter] _ in
                counter.reset()
                return nil
            }
        ]
    }
}
#endif

// CounterApp.swift
import SwiftUI
import HeadlessKitUI

// In the App's body
WindowGroup {
    #if DEBUG
    CounterView(counter: counter)
        .headless { counter }
    #else
    CounterView(counter: counter)
    #endif
}
```

- `currentScreen()` derives the screen from app state on every call. Each screen gives its
  `state()` and the `actions()` legal now; each action calls the same model methods the view
  calls, and returns once their effect has completed.
- `.headless` replaces the view with one status line and serves the application over a loopback
  `HeadlessServer`. It publishes `{host, port, token}` to `HeadlessEndpoint.defaultFile`
  (`Headless/endpoint.json` in Application Support), where the launching tool reads it. An iOS
  app keeps that default: its container is its own. An unsandboxed Mac app shares that directory
  with every other app, so it passes its own `endpointFile:`.
- The server belongs to the process: it starts once, the first time the view appears, and runs
  until the process ends. A second window shows the same status. `application` runs once; throw
  `HeadlessRefusal` from it to refuse serving (say, against a production backend). `onStatus`
  reports each status change for your own logging.
- An app with a separate headless `App` uses `HeadlessServerView { … }` as its window's content.
- `HeadlessLaunch` reads `-interface ui|headless` and `-headlessAppMoves oneHop|off`; its
  `arguments` are what a launching tool passes.
- **One `#if DEBUG` at the call site.** In Release the kit compiles to nothing, so `.headless`
  does not exist there, and neither do your adapter types. The kit offers no Release no-op
  stand-in on purpose: a stub that compiled in Release would put kit symbols back into the
  binary, and it would still need your adapter types, which are Debug-only too.
- **`import HeadlessKitUI` needs no guard.** In Release the module is empty but still exists, so
  its import resolves and brings in nothing.
- Drive it with `headless` (below), `HeadlessClient` or `ScenarioRunner`, or in-process with
  `InProcessDriver`. `Tests/HeadlessKitTests/CounterApp.swift` exercises every shape the session
  handles.

## Drive it from the command line

`headless` builds the app, installs it on a Simulator device of its own and sends it commands.
Run it from the directory that holds `headless.json`:
`swift run --package-path <kit checkout> headless <command>`.

| Command | What it does |
|-|-|
| `build` | Runs the project's build for installation `a`'s device. |
| `up` | Installs and launches the headless app on an installation's device, keeping its data. Prints the app's handshake metadata. |
| `exec <command>` | Sends one command to a running app and prints the JSON response: `help`, `state`, `actions`, `map`, `goto <route>`, `perform <action> [k=v…]`, `wait <condition> [k=v…] [timeout=s]`. |
| `down` | Quits the app and shuts the device down, keeping its data. |
| `reset` | Erases the device: the next launch is a fresh install. |
| `test [file…]` | Builds, then runs each scenario on freshly erased devices. With no files, every `*.json` in the scenarios directory, sorted by name. |

- `--state <name>` (`up`, `exec`, `down`, `reset`) names the installation; default `a`. Names are
  1 to 40 lowercase letters, digits or `-`.
- `--app-moves oneHop|off` (`up`, `test`): `off` accepts only declared transitions, to audit the
  navigation map. The default run is the gate.
- `--format json|dot` (`exec`): `dot` renders a `map` result as a Graphviz graph. Options go before
  the app's command: `exec --format dot map`.
- `--no-build` (`test`) uses the app already built. `--lint` (`test`) only checks the scenarios'
  routes against the navigation map: no build, no Simulator.
- Exit codes: 0 on success; 64 for a usage error: a bad command line (an unknown command or
  option, a missing or bad option value), a `headless.json` that is missing or cannot be read
  (an unknown key included), or a step the tool cannot take yet (no build, no device, the app not
  running, no scenarios); 1 for everything else: a failed scenario, a non-ok `exec` response, an
  `exec` command the command line rejects (`exec frob`, `exec --format dot state`), a refused
  handshake.

`headless.json` keys. Relative paths resolve against the file's directory; an unknown key is an
error.

| Key | Default | Meaning |
|-|-|-|
| `app` | required | The iOS Simulator `.app` bundle to install. |
| `build` | none: `build` and `test` refuse; use `test --no-build` | An argv array, run without a shell in the file's directory. `{destination}` in any element becomes the device's UDID. |
| `bundleIdentifier` | `CFBundleIdentifier` from the app's Info.plist | The app to launch. |
| `devicePrefix` | `headless-` | Names every device the tool uses; must end with `-`. |
| `scenarios` | `HeadlessScenarios` | The directory `test` reads. |
| `map` | none: `test` skips the static route check, and `test --lint` is a usage error | A checked-in JSON copy of the navigation map (`{"routes": […]}`). |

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
  `.package(url: …, exact: "1.0.0", traits: ["HeadlessHost"])`.
- **The launcher and `headless` are gated too.** They are host products an app never links. A
  release build of `headless` needs `--traits HeadlessHost`; without it, `headless` exits 1 and
  says so. `swift run` builds in debug and needs nothing.
- **Never enable `HeadlessHost` in an app.** Traits are unified across a package graph: if any
  package the app depends on enables it, the kit compiles into the app's Release build too.
- **Build configurations.** Only a configuration that defines `DEBUG` compiles the kit: Xcode's
  `Debug`, or SwiftPM's `-c debug`. Xcode is understood to define it for package targets only in
  a configuration named `Debug`; any other name (a custom `Staging`, say) gets empty modules. Only
  `Debug` and `Release` are tested.
- **Check it.** `scripts/check-footprint.sh <Release product> --control <Debug product>` scans
  every Mach-O for symbols naming the kit, kit module-name strings, the kit's endpoint path and
  any `--string` you pass, such as your own endpoint path, and requires 0 of each. It also prints imported `NWListener`
  symbols without judging them, since another dependency of your app may use `NWListener` too. Run it on an `.xcarchive`, or on a build
  product beside its dSYMs: a Release product is stripped, so symbols come from the dSYM, and a
  stripped binary without one fails the check. The Debug control must show every count above 0.
  CI runs it on `Examples/CounterApp` (`scripts/check-example-footprint.sh`), which links the
  products an app does, and checks the trait build (`scripts/check-host-build.sh`), which also
  shows every module, `HeadlessScenario` included, empty in a release build without the trait. `SourceGateTests` fails when a source file under
  `Sources/` is not gated from its first line of code to its last.
- **Tests** build in Debug. A release test build needs the trait:
  `swift test -c release --traits HeadlessHost`.

## Versioning

From 1.0.0 the Swift API follows [Semantic Versioning](https://semver.org), and every 1.x release
speaks wire protocol version 1 (`HeadlessProtocol.version`). An additive wire change stays
version 1, so a peer ignores fields it does not know and accepts error codes it does not know.
Only a change an older peer would misread makes version 2. A server that cannot serve the
client's version answers its hello with a `protocolMismatch` error and closes the connection; a
version 2 server may still serve a version 1 client at version 1. See [CHANGELOG.md](CHANGELOG.md).

## Test

```sh
scripts/test.sh                     # swift test, at least 210 tests, none skipped
scripts/check-example-footprint.sh  # builds the iOS example in Debug and Release; checks the Release footprint
scripts/check-host-build.sh         # -c release with and without the HeadlessHost trait, headless included
```

## License

MIT. See [LICENSE](LICENSE).
