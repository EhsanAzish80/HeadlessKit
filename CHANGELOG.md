# Changelog

This project follows [Semantic Versioning](https://semver.org). Before 1.0, a minor version may
break the Swift API. The wire protocol has its own version, `HeadlessProtocol.version`.

## 0.2.0 (unreleased)

- **Zero Release footprint.** Every source file compiles only under `DEBUG || HeadlessHost`, so
  an app's Release build links three empty modules: no server, no listener, no `Network` import.
- **Breaking:** code that uses the kit outside `#if DEBUG` no longer compiles in Release. Keep
  adapter files under `#if DEBUG`, or, for a host tool, enable the new `HeadlessHost` trait.
- **Breaking:** Swift tools version 6.1 (Xcode 16.3 or later), for the trait.
- `scripts/check-footprint.sh` checks a Release product for the kit, with a Debug control;
  `Examples/FootprintApp` and a CI job run it, and a second check covers the trait build.
  `SourceGateTests` keeps every source file gated (129 tests).

## 0.1.0 (2026-09-30)

- First release as a standalone package. The three products `HeadlessKit`,
  `HeadlessKitTransport` and `HeadlessScenario` and their tests move here from the ML Browser
  repository, with their git history. The code is unchanged: wire protocol v1, 128 tests.
