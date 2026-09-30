# HeadlessKit

Operate a real app **without its UI**. An agent or a test sends commands and reads JSON back,
while the app runs its real models, persistence and backends.

| Product | Depends on | Purpose |
|-|-|-|
| `HeadlessKit` | Foundation | Screen/action model, `HeadlessSession`, wire types, `InProcessDriver` |
| `HeadlessKitTransport` | Network.framework | `HeadlessServer` (loopback JSON Lines) and `HeadlessClient` |
| `HeadlessScenario` | `HeadlessKit` | Declarative JSON scenarios and `ScenarioRunner` |

No third-party dependencies. iOS 17 and macOS 14 or later; Swift tools 6.1 (Xcode 16.3 or later).

## Install

```swift
.package(url: "https://github.com/aiarcheology-com/HeadlessKit.git", exact: "0.2.0")
```

The repository is private: resolving it needs GitHub credentials for git over HTTPS, for
example `gh auth setup-git`.

## Adopt

1. Implement `HeadlessApplication` over your existing state objects. `currentScreen()` derives
   the screen from app state on every call.
2. Give each screen its `state()` and the `actions()` that are legal now; each action awaits its
   own completion.
3. In a debug-only launch mode, serve a `HeadlessSession` over `HeadlessServer` and drive it
   with `HeadlessClient` or `ScenarioRunner`. Keep every file that uses the kit under
   `#if DEBUG`: in Release the kit's modules are empty (below).

`Tests/HeadlessKitTests/CounterApp.swift` is a complete small adopter.

## Release footprint

An app's Release build carries nothing of the kit, with no workaround in the app. Every source
file compiles only under `#if DEBUG || HeadlessHost`, so in Release the three modules are empty:
`import HeadlessKit` still resolves, and there is no server, no listener and no `Network` import
to link. Xcode links package products into every configuration, and dead-stripping keeps Swift
type metadata, so gating the app's own calls alone would not remove the kit.

- **Host tools.** A command-line tool or scenario runner that needs the client and runner in a
  `-c release` build enables the `HeadlessHost` trait:
  `.package(url: …, exact: "0.2.0", traits: ["HeadlessHost"])`.
- **Never enable `HeadlessHost` in an app.** Traits are unified across a package graph: if any
  package the app depends on enables it, the kit compiles into the app's Release build too.
- **Build configurations.** Only a configuration that defines `DEBUG` compiles the kit: Xcode's
  `Debug`, or SwiftPM's `-c debug`. Xcode is understood to define it for package targets only in
  a configuration named `Debug`; any other name (a custom `Staging`, say) gets empty modules. Only
  `Debug` and `Release` are tested.
- **Check it.** `scripts/check-footprint.sh <Release product> --control <Debug product>` scans
  every Mach-O for symbols naming the kit, kit module-name strings and any `--string` you pass,
  such as your endpoint path, and requires 0 of each. It also prints imported `NWListener`
  symbols without judging them, since another dependency of your app may use `NWListener` too. Run it on an `.xcarchive`, or on a build
  product beside its dSYMs: a Release product is stripped, so symbols come from the dSYM, and a
  stripped binary without one fails the check. The Debug control must show every count above 0.
  CI runs it on `Examples/FootprintApp` (`scripts/check-example-footprint.sh`) and checks the
  trait build (`scripts/check-host-build.sh`). `SourceGateTests` fails when a source file under
  `Sources/` is not gated from its first line of code to its last.
- **Tests** build in Debug. A release test build needs the trait:
  `swift test -c release --traits HeadlessHost`.

## Test

```sh
scripts/test.sh                     # swift test, at least 129 tests, none skipped
scripts/check-example-footprint.sh  # Release footprint of the example adopter
scripts/check-host-build.sh         # -c release with and without the HeadlessHost trait
```

## License

MIT. See [LICENSE](LICENSE).
