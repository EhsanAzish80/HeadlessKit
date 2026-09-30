# Changelog

This project follows [Semantic Versioning](https://semver.org). From 1.0.0 on, only a major
version breaks the Swift API. The wire protocol has its own version, `HeadlessProtocol.version`:
every 1.x release speaks version 1.

## 1.0.0 (unreleased)

- **The host side.** `HeadlessSimulatorLauncher`, a new macOS host library, builds, installs,
  launches and drives an app in the iOS Simulator, on devices named `<devicePrefix><installation>`
  that it creates and erases and no others. `HeadlessProject` describes one app; every
  requirement but `app` has a default. `HeadlessTool.run(_:project:)` runs `build`, `up`, `exec`,
  `down`, `reset` and `test`, reading its project only when a command needs it, so `help` works
  where the project does not load, and `HeadlessTool.exitCode(for:)` maps usage errors to 64 and other
  failures to 1.
- **The `headless` executable** reads `headless.json` from the working directory, so an adopter
  writes no host code: `swift run --package-path <kit> headless test`. A release build without
  the `HeadlessHost` trait exits 1 and says so.
- **`HeadlessRouteLint`** is public in `HeadlessScenario`: a unit test can check that every
  committed scenario names routes a checked-in navigation map declares.
- **Breaking:**
  - `Command.actions` is removed. The wire word `actions` is still accepted and reads as `.state`,
    which answers the same.
  - Package access, no longer public: `HeadlessSession`'s `enqueue`, `enqueueRejection` and `reject`, the
    `NavigationMap` suggestion helpers, and `RouteCheck`.
  - No longer public: `HeadlessServer.makeToken`, `HeadlessServer.defaultHandshakeTimeout` and
    `HeadlessClient.closeGracePeriod`.
- `RawRepresentable<String>` overloads let an app's route enum reach `Route`, the navigation map
  declarations and `navigatesTo` without `rawValue`. `HeadlessWait.until` has its own tests.
- `Examples/CounterApp` is an iOS app in an Xcode project, driven by a `headless.json` and one
  scenario with no host code. Its `import HeadlessKitUI` needs no `#if DEBUG`. The footprint check
  builds it for the iOS Simulator.
- **SemVer from here.** The Swift API follows Semantic Versioning, and 1.x speaks wire protocol
  version 1. An additive wire change (a new command, optional field, error code or metadata)
  stays version 1, so a peer ignores fields and accepts error codes it does not know. Only a
  change an older peer would misread makes version 2. A server that cannot serve the client's
  version answers its hello with a `protocolMismatch` error and closes the connection; a version
  2 server may serve a version 1 client by answering at version 1, and then sends it nothing only
  version 2 defines.

## 0.3.0 (unreleased)

- **`HeadlessKitUI`**, a new optional product for SwiftUI apps: `.headless(when:)` swaps a window's
  content for a status line and serves the application; `HeadlessServerView` does the same for an
  app with a separate headless `App`. The server belongs to the process and starts once.
- **`HeadlessLaunch`** reads `-interface ui|headless` and `-headlessAppMoves`, and gives a
  launching tool the same arguments back. **`HeadlessRefusal`** refuses a launch.
- **`HeadlessEndpoint.defaultFile`** and **`.containerPath`**: the one place the endpoint path is
  declared.
- `Examples/CounterApp` replaces `Examples/FootprintApp`: the smallest SwiftUI adopter, and the
  subject of the Release-footprint check, which now covers `HeadlessKitUI` and counts the kit's
  endpoint path itself. `SourceGateTests` checks balanced conditional depth in every module.
- Additive, but the new public names `HeadlessLaunch`, `HeadlessRefusal` and `HeadlessStatus` can
  make an adopter's own type of the same name ambiguous where both modules are imported.
- Doc comments no longer cite the app the kit came from.

## 0.2.0 (unreleased)

- **Zero Release footprint.** Every source file compiles only under `DEBUG || HeadlessHost`, so
  an app's Release build links three empty modules: no server, no listener, no `Network` import.
- **Breaking:** code that uses the kit outside `#if DEBUG` no longer compiles in Release. Keep
  adapter files under `#if DEBUG`, or, for a host tool, enable the new `HeadlessHost` trait.
- **Breaking:** Swift tools version 6.1 (Xcode 16.3 or later), for the trait.
- `scripts/check-footprint.sh` checks a Release product for the kit, with a Debug control;
  an example app and a CI job run it, and a second check covers the trait build.
  `SourceGateTests` keeps every source file gated (129 tests).

## 0.1.0 (2026-09-30)

- First release as a standalone package. The three products `HeadlessKit`,
  `HeadlessKitTransport` and `HeadlessScenario` and their tests move here from the ML Browser
  repository, with their git history. The code is unchanged: wire protocol v1, 128 tests.
