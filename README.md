# HeadlessKit

**Let AI agents and tests drive your iOS app through typed actions and JSON state: no screen
scraping, no tap coordinates, no flaky selectors.**

Your app declares what each screen shows (`state`) and what a user can do there (`actions`).
HeadlessKit serves that from a Debug build over a local, token-protected connection. The
`headless` tool, declarative JSON scenarios and an MCP server for agents drive it in the iOS
Simulator. The app runs its real models, persistence and backends; use test accounts.

```
 agent (MCP) ─┐                            ┌─────────── your app (Debug) ───────────┐
 scenarios ───┼─► headless ──loopback──►   │ route: "search"                        │
 you (CLI) ───┘     tool     JSON Lines    │ state: { "query": "ap", "matches": 3 } │
                                           │ actions: set-query, open-first, …      │
                                           └────────────────────────────────────────┘
```

**Why it holds up**

- **Deterministic.** An action returns once its effect has landed; the response is the state
  after it. Scenarios assert by JSON pointer, not by pixels.
- **Discoverable.** Every action carries its summary, typed parameters and where it can lead, so an
  agent can explore an app it has never seen. The navigation map can be checked into the repo
  and linted.
- **Nothing in Release.** The kit compiles to empty modules outside Debug, and CI proves it on
  every example app's Release build ([Release footprint](docs/GUIDE.md#release-footprint)).
- **No dependencies.** Foundation, Network.framework and SwiftUI or UIKit only.

**Requirements** · Xcode 16.3 or later (Swift tools 6.1). Apps from iOS 16 or macOS 14. The tool
runs on a Mac with an iOS Simulator runtime.

## Quick start

From your app's directory, with the kit checked out into `.build/` (use the tag your app
resolves; the version line is in the [changelog](CHANGELOG.md)):

```sh
git clone https://github.com/aiarcheology-com/HeadlessKit.git .build/HeadlessKit
alias headless='swift run --package-path .build/HeadlessKit headless'

headless init      # headless.json, a smoke scenario and a starter adapter, from your Xcode project
headless doctor    # checks Xcode, runtimes, linking, deployment targets and Debug guards
headless test      # builds, boots a Simulator of its own, runs every scenario
```

`init` prints the two things it leaves to you: add the package to the app target (File > Add
Package Dependencies…, `https://github.com/aiarcheology-com/HeadlessKit.git`, from `1.0.0`), and
serve the adapter from your window:

```swift
#if DEBUG
ContentView().headless { HeadlessStarter.shared }
#else
ContentView()
#endif
```

Try it on the examples first, without touching your app:

```sh
scripts/check-example.sh --lint                      # no Simulator needed
scripts/check-example.sh --session auto              # SwiftUI, model adapter
scripts/check-example.sh ProbesApp --session auto    # SwiftUI, all @State, view probes
scripts/check-example.sh UIKitCounterApp --session auto
```

## Describe your app: three ways

**1. An adapter over your models**: the default, fastest and most deterministic. Views are
replaced by a status line; the adapter calls the same model methods the buttons call.

```swift
#if DEBUG
import HeadlessKit

extension Counter: HeadlessApplication {
    func currentScreen() -> any HeadlessScreen { CounterScreen(counter: self) }
}

struct CounterScreen: HeadlessScreen {
    let counter: Counter
    var route: Route { "counter" }
    func state() -> JSONValue { ["count": JSONValue(counter.count)] }
    func actions() -> [HeadlessAction] {
        [HeadlessAction("increment", summary: "Add the step.") { counter.increment() }]
    }
}
#endif
```

**2. View probes, when the state lives in `@State`**: no model refactor. Views stay mounted
and report what they show; written inline, compiled to nothing in Release
([proposal](docs/proposals/VIEW-PROBES.md), experimental).

```swift
List(matches, id: \.self) { NavigationLink($0, value: $0) }
    .searchable(text: $query)
    .headlessRoute("list")
    .headlessState("query", $query)                 // a Binding: readable and settable
    .headlessState("matches", encoding: matches)    // any Encodable, read only
    .headlessAction("open-first", summary: "Open the first match.", leadsTo: ["detail", "list"]) {
        if let first = matches.first { path.append(first) }
    }

// The window, in Debug: ContentView().headlessProbes(), optionally with an adapter to merge.
```

**3. UIKit**: the views stay live and the adapter drives the view controllers through what their
controls call. See [UIKit](docs/UIKIT.md).

Adapters and probes mix: probes win on the route they name, the adapter serves the rest, so an
app can move one screen at a time.

## Drive it

| Command | |
|-|-|
| `init`, `doctor` | Set up an app, then check the setup. |
| `test [--lint] [--session auto]` | Build and run scenarios on fresh Simulators; `--lint` checks them without one. |
| `up`, `exec <command>`, `down` | Launch, send one command (`state`, `perform <action> k=v`, `goto <route>`, `wait …`), quit. |
| `mcp` | Serve the running app to an agent as MCP tools over stdio. |
| `record`, `run`, `watch` | Turn commands into a scenario, replay one, stream events. |

A scenario is a JSON file of steps and expectations:

```json
{ "schemaVersion": 1, "name": "counter", "installations": { "a": {} },
  "steps": [ { "on": "a", "perform": { "action": "increment" },
               "expect": [ { "route": "counter" }, { "equals": { "pointer": "/state/count", "value": 1 } } ] } ] }
```

**For agents:** start the app (`headless up --session agent-1`), then point an MCP client at the
`headless` executable with arguments `["mcp", "--session", "agent-1"]` and the app's directory as
its working directory. Agents get `headless_get_state`, `headless_perform_action`,
`headless_navigate`, `headless_wait`, `headless_run_scenario` and the navigation map
([Automation](docs/AUTOMATION.md#agent-tools)).

## Safety

The listener binds to loopback only, takes a fresh 256-bit token per launch, and publishes it in
an owner-only file. Keep adapters under `#if DEBUG`, use test accounts, and review an unfamiliar
checkout's `headless.json` build command before running it. Details: [Security](SECURITY.md).

## Release footprint

App code uses the kit in Debug builds only. Every kit source file is gated, so a Release build
links empty modules; the probe markers are the one exception, and in Release each compiles to
`self`. The footprint check counts kit symbols, module names and strings in a Release product and
requires zero, against a Debug control that must see the kit. Run it on your own app:
[Check it](docs/GUIDE.md#check-it).

## Documentation

| | |
|-|-|
| [Guide](docs/GUIDE.md) | Everything: install, adopting in SwiftUI, live views, the CLI, `headless.json`, versioning. |
| [Scenarios](docs/SCENARIOS.md) | The scenario format, expectations, captures, lint. |
| [API](docs/API.md) | Every type an adapter uses, errors, moves and the navigation map. |
| [UIKit](docs/UIKIT.md) | Adopting in a UIKit app. |
| [Automation](docs/AUTOMATION.md) | Live sessions, MCP tools, recording, Simulator resources. |
| [View probes](docs/proposals/VIEW-PROBES.md) | State from views without a model refactor (experimental). |

## Versioning

[Semantic Versioning](https://semver.org): every 1.x release keeps the 1.0.0 Swift API, and the wire
protocol has its own version. See the [changelog](CHANGELOG.md) and
[Versioning](docs/GUIDE.md#versioning).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Keep the package dependency-free and every new source file
gated.

## License

MIT. See [LICENSE](LICENSE).
