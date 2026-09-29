# HeadlessKit

Operate a real app **without its UI**. An agent or a test sends commands and reads JSON back,
while the app runs its real models, persistence and backends.

| Product | Depends on | Purpose |
|-|-|-|
| `HeadlessKit` | Foundation | Screen/action model, `HeadlessSession`, wire types, `InProcessDriver` |
| `HeadlessKitTransport` | Network.framework | `HeadlessServer` (loopback JSON Lines) and `HeadlessClient` |
| `HeadlessScenario` | `HeadlessKit` | Declarative JSON scenarios and `ScenarioRunner` |

No third-party dependencies. iOS 17 and macOS 14 or later.

## Install

```swift
.package(url: "https://github.com/aiarcheology-com/HeadlessKit.git", exact: "0.1.0")
```

The repository is private: resolving it needs GitHub credentials for git over HTTPS, for
example `gh auth setup-git`.

## Adopt

1. Implement `HeadlessApplication` over your existing state objects. `currentScreen()` derives
   the screen from app state on every call.
2. Give each screen its `state()` and the `actions()` that are legal now; each action awaits its
   own completion.
3. In a debug-only launch mode, serve a `HeadlessSession` over `HeadlessServer` and drive it
   with `HeadlessClient` or `ScenarioRunner`.

`Tests/HeadlessKitTests/CounterApp.swift` is a complete small adopter.

## Test

```sh
swift test
```

## License

MIT. See [LICENSE](LICENSE).
