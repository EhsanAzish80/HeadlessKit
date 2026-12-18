# Proposal: view probes — headless state without moving it out of the views

Status: prototype on a fork, for discussion. Opt-in and additive: nothing about the adapter path
changes.

## The problem

The adapter reads models. That is the right default: it is deterministic, fast, and needs no
rendering. But it is the only way in, and an app whose state lives in view `@State` (search text,
loads, navigation paths, query results) has to move that state into models before it gets any
value. The README's own measurement: about 1,100 lines moved for 14 routes in one adoption. Live
views (`-headlessViews live`) do not help today, since the kit still reads only what the adapter
reads.

## The idea

With live views the screens are mounted, so they can say what they show and what they can do.
Three modifiers, written inline with no `#if DEBUG` at the call site:

```swift
struct SearchView: View {
    @State private var query = ""
    @State private var results: [Item] = []

    var body: some View {
        List(results) { ItemRow(item: $0) }
            .searchable(text: $query)
            .headlessRoute("search")
            .headlessState("query", $query)              // a Binding: read, and settable
            .headlessState("resultCount", results.count) // a value: read only
            .headlessAction("submit", summary: "Run the search.") { await search() }
    }
}
```

and one line at the window, in place of an adapter:

```swift
#if DEBUG
ContentView().headlessProbes()
#else
ContentView()
#endif
```

A client sees exactly what it sees from an adapter: a route, a `state` object, typed actions.
Scenarios, MCP tools, recordings and the wire protocol are unchanged.

## Semantics

- **Registration follows the view's life.** A probe registers on `onAppear` and leaves on
  `onDisappear`. An action is offered only while its view is on screen, which is the kit's own
  rule for adapters ("offered only while its control is visible and enabled").
- **The current route** is the most recently appeared `headlessRoute` still on screen. A pushed
  screen or a sheet replaces it; popping or dismissing brings the one below back.
- **A probe belongs to the route that is current when it appears**, resolved on the next main-actor
  turn so that modifier order on one view does not matter. A probe that appears under no route
  belongs to the app as a whole and is part of every screen.
- **A Binding is writable.** `headlessState("query", $query)` adds `set-query` with one typed
  `value` parameter (`string`, `integer`, `number` or `boolean`, from the Binding's type).
  `headlessState(_:encoding:)` takes any `Encodable`, read only.
- **Actions declare where they land.** `headlessAction(_:summary:leadsTo:perform:)`: an empty
  `leadsTo` is `.stays`; otherwise each name is a `.route`. The session checks landings as it
  does for an adapter's inline actions. A `set-…` action declares `.stays`: navigation driven by
  a Binding (`isPresented`) belongs in an action with `leadsTo`.
- **Mixing with an adapter.** `headlessProbes(fallback:)` takes an adapter. When probes name a
  route, they make the screen; when that route is also the adapter's current one, the adapter's
  state and actions are merged in, probes winning on a name. With no probe route on screen, the
  adapter's screen is served as is. An app can migrate screen by screen, in either direction.
- **Probes force live views** (`.headlessProbes` serves with `HeadlessViews.live` and its
  transition-aware settle), since a replaced view registers nothing.

## The Release footprint

Today every source file is wholly gated, so a Release build links empty modules. Inline modifiers
cannot be: a call site must compile in Release without `#if DEBUG`. The proposal keeps the
guarantee's intent, *nothing of the kit runs or is linked in Release*, with one exception that
is held to a fixed shape:

- One file, `HeadlessKitProbes/ProbeMarkers.swift`, is not wholly gated: its Debug branch is the
  modifiers, and its Release branch declares the same methods, each `@_alwaysEmitIntoClient`,
  returning `Self` with a body of `self`. A first version returned `some View` in Release too; the
  footprint check on ProbesApp found 16 symbols (the opaque result types survive optimization), so
  Release returns `Self`: nothing is left to keep.
- Everything that does anything (the registry, the modifiers, the application) is in a wholly
  gated file, as before.
- `SourceGateTests` holds the markers file to that shape: in Release no type and no stored value,
  every method `@_alwaysEmitIntoClient`, returning `Self`, with a body of `self`, and the same
  method names as the Debug branch.
- `check-footprint.sh` counts the new module's name like the others, so a leak fails the existing
  Release footprint job once an example uses a probe.

`@_alwaysEmitIntoClient` is underscored, but SwiftUI and the standard library use it for exactly
this (back-deployed `View` modifiers). If that is unacceptable, the fallback is `@inlinable`,
which leaves a few empty function symbols in the module.

The Debug and Release signatures differ in their result (`some View`, `Self`). A call site cannot
tell: both are a `View`. Only code that names the result's concrete type would, and none can.

## Trade-offs

- Live views only: slower than replaced views, and timing follows the view lifecycle, so settle
  matters more. The existing live-mode settle (no view controller in transition, counted UIKit
  animations) already covers the transitions this depends on.
- Test hooks in view code. That is the deal accessibility identifiers already make for XCUITest;
  here the hooks are semantic (state and typed actions), not tap targets.
- An action exists only while its view does. That is a feature for truthfulness, and a cost for
  state behind a lazy container (a row scrolled away registers nothing).
- A Binding-driven `set-` action cannot declare a move it might cause. Explicit actions can.

## Not in this proposal

- A UIKit equivalent (`view.headlessState(...)` on `UIView`): the same registry would serve it.
- Inferring routes from `NavigationStack` paths.
- Probes with a navigation map catalog: probe actions are inline, so a map with a catalog cannot
  host them yet.

## Prototype

Branch `feature/view-probes` on `EhsanAzish80/HeadlessKit`: the `HeadlessKitProbes` product
(markers and the gated registry), `.headlessProbes(fallback:)` in `HeadlessKitUI`, unit tests
driving the registry through `InProcessDriver`, and the source-gate and footprint checks above.
`Examples/ProbesApp`: an app with no model and no adapter, all `@State` (a searchable list, a
pushed detail, favourites), driven end to end by `HeadlessScenarios/fruit.json`: a settable
Binding, a value that follows the next body, a push and a pop. CI lints its scenario and runs the
Release footprint check on it, so the markers' "compiles to nothing" is measured, not assumed.

```sh
scripts/check-example.sh ProbesApp --session auto
scripts/check-example-footprint.sh ProbesApp
```
