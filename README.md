# HeadlessKit

Drive a SwiftUI or UIKit app from a test, a terminal, or an AI agent. Your adapter describes
the current screen and exposes actions. HeadlessKit runs those actions in the app and returns
the resulting state as JSON.

This scenario runs against [CounterApp](Examples/CounterApp). It increments the counter once
and checks both the screen and the new count.

```json
{
  "schemaVersion": 1,
  "name": "increment",
  "installations": { "a": {} },
  "steps": [
    {
      "perform": { "action": "increment" },
      "expect": [
        { "route": "counter" },
        { "equals": { "pointer": "/state/count", "value": 1 } }
      ]
    }
  ]
}
```

The app uses its real models, storage and backends. **Use test accounts and data you can reset.**
The adapter determines what a client can see and do.

## Quick start

On a Mac with Xcode selected, try the [SwiftUI example](Examples/CounterApp).
This builds the CLI and checks the scenarios against the navigation map without starting a Simulator.

```sh
git clone https://github.com/aiarcheology-com/HeadlessKit.git
cd HeadlessKit
scripts/check-example.sh --lint
```

With an iOS Simulator runtime installed, run either example end to end. Each command creates
a disposable Simulator and removes it when finished.

```sh
scripts/check-example.sh --session auto
scripts/check-example.sh UIKitCounterApp --session auto
```

CounterApp exercises deep links and SwiftUI view lifecycles. [UIKitCounterApp](Examples/UIKitCounterApp)
checks the state after a chain of animations. **Keep `--session auto` in these examples.**
Without it, `test` can erase an existing Simulator with the configured name.

## Install

Requires Swift tools 6.1 (Xcode 16.3 or later) and iOS 16 or macOS 14 or later.
Serving requires iOS 17 or later. The lower deployment target is unreleased.
HeadlessKit has no third-party dependencies.

In Xcode, choose **File → Add Package Dependencies** and enter
`https://github.com/aiarcheology-com/HeadlessKit.git`. Choose **Up to Next Major Version**
from `1.0.0`. For Swift Package Manager, add this dependency to `Package.swift`.

```swift
.package(url: "https://github.com/aiarcheology-com/HeadlessKit.git", from: "1.0.0")
```

Link the products for your app and keep adapter code under `#if DEBUG`.

| App | Products | How it works |
|-|-|-|
| [SwiftUI](docs/SWIFTUI.md) | `HeadlessKit` and `HeadlessKitUI` | Drive the model with views replaced by default. [Live views](docs/SWIFTUI.md#keep-the-views--headlessviews-live) keep lifecycle callbacks running. |
| [UIKit](docs/UIKIT.md) | `HeadlessKit` and `HeadlessKitUIKit` | Drive the running view controllers, including apps that host SwiftUI views. |

Follow [Try it in your app](docs/INSTALL.md#try-it-in-your-app) to write your first adapter,
configure `headless.json` and run a scenario.

## Versioning

Use the same version for the app and CLI. The [1.3.0 guide](https://github.com/aiarcheology-com/HeadlessKit/blob/v1.3.0/README.md)
covers the latest tag. This README tracks `main`. For [unreleased features](CHANGELOG.md#unreleased)
including MCP, recordings and disposable Simulator sessions, use the same checkout for both.

## Release footprint

In Release, the app links empty kit modules. Keep the `HeadlessHost` trait exclusive to host
tools. Enabling it anywhere in the app’s dependency graph includes the kit in Release.
[Check the app binary](docs/RELEASE.md#check-it) before shipping.

## Documentation

| Task | Guide |
|-|-|
| Set up an app or local Swift package | [Installation and first scenario](docs/INSTALL.md) |
| Write an adapter | [SwiftUI](docs/SWIFTUI.md) · [UIKit](docs/UIKIT.md) · [API reference](docs/API.md) |
| Describe routes and transitions | [Navigation maps](docs/API.md#moves) |
| Build, launch and inspect the app | [CLI commands](docs/CLI.md) · [headless.json](docs/CLI.md#headlessjson) |
| Test a workflow and read its report | [Scenarios](docs/SCENARIOS.md) |
| Connect an agent or record a session | [Live automation and MCP](docs/AUTOMATION.md) |
| Verify a release | [Build checks and compatibility](docs/RELEASE.md) |

## Contributing

See [Contributing](CONTRIBUTING.md) for tests and pull requests, [Security](SECURITY.md) for
private reporting and the [changelog](CHANGELOG.md) for release history.

[MIT license](LICENSE)
