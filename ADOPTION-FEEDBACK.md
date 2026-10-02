# Adoption feedback

Findings from adopting HeadlessKit in apps nobody here wrote, kept as the backlog for improving the
kit. One section per adoption, written by an agent that followed `README.md` as an outside adopter
would, without reading the sources first. Each finding says what the adopter needed, what the README
said, and what it took. Do not edit another adoption's section; add a "Status" line when a finding is
fixed, with the version.

Format per finding: `<id>. [<area>] [<severity>] <title>` — Needed / README said / What it took /
Suggested fix. Areas: README, API, CLI, scenario, UIKit, kit-bug, sample-limit. Severity: blocker, major, minor, nit.

---

## Adoption 1: Food Truck (apple/sample-food-truck, MIT), HeadlessKit 1.0.0-rc.1, 2026-09-30

Result: green `headless test` on the first run; Release footprint 0/0/0. Clone to first green test:
12m47s (1.5 min of it the sample's own Xcode-27 fix). Adapter 140 lines for 11 routes and 14 action
kinds; call site +6; navigation state out of views +31/-14; project wiring +51; headless.json 7;
scenario 14. The README's "~30 adapter lines" holds per screen, not per app.
Full report: ../sample-food-truck/HEADLESS-SPIKE.md and aiarcheology#1004.

### README gaps and API friction, ranked by time cost

1. **Multi-screen adapter (Adopt in a SwiftUI app).** Needed: several routes, actions with
   parameters, results, errors, transitions. README: one route, two parameterless actions returning
   `nil`. Had to read `Screens.swift` (`ActionSpec.navigatesTo`, `ParameterSpec`, `Arguments`,
   handler returning `JSONValue?`, `HeadlessApplication.context()`), `Wire.swift`
   (`HeadlessError(.invalidArgument, …)` for a refused action) and `HeadlessSession.swift` (what
   `goto` does: exactly one action with that `navigatesTo`, no required parameters).
   Status: fixed in 1.0.0-rc.2 (README "Adopt in a SwiftUI app" quotes CounterApp's two-screen adapter with a parameterized action; docs/API.md documents parameters, results, errors, `context()` and `goto`).
2. **`navigatesTo` / map semantics (Adopt; nothing covers it).** Needed: which moves are checked.
   Had to read `Transitions.swift`: without a map only `navigatesTo` is checked, exactly; with a map
   the origin is removed from the accepted set and a non-navigating action must stay put. None of
   this is in the README; `exec map` returns `routes: []` with no hint why.
   Status: partly fixed in 1.0.0-rc.2 (docs/API.md "Navigation in 1.0.0-rc.2" documents which moves are checked, with and without a map, and why `exec map` answers `routes: []`); the move model: fixed in 1.0.0-rc.3 (outcome sets, one declaration per action; docs/moves.md, docs/API.md "Moves").
3. **Install into an Xcode project (Install, Quick start 1 and 5).** Needed: the package in an
   `.xcodeproj` app. README: a `Package.swift` line with `exact: "1.0.0"` and
   `gh repo clone … --branch v1.0.0`; the tag does not exist yet (clone fails: `Remote branch
   v1.0.0 not found`), and the snippet does not apply to an app without a manifest. Did: added an
   `XCRemoteSwiftPackageReference` (`exactVersion 1.0.0-rc.1`) and both products to both app
   targets by hand. (Resolution hit an existing package cache; cold-cache HTTPS auth untested.)
   `../HeadlessKit` in the clone command also collides with an existing checkout;
   used `.build/HeadlessKit`.
   Status: fixed in 1.0.0-rc.2 (README "Install": the 1.0.0-rc.2 pin, Xcode project steps and credentials; the Quick start clones the tool into the app's `.build/HeadlessKit`).
4. **Views do not run in headless mode (Adopt).** README says `.headless` replaces the view, not
   the consequence: every navigation fact the adapter reports must live outside views. Food Truck
   keeps sidebar selection and the detail `NavigationPath` as `ContentView` `@State`, clears the
   path in a view `.onChange`, and keeps the store sheet flag in `SocialFeedView` `@State`. Moved
   all three into an `AppNavigation` `ObservableObject` (+31/-14) with a `select(_:)` that does the
   path reset the `.onChange` did.
   Status: fixed in 1.0.0-rc.2 (README "What .headless replaces"; CounterApp keeps its sheet's flag in the model).
5. **Scenario schema (Quick start 4).** Needed: capture an order id, reuse it, expect an error,
   use a `goto` step. README shows `route` and `equals` only; `capture`, `${var}`, `exists`,
   `absent`, `matches`, `error`, `notRoute`, `goto`/`wait`/`relaunch` steps are documented only in
   `Scenario.swift` comments.
   Status: fixed in 1.0.0-rc.2 (docs/SCENARIOS.md, linked from the README).
6. **Adapter over more than one object (Adopt).** `HeadlessApplication` is `@MainActor` and
   `AnyObject`; the README only shows `extension Counter: HeadlessApplication`. Food Truck's state
   spans `FoodTruckModel`, `AccountStore`, `StoreActor.shared` and the new `AppNavigation`, so the
   adapter is its own class holding them. Worth one sentence.
   Status: fixed in 1.0.0-rc.2 (README "Adopt in a SwiftUI app"; docs/API.md "HeadlessApplication").
7. **Small CLI friction.** `up` prints `{}` when `metadata` is empty (looks like nothing
   happened); `exec wait route route=social-feed` repeats `route`.
   Status: partly fixed in 1.0.0-rc.2 (`up` prints the device, the endpoint, the protocol version, the route count and the metadata); `exec wait route route=…` repeating `route`: fixed in 1.2.0 (`exec wait route <name>`).

### Kit bugs

**B1. A parameterized route cannot move to itself once a navigation map exists.** `city` (any
city) → `open-city id=Cupertino` → `city` is accepted without a map but rejected with one, even
when the map declares that very edge, and the handler's effect is already applied when the error
returns. Reproduction (`HeadlessKit` product only, `swift run` on macOS):

```swift
@MainActor final class App: HeadlessApplication {
    var city = "London"; let withMap: Bool
    init(withMap: Bool) { self.withMap = withMap }
    func currentScreen() -> any HeadlessScreen { CityScreen(app: self) }
    var navigationMap: NavigationMap { withMap ? NavigationMap(routes: [RouteDeclaration(route: "city",
        summary: "A city.", transitions: [TransitionDeclaration(action: "open-city", to: "city", condition: "always")])]) : .empty }
}
struct CityScreen: HeadlessScreen {
    let app: App
    var route: Route { "city" }
    func state() -> JSONValue { ["city": .string(app.city)] }
    func actions() -> [HeadlessAction] { [HeadlessAction("open-city", summary: "", parameters: [ParameterSpec("id", .string)],
        navigatesTo: "city") { [app] a in app.city = try a.string("id"); return nil }] }
}
// perform open-city id=Cupertino
// map: false -> error: none, state: {"city": "Cupertino"}
// map: true  -> error: undeclaredTransition: 'open-city' on 'city' landed on 'city'; declared: city;
//               accepted after the app's own moves: none, state: {"city": "Cupertino"}
```

Cause: `AcceptedLandings` removes the origin whenever an action declares a target
(`accepted.remove(origin)`), and has no notion of a route parameter. Food Truck ships without a
map, so the spike passes; an adopter who adds a map later has no way to declare city → city.

Status: fixed in 1.0.0-rc.3 (an action that declares its own route, `.stays` or `.route("city")`, may land there, with or without a map; `AdoptionRegressionTests`).



---

## Adoption 2: Backyard Birds (apple/sample-backyard-birds, MIT), HeadlessKit 1.0.0-rc.1, 2026-09-30

Adopter: an agent following only `README.md`, with Xcode 27.2 Beta and the iOS Simulator. It
depended on the kit by URL at `1.0.0-rc.1`. When the README ran out, it used the public symbol graph
(declarations and doc comments), never the sources. It took 13 minutes from clone to the first green
`headless test` (8 to the first build with the kit, 10 to the first `up`) and 17 to a footprint
PASS. The sample needed no Xcode 27 fixes.

Size: the adapter is 274 lines (8 routes, 14 actions, a 30-edge map). The call site is 7 lines in
`ContentView`. Moving navigation out of view `@State` took +39/−15 lines, counting the whole new `AppNavigation.swift`: tab selection, the backyard
path and two sheet flags. The pbxproj wiring is 38 lines, `headless.json` 7, and the scenario 10.
Footprint: Release has 0/0/0/0 across 16 Mach-O files; the Debug control has 3986 symbols, 14
imports, 40 modules and 1 endpoint string. Full report: `sample-backyard-birds/HEADLESS-SPIKE.md`
on the local branch `headless-spike`.

A2-1. [README] [major] No API reference beyond a zero-argument action
- Needed: action parameters, a parameterized route move, the navigation map, and the error to throw from a handler.
- README said: only the `Counter` example, plus names (`map`, `goto`, `--app-moves`) without the Swift API behind them.
- What it took: about 6 minutes to build the kit into scratch space and extract the symbol graph. That is how I found `HeadlessAction(_:summary:parameters:navigatesTo:handler:)`, `ParameterSpec`, `Arguments.string(_:)`, `navigationMap`/`RouteDeclaration`/`TransitionDeclaration`, `context()`, `metadata`, `waitConditions()`, `HeadlessError(.invalidArgument, …)` and the `RawRepresentable<String>` overloads. The doc comments are good; the README just never points to them.
- Suggested fix: a short "API at a glance" section, or published DocC.
- Status: fixed in 1.0.0-rc.2 (docs/API.md, linked from the README).

A2-2. [kit-bug] [major] `navigatesTo:` silently overrides the map's edges for the same action
- Needed: a tab action (`show.backyards`) whose destination depends on state. The tab keeps its path, so it lands on `backyards` or `backyard`.
- README said: nothing about how `navigatesTo:` and `navigationMap` relate.
- What it took: the map declared both edges from `birds`, and the action declared `navigatesTo: backyards`. Performing it after leaving a backyard open returned `ok:false undeclaredTransition … declared: backyards`, *after* the tab had switched. With `navigatesTo: nil`, the map's two edges were honored. One rebuild, about 5 minutes. Every other edge had to be declared twice.
- Suggested fix: one source of truth. Check against the union, or reject a disagreeing `navigatesTo:` when the session starts, and document the rule.
- Status: fixed in 1.0.0-rc.3 (one declaration per action: inline outcomes without a catalog, the catalog entry with one; an action can list several outcomes, so `show.backyards` declares `backyards` and `backyard`; `AdoptionRegressionTests`).

A2-3. [README] [minor] The pinned version `1.0.0` does not exist
- Needed: a version that resolves.
- README said: `exact: "1.0.0"` and `gh repo clone … --branch v1.0.0`.
- What it took: resolution failed ("no versions of 'headlesskit' match the requirement 1.0.0"); `git ls-remote` shows `v1.0.0-rc.1` as the newest tag. About 1 minute.
- Suggested fix: update the pin when tagging, or say "the latest release tag".
- Status: fixed in 1.0.0-rc.2 (README "Install" and Quick start pin `1.0.0-rc.2` and `v1.0.0-rc.2`).

A2-4. [kit-bug] [minor] `swift run … headless build` leaks the macOS `SDKROOT`, `CPATH` and `LIBRARY_PATH` into the build child
- Needed: a clean iOS Simulator build.
- README said: `swift run --package-path <kit> headless build` runs the argv "without a shell".
- What it took: every package target warned `using sysroot for 'macOS 27.2' but targeting 'arm64-apple-ios17.0.0-simulator'`; the same `xcodebuild` run directly does not. Repro: set `"build": ["/bin/sh","-c","env | grep -E '^(SDKROOT|CPATH|LIBRARY_PATH)'"]` and run `headless build`. It was harmless here, but it is a latent build breaker.
- Suggested fix: remove those variables from the child's environment.
- Status: fixed in 1.0.0-rc.2 (`headless build` drops `SDKROOT`, `CPATH` and `LIBRARY_PATH` from the build's environment).

A2-5. [README] [minor] The call site assumes the model is reachable from the `App` body
- Needed: to hand `.headless` a SwiftData `ModelContext` that only exists in the environment below `.backyardBirdsDataContainer()`.
- README said: put `.headless { model }` on the `WindowGroup` content.
- What it took: moving the call site into `ContentView`, which reads `@Environment(\.modelContext)`, and checking that the data-generation `onAppear` on the outer modifier still runs. About 2 minutes.
- Suggested fix: one paragraph: apply `.headless` inside whatever provides the model (SwiftData, `@Environment` objects).
- Status: fixed in 1.0.0-rc.2 (README "Adopt in a SwiftUI app"; docs/API.md "Serving it: HeadlessKitUI").

A2-6. [CLI] [minor] No documented way to produce the checked-in `map` file
- Needed: the `map` key's file, for `test --lint` and the static route check.
- README said: "a checked-in JSON copy of the navigation map (`{"routes": […]}`)".
- What it took: copying `result.routes` from `exec map` and stripping its live fields (`current`, per-transition `open`). Lint accepts the file even with them, so a copy can differ depending on where it was exported from. About 2 minutes.
- Suggested fix: `headless map > HeadlessMap.json`, or an `exec map` flag that emits only the declaration.
- Status: fixed in 1.0.0-rc.2 (`exec --format declaration map > HeadlessMap.json` writes the declaration, live fields dropped; README, docs/API.md).

A2-7. [scenario] [minor] Scenario schema beyond the example is undocumented
- Needed: to perform actions with arguments, and a `goto` step.
- README said: one example, `perform {action}` plus `expect route/equals`.
- What it took: guessing `perform.arguments` and `goto`, both right. The strict decoder's error lists the legal step keys (`bestEffort, capture, expect, goto, name, on, perform, relaunch, unless, wait`), which is the only place `capture`, `unless`, `relaunch` and `bestEffort` are mentioned.
- Suggested fix: a schema table in the README.
- Status: fixed in 1.0.0-rc.2 (docs/SCENARIOS.md, linked from the README).

A2-8. [README] [nit] Adding the package to an Xcode project is one clause
- Needed: to do it from the command line, with no Xcode GUI.
- README said: "Add the package to the app's Xcode project".
- What it took: about 30 hand-written pbxproj lines (remote reference, two product dependencies, build files, frameworks phase). About 3 minutes. This is not kit-specific.
- Suggested fix: a snippet or a link to Apple's steps; longer term, a `headless init`.
- Status: partly fixed in 1.0.0-rc.2 (README "Install" gives Xcode's Add Package Dependencies steps); a command-line path: fixed in 1.1.0 (README "Without the Xcode GUI" prints the `project.pbxproj` entries; there is no `headless init`).

A2-9. [CLI] [nit] A schema error in lint is reported as a raw `DecodingError`, then as a "route check" failure
- Needed: a readable error for `"perfrom"`.
- README said: nothing.
- What it took: `DecodingError.dataCorrupted: … Debug description: Unknown key(s) perfrom; expected …` followed by "failed the route check".
- Suggested fix: print "unknown key 'perfrom' in steps[0]", and count it as a schema failure.
- Status: fixed in 1.0.0-rc.2 (`test --lint` reports a file that does not load once, in one line, `steps[0]: unknown key 'perfrom' (expected …)`, as failing the check).

A2-10. [CLI] [nit] `up` prints `{}` when the app gives no metadata
- Needed: confirmation of what came up.
- README said: `up` "prints the app's handshake metadata".
- What it took: nothing, but `{}` confirms little.
- Suggested fix: also print the device, protocol version and route count.
- Status: fixed in 1.0.0-rc.2 (`up` prints the device, the endpoint, the protocol version, the route count and the metadata); A1-7's `exec wait route route=…` repetition: fixed in 1.2.0 (`exec wait route <name>`).

A2-11. [CLI] [nit] `goto` suggests a route that is not close
- Needed: help after a typo.
- README said: nothing.
- What it took: `exec goto nowhere` answered "did you mean 'sidebar'?"
- Suggested fix: suggest only within a small edit distance.
- Status: fixed in 1.0.0-rc.2 (a route is suggested only within `max(2, length / 3)` edits, so `goto nowhere` no longer suggests `sidebar`).

A2-12. [README] [nit] The footprint output doesn't match the README's `NWListener` wording
- Needed: to read the footprint output.
- README said: the check "prints imported `NWListener` symbols without judging them".
- What it took: the output has only an unnamed `imports` count (14 in Debug), and the control lists `__preview.dylib` files as `STRIPPED, no dSYM`, which is noise.
- Suggested fix: name the column, and skip Xcode's preview dylibs.
- Status: partly fixed in 1.0.0-rc.2 (README "Check it" quotes the output and names each count: `imports` counts imported `NWListener` symbols, printed but not judged); the control still lists Xcode's `__preview.dylib` as `STRIPPED, no dSYM`, which is noise.

A2-13. [README] [nit] `swift run --package-path <kit>` writes `.build` into the kit checkout
- Needed: to keep a shared or read-only checkout untouched.
- README said: nothing.
- What it took: adding `--scratch-path`.
- Suggested fix: one line in the README.
- Status: fixed in 1.0.0-rc.2 (README "Drive it from the command line": clone into the app's `.build`, or pass `--scratch-path`).

A2-14. [sample-limit] [nit] Not modeled
- StoreKit sheets (shop, pass, manage subscription, restore purchases) need network access and system UI, so `useFood` refuses unowned premium food, whose only path is **Shop**.
- Search text is view `@State` with no model effect.
- Visitor arrival depends on the clock and a StoreKit task; `visitor` is read-only and never asserted.
- Widgets, App Intents and the Watch app are separate processes.
- The iPad-only `sidebar` route is declared but never exercised, because the kit's device is an iPhone.

Overlap with Adoption 1: A2-1 (= #1, no multi-screen API docs), A2-2 (= #2, navigatesTo/map semantics; same family as B1: the effect is applied before the undeclaredTransition error), A2-3 and A2-8 (= #3, nonexistent 1.0.0 pin and hand-written xcodeproj wiring), A2-7 (= #5, scenario schema), A2-10 (= #7, `up` prints `{}`), A2-5 partly (~ #6, adapter state the README's `App`-level call site cannot reach). New here: A2-4, A2-6, A2-9, A2-11, A2-12, A2-13.

---

## Session findings (writing extra Food Truck scenarios), HeadlessKit 1.0.0-rc.1, 2026-10-01

S-1. [CLI] [minor] `headless test --lint` refuses to run without a navigation map. Needed: check three
new scenarios for typos in routes, actions and JSON pointers before spending a build and a simulator
launch. README said: `--lint` checks scenarios. What it took: the command exits 64 with "no map is
configured"; the only remaining check is a full run. Suggested fix: without a map, lint the schema,
the pointers and the `${var}` captures anyway and say that route checks were skipped; or let
`headless map` write the declaration file the lint needs (see A2-6).

Status: fixed in 1.0.0-rc.2 (`test --lint` without a map checks the schema, JSON pointer syntax and `${…}` captures, and says the route checks were skipped).

---

## Adoption 3: SyncUps (pointfreeco/syncups, MIT), HeadlessKit main f551b4b (1.0.0 does not resolve), 2026-09-30

Result: `headless test` passes 4/4 scenarios (add, meeting, save; delete; relaunch persistence; the
meeting timer running out). Release footprint 0/0/0/0 (with adapter strings), Debug control
4084/14/40/1. Clone to first `up` took 14m25s; clone to a fully green test took 33m07s, about 14 minutes
of it spent on the meeting timer. Adapter: 530 lines (465 code) for 10 routes, 21 action names and 27 route/action pairs, of which
map 49, headless dependencies and readiness clock 47, and ~47 replicating view-owned behaviour. Call
site +9; model changes 0; wiring pbxproj +29 and Package.resolved +10; headless.json 9; scenarios 60.
App fixes for Xcode 27, not counted: 1 source line, `-skipMacroValidation`, and
`SWIFT_COMPILATION_MODE=wholemodule` (swift-sharing 2.8.0 fails to link incrementally on the 27.2 beta).
Disclosure: `head -40` on this file to read the header also printed Adoption 1's findings 1–3 before I
wrote mine.
Full report: ../syncups/HEADLESS-SPIKE.md and aiarcheology#1004.

A3-1. [API] [major] No notion of time or of a screen appearing
- Needed: to drive a meeting whose timer and speech recognition start in the view's `.task` and run on `\.continuousClock`.
- README said: handlers "await a readiness signal, never a duration"; nothing about clocks, timers, or work a view starts.
- What it took: about 14 minutes and two failed runs (`secondsElapsed` 1, then 3, instead of 30). I started `onTask()`
  from the adapter when the record route first appears and cancel it when the route is left. I wrapped
  `TestClock` to count sleepers. `tick seconds=` waits until the timer is asleep, then advances one
  second at a time, because `TestClock.advance` runs off the main actor. The same clock serves the app's
  0.4 s sleeps, so the delete and save handlers advance the clock once a sleep has started.
- Suggested fix: a per-screen `task` hook that mirrors SwiftUI `.task`, plus a documented readiness pattern for clock-driven apps.
- Status: fixed in 1.2.0 for the screen lifecycle, without a hook: `-headlessViews live` keeps the views mounted, so their own `.task` runs (README "Keep the views"). The clock stays the adopter's to substitute (README "Timers").

A3-2. [README] [major] `.headless` also removes view-owned effects
- Needed: delete and save to leave the app on the screen the UI would show.
- README said: "each action calls the same model methods the view calls".
- What it took: replicating `.onChange(of: isDismissed) { dismiss() }` (a path pop), SwiftUINavigation's
  alert binding clearing `destination`/`alert` before the button action, and `.task`. Without them, `confirm`
  on the delete alert stays on the alert route over a deleted sync-up.
- Suggested fix: a README section "What `.headless` replaces" that lists these kinds of effects.
- Status: fixed in 1.0.0-rc.2 (README "What .headless replaces").

A3-3. [README] [major] Multi-screen adapter API undocumented
- Needed: action parameters and their values, errors, `navigatesTo`, the map types, wait conditions, `String`-enum routes.
- README said: one route, two parameterless actions returning nil.
- What it took: reading the public API and doc comments of `Screens.swift`, `Arguments.swift`,
  `NavigationMap.swift`, `Transitions.swift`, `Wire.swift` and `HeadlessServerView.swift` (about 6 minutes).
  The adapter then compiled on the first try.
- Suggested fix: a second README example with several screens.
- Status: fixed in 1.0.0-rc.2 (docs/API.md; the README quotes CounterApp's two-screen adapter).

A3-4. [API] [major] A mapped action cannot "sometimes move"
- Needed: SyncUps's "next" button stays on the record screen, except on the last speaker, where it raises
  the end alert. `tick` may end the meeting. `startMeeting` goes to record or to a speech alert.
- README said: nothing. `Transitions.swift`: a declared transition that does not move always fails, and `navigatesTo` accepts only its target.
- What it took: one UI button split into two actions (`nextSpeaker`, `lastSpeakerDone`), and the alert edge
  left out of the map. `tick`, covered by an action-less edge, passes the default run but fails
  `--app-moves off` with `undeclaredTransition: 'tick' on 'meeting/record' landed on 'syncUp'`, so a
  correct adapter cannot pass the audit mode.
- Suggested fix: an edge or `navigatesTo` form meaning "stays, or moves to X".
- Status: fixed in 1.0.0-rc.3 (an outcome set holds stays and moves: `outcomes: [.stays(when: …), .route(…, when: …)]`; docs/moves.md).

A3-5. [README] [major] Scenario grammar undocumented
- Needed: `relaunch`, `wait`, `absent`, `error`, and whether `on` may be omitted.
- README said: one example with `perform`, `route` and `equals`.
- What it took: reading `Scenario.swift` doc comments.
- Suggested fix: link a scenario reference from the README.
- Status: fixed in 1.0.0-rc.2 (docs/SCENARIOS.md, linked from the README).

A3-6. [README] [major] Install as written fails, and there is no path for an Xcode project
- Needed: the package in an `.xcodeproj` app without a manifest.
- README said: `exact: "1.0.0"` and `gh repo clone … -- --branch v1.0.0`.
- What it took: both fail (no 1.0.0 tag; `v1.0.0-rc.1` is 3 merges behind main). I added an
  `XCRemoteSwiftPackageReference` on `branch = main` and both products by hand (4 pbxproj sections).
  The URL resolved from a warm cache; a cold-credential resolution was not tested.
- Suggested fix: name a version that exists, and add `.xcodeproj` steps.
- Status: fixed in 1.0.0-rc.2 (README "Install": the 1.0.0-rc.2 pin and Xcode project steps).

A3-7. [README] [minor] Nothing on substituting app dependencies headlessly
- Needed: to swap speech (an authorization prompt nobody answers), sound, and the clock.
- README said: "`HeadlessLaunch` reads `-interface …`", with no accessor named.
- What it took: reading `HeadlessLaunch.swift` to find `HeadlessLaunch.isRequested`, then calling `prepareDependencies` in `App.init` under `#if DEBUG`.
- Suggested fix: one paragraph with that pattern.
- Status: fixed in 1.0.0-rc.2 (README "What .headless replaces"; docs/API.md "HeadlessLaunch").

A3-8. [README] [minor] Nothing on producing `headless-map.json`
- Needed: the checked-in map named by the `map` key.
- README said: "A checked-in JSON copy of the navigation map (`{"routes": […]}`)".
- What it took: running `exec map`, then extracting `.result.routes` from the response by hand.
- Suggested fix: `headless map --write`, or a documented one-liner.
- Status: fixed in 1.0.0-rc.2 (`exec --format declaration map > HeadlessMap.json`; README, docs/API.md).

A3-9. [README] [minor] Persistence and `relaunch`
- Needed: to know whether writes the app throttles survive a `relaunch`.
- README said: nothing on how `relaunch` quits the app.
- What it took: a `saved` wait condition that compares the file on disk with memory. A run without it also
  passed once, which is not proof.
- Suggested fix: say whether `relaunch` terminates gracefully, and suggest a readiness condition for persistence.
- Status: fixed in 1.0.0-rc.2 (README "What .headless replaces" and docs/SCENARIOS.md "The run": `relaunch` is `simctl terminate`, not a graceful shutdown; wait for writes with a wait condition first).

A3-10. [CLI] [minor] Slow scenario runs
- Needed: a fast loop.
- README said: devices are erased for each scenario.
- What it took: 55–134 s per scenario, about 7 minutes for 4. One install failure was retried automatically.
- Suggested fix: reinstall instead of erasing, or erase once per run.
- Status: measured in 1.0.0-rc.2, not changed: per fresh scenario ~19 s is the first boot after erase and ~6 s the install (Simulator); the kit's own simctl calls are under 2 s; erase and Keychain isolation stay.

A3-11. [README] [nit] Quick start clone target and `swift run` writes
- Needed: a tool checkout without touching a shared or read-only one.
- README said: clone to `../HeadlessKit`, then `swift run --package-path ../HeadlessKit`.
- What it took: `../HeadlessKit` already existed and was read-only, and `swift run` writes `.build` into
  the checkout. I cloned into the app's ignored `.build/HeadlessKit`.
- Suggested fix: mention `--scratch-path`, or clone under the app's `.build`.
- Status: fixed in 1.0.0-rc.2 (README Quick start and "Drive it from the command line": clone into the app's `.build`, or pass `--scratch-path`).

A3-12. [CLI] [nit] Output details
- `exec state` and `exec actions` print the same full response.
- `check-footprint.sh` prints no NWListener line when the count is 0, though the README says it prints them.
- Status: partly fixed in 1.0.0-rc.2 (README "Check it" quotes the per-file line, whose `imports` count is printed, 0 included); `exec state` and `exec actions` still print the same response, by design: the wire word `actions` reads as `state`.

Kit bugs: none found. Every error response was correct and clear.
Typed `NavigationStack` path: a good fit for reading, because `currentScreen()` switches exhaustively on `path.last`,
then on the top model's `destination` for sheets and alerts. It is weaker for declaring: one `back`
target per edge, `goto` is one hop, and the conditional outcomes in A3-4 cannot be declared.

Overlap with earlier adoptions: A3-2 = A1-4; A3-3 = A1-1, A2-1; A3-4 = A1-2, A2-2 (same root as A1 B1: the landing rules cannot express a conditional or self-landing outcome); A3-5 = A1-5, A2-7; A3-6 = A1-3, A2-3, A2-8; A3-8 = A2-6 (and S-1); A3-11 = A2-13 (and the A1-3 clone-path collision); A3-12 = A2-12. New in A3: A3-1 (time and screen lifecycle), A3-7 (dependency substitution), A3-9 (persistence before relaunch), A3-10 (scenario speed). (Adoption 1's findings are numbered 1–7 and B1, and cited here as A1-n.)

### Full-coverage pass (SyncUps, HeadlessKit main f551b4b, 2026-10-01)

Goal: every screen and every user-operable control either has a headless action or a stated reason it has none.
Result: 36/39 controls have an action (92.3%: 33 direct, 3 by substitution). All 42 route/action
pairs (11 routes, 29 action names) ran in a green 6-scenario suite in 10m54s. Release footprint is
0/0/0/0, with 0 of 4 adapter strings; the Debug control is 4240/14/40/1. The adapter grew from 465 to 602
code lines, of which screens are 338, 17–59 each. Moving dismissal and alert clearing out of the views
cost +20/−9 model lines, plus 5 test lines; with them the app's unit tests match the pre-change
baseline. The one control in the running app with no action is the speech-permission prompt, which
iOS draws. Report: ../syncups/HEADLESS-COVERAGE.md.

A3-13. [API] [major] Parameters cannot declare allowed values or ranges
- Needed: the theme picker (16 `Theme` raw values) and the length slider (5–30) as parameters a client can discover.
- README said: nothing. `ParameterSpec.Kind` is string, integer, number or boolean only.
- What it took: listing the values in `summary` text, and checking them by hand in each handler with `invalidArgument`. A client learns the valid values only by failing.
- Suggested fix: `ParameterSpec` constraints (`oneOf: [String]`, `range: ClosedRange`), sent with `actions` and checked by the session before the handler runs.
- Status: fixed in 1.0.0-rc.3 (`ParameterSpec(…, allowed:, minimum:, maximum:)`, sent with the spec and checked by the session before the handler; docs/API.md "ParameterSpec").

A3-14. [API] [major] Non-navigating actions are invisible statically, so the kit cannot measure coverage
- Needed: a check that every action exists in the inventory and ran in some scenario.
- README said: the map declares routes and transitions. Actions that stay put (`setTitle`, `deleteMeeting`, `tick`, 18 of 42 pairs) appear nowhere but in live `actions` responses.
- What it took: a 184-line script that parses the adapter's Swift with regexes, and reconstructs executed (route, action) pairs from the runner's text log plus the scenario files.
  I checked it by mutation: a dropped row, a new control, a renamed action and a scenario missing from the log all fail it.
- Suggested fix: let `RouteDeclaration` list its staying actions (or every action), and add `headless test --coverage` to report declared versus exercised (route, action) pairs.
- Status: fixed in 1.0.0-rc.3 (the map's optional catalog lists every action, staying ones included; `headless test --coverage` reports declared against executed (route, action) pairs).

A3-15. [CLI] [minor] `test --lint` checks routes only
- Needed: to catch a scenario typo before a 10-minute run.
- README said: "`--lint` (`test`) only checks the scenarios' routes against the navigation map".
- What it took: a scenario with `perform frobnicate`, the argument `tilte=`, and the pointer `/state/nope` lints clean (`✓ typo`, exit 0). Each fails only at run time, on a Simulator.
- Suggested fix: once A3-14 declares every action, lint action names and parameter names too.
- Status: partly fixed in 1.0.0-rc.2 (`test --lint` checks the schema, JSON pointer syntax and `${…}` captures, with or without a map); action and argument names: fixed in 1.0.0-rc.3 (with a catalog in the map file, `test --lint` checks every `perform`'s action and arguments, and `expect route`s no landing can meet). A pointer into the app's state, such as `/state/nope`, still lints clean.

A3-16. [API] [major] An action with several possible destinations loses `goto`
- Needed: `startMeeting` lands on record, or on the denied or restricted alert.
- README said: nothing. `navigatesTo` accepts only its target, and `goto` needs an action whose `navigatesTo` is the route.
- What it took: dropping `navigatesTo` in favour of three map edges, which is correct under the rules, but then `goto meeting/record` from the detail screen is no longer possible.
- Suggested fix: let `goto` use map edges, or give `navigatesTo` a primary target plus alternates.
- Status: fixed in 1.0.0-rc.3 (`narrowedTo:` makes a multi-outcome action single-outcome for `goto` while the screen knows where it leads).

A3-17. [CLI] [minor] `headless.json` cannot stage files into the container
- Needed: an unreadable `Documents/sync-ups.json`, to reach "Load sample data".
- README said: `prepareLaunch` stages files through a custom `HeadlessProject`. The file form passes only `{"arguments": […]}`.
- What it took: a separate SwiftPM executable (Package.swift and 61 code lines). It re-exposes every `HeadlessProjectFile` property just to override `prepareLaunch`. The README's `HeadlessProject` paragraph was enough to write it, and it worked the first time.
- Suggested fix: a `stage` map in `headless.json` (container path to fixture file), or a `HeadlessProjectFile` initializer that takes a `prepareLaunch` override.
- Status: fixed in 1.0.0-rc.2 (`launch.stage` in a headless.json project; docs/SCENARIOS.md "Installations and launch").

A3-18. [scenario] [minor] The runner's output does not say what each step did
- Needed: per step, the command, the route before, the route after, and the time.
- README said: nothing about the output format. Each line is `✓ steps[i] → <route after>`.
- What it took: reconstructing the command and the route before from the scenario files, with per-installation bookkeeping for multi-installation scenarios.
- Suggested fix: `test --report json` with per-step detail. It would also feed A3-14.
- Status: fixed in 1.0.0-rc.2 (each step line prints the command and `origin → route`; `test --report <file>` writes per-step JSON with `execution`); a step's time is its handler's `execution.milliseconds` in the report, not on the line.

A3-19. [sample-limit] [nit] Controls left without an action
- Focus: a projection, shown as `state.focus`.
- The speech-permission prompt: iOS system UI. The launch option `speech` chooses its answer.
- The preview-only "About this preview" disclosure: never appears in the app.
- `RecordMeetingView.task` stays in the view. Only its trigger is view-owned, and the adapter mirrors it by starting and cancelling `onTask()` from `currentScreen()`, which is a side effect in a query. That is a refinement of A3-1's lifecycle-hook request.

Overlap for this pass: A3-15 with S-1 and A2-9 (lint); A3-16 with A3-4, A2-2 and A1-2 (landing rules); A3-18 is new, but its runtime cost overlaps A3-10. A3-13, A3-14 and A3-17 are new.

---

## Adoption 4: CountriesSwiftUI (https://github.com/nalexn/clean-architecture-swiftui, MIT), HeadlessKit 1.0.0, 2026-10-02

Result: adopted from the README and its three linked documents alone; no kit source, test, example or changelog was read, and no kit bug was found.
Timings from clone: untouched app built at 0:38, first build with the adapter at 8:21, first `headless up` at 9:09, first green `headless test` (2 scenarios, 18 steps, first attempt) at 12:45.
Size: adapter 239 lines (3 routes, 10 catalog pairs, 1 wait condition), fixture backend 55, call site 7, view changes +27 −17, `project.pbxproj` +25, `headless.json` 19, scenarios 50.
Scenarios ran against the app's real interactors, `URLSession` code and SwiftData store, with a `URLProtocol` answering from files staged by the kit; Release footprint PASS (0 symbols, 0 modules; control 5684 and 44).

A4-1. [CLI] [major] `headless up` cannot take a launch block
- Needed: launch the app by hand the way my scenarios launch it, with `-countriesBackend fixture` and six staged fixture files.
- Docs said: a scenario installation's `launch` takes `arguments` and `stage`; `up` has `--state` and `--app-moves` only; "`upOptions` adds `up` options that fill the launch block" for a project that writes its own `HeadlessProject` tool.
- What it took: about 4 minutes. The first `up` ran against the live backend, which answers 301, so every load failed. I changed the app so every headless launch uses the stub unless told otherwise, then copied the fixtures in with `xcrun simctl get_app_container … data`.
- Suggested fix: `up --launch <scenario file>[:installation]`, or a default `launch` block in `headless.json` that `up` uses and scenarios inherit.
- Status: fixed in 1.1.0 (`headless up --launch <file>`: a scenario, whose installation `--state` names gives the block, or a bare launch block; README "Drive it from the command line"). A default `launch` block in `headless.json`: fixed in 1.2.0.

A4-2. [README] [major] On-appear and launch-time loads have no documented home
- Needed: the list loads in the first `.onAppear`, a country's details in `CountryDetails`' `.onAppear`, and both keep their status in a view's `@State Loadable`. Headless, nothing starts them and nothing holds their status.
- Docs said: "Move them into the model, or have the adapter's handlers do the same", and "A generic per-screen lifecycle hook, a headless `.task`, is not part of 1.0.0."
- What it took: about 3 minutes of design. The launch-time load starts in the adapter's `init` (inside `application`), with a wait condition for scenarios; `open-country` and `open-deep-link` each await the details load; `reload-details` repeats the view's Retry. The loading and failed screens cannot be observed, so the adapter derives `detailsLoaded` from the database.
- Suggested fix: a worked example of a view-owned load (where the launch-time load starts, what a handler awaits, what stays unobservable). Later, a per-screen hook so an arrival's load is declared once.
- Status: partly fixed in 1.1.0 (README "Loads on appear, on disappear and at launch": where the launch-time load starts, what a handler awaits, what stays unobservable); the per-screen hook was refused; `-headlessViews live` (1.2.0) runs the views' own callbacks instead, as A3-1.

A4-3. [README] [minor] Install describes the Xcode GUI only
- Needed: add the package to an `.xcodeproj` from the command line.
- Docs said: "In Xcode, choose File > Add Package Dependencies…".
- What it took: about 2 minutes, 25 hand-written lines in `project.pbxproj` copied from the app's existing package: one `XCRemoteSwiftPackageReference` (`exactVersion`), two `XCSwiftPackageProductDependency`, two `PBXBuildFile`, and the list entries. Plain `xcodebuild -resolvePackageDependencies` then resolved the private repository by URL in 6 s; `-scmProvider system` was not needed.
- Suggested fix: print those entries in Install, or ship a command that adds them.
- Status: fixed in 1.1.0 (README "Without the Xcode GUI" prints the `project.pbxproj` entries, with `upToNextMajorVersion`).

A4-4. [API] [minor] `HeadlessWait.until` has no signature in the docs
- Needed: await the deep link handler's delayed routing (`asyncAfter`, 1.5 s) inside an action handler.
- Docs said: "`HeadlessWait.until(timeout:pollInterval:_:)` polls a condition on the main actor and returns `false` on timeout".
- What it took: two compile round trips, about 1 minute: `timeout` is a `Duration`, not seconds, and the call throws. Guessed from the compiler's errors; no source read.
- Suggested fix: the full declaration in `docs/API.md`, with one example.
- Status: fixed in 1.1.0 (docs/API.md "HeadlessWait": the full declaration, what it throws, and an example in a handler).

A4-5. [README] [minor] The README at tag `v1.0.0` still says `1.0.0-rc.3`
- Needed: the version to depend on and the branch to clone for the tool.
- Docs said: `exact: "1.0.0-rc.3"`, "Exact Version, `1.0.0-rc.3`", `--branch v1.0.0-rc.3`, `traits: ["HeadlessHost"]` with rc.3, in every snippet.
- What it took: about 1 minute to check the tags: `v1.0.0` and `v1.0.0-rc.3` both point at `c7827c4`. I used `1.0.0`; a copy-paste adopter pins a release candidate.
- Suggested fix: update the strings, and check them in the release script.
- Status: fixed in 1.1.0 (the README and docs pin no patch version and hold no release-candidate string; `scripts/check-version.sh <tag>`, run by CI on a pushed tag, and `DocsReferenceTests` check it).

A4-6. [README] [minor] Placement advice assumes an `App` struct or the SwiftUI environment
- Needed: where to put `.headless` and the backend substitution in an app with a composition root (`AppEnvironment.bootstrap()`, called lazily from an `AppDelegate`) and a DI container.
- Docs said: apply `.headless` on the `WindowGroup` content, or inside the view that reads the environment; substitute dependencies "in the `App`'s `init`, before the models are built".
- What it took: under a minute, because the obvious guess worked: `.headless` on the root view in `AppEnvironment.rootView`, the substitution in `configuredURLSession()`. `HeadlessLaunch.isRequested` was safe to read there. A postfix `#if DEBUG` / `.headless { … }` / `#endif` also avoids writing the view expression twice, as the README's example does.
- Suggested fix: say "at the composition root, wherever the app builds its dependencies", and show the postfix form.
- Status: fixed in 1.1.0 (README "Adopt in a SwiftUI app": the composition root, and the postfix `#if DEBUG` form).

A4-7. [scenario] [minor] `stage` is one file per entry, repeated in every scenario
- Needed: the same six fixture files in both scenarios.
- Docs said: `stage` maps a destination to a source, and the source "must be a file"; `launch` belongs to a scenario's installation.
- What it took: six `stage` lines and the arguments, written twice. A third scenario copies them again.
- Suggested fix: a directory as a source, and a launch block shared through `headless.json` (see A4-1).
- Status: partly fixed in 1.1.0 (a `stage` source may be a directory, replaced whole on each launch; `up --launch` reuses a scenario's block); a launch block shared between scenarios through `headless.json`: fixed in 1.2.0 (`"launch"` in `headless.json`; a field a scenario leaves out is the project's, one it has replaces it whole).

A4-8. [API] [minor] `actionFailed` carries `String(describing:)`, not the text a user sees
- Needed: assert the error the app shows when the backend has no details.
- Docs said: "The message is `String(describing: error)`."
- What it took: the app's `LocalizedError` reads "Unexpected HTTP code: 404" in its error view; the response says `httpCode(404)`, and the live backend's failure reads `unexpectedResponse`. The scenario matches `404`.
- Suggested fix: use `localizedDescription` for a `LocalizedError`, or send both.
- Status: fixed in 1.1.0 (`actionFailed` carries `LocalizedError.errorDescription` when the error has one, else `String(describing:)`).

A4-9. [API] [minor] A routing state can look like the model the kit wants and not be one
- Needed: derive the route from `AppState.routing`, which the app already has for deep links.
- Docs said: "every navigation fact the adapter reads … must live in a model, not in a view's `@State`."
- What it took: `routing.countriesList.countryCode` was a one-shot trigger: the view pushed onto its `@State` `NavigationPath`, then set the code back to `nil`. I made it the open country, in step with the stack both ways (10 lines), and moved the search text beside it. The app's deep link handler now takes its 1.5 s two-step path whenever a country is open. Neighbor countries, pushed with `NavigationLink(destination:)`, stay unmodeled.
- Suggested fix: name this trap in "What `.headless` replaces": routing state the view consumes and clears is a command, not the navigation fact.
- Status: fixed in 1.1.0 (README "What .headless replaces": a one-shot trigger is not the navigation fact).

A4-10. [CLI] [nit] `exec` prints one line of JSON with `actions` first
- Needed: read `state` and `error` after each command.
- Docs said: `exec` "prints the JSON response".
- What it took: keys are sorted, so the long `actions` array comes first and the rest is off-screen. Every call went through `jq 'del(.actions)'`.
- Suggested fix: document that pipe, or add a brief format.
- Status: fixed in 1.1.0 (`exec` prints `ok`, `error`, `route`, `state` first and `actions` last; the README gives the `jq 'del(.actions)'` pipe).

A4-11. [CLI] [nit] The build's output is passed through on success
- Needed: read a `test` run.
- Docs said: the example build uses `-quiet`.
- What it took: on Xcode 27.2 beta the app's warnings and `error: the following command failed with exit code 0 but produced no further output` appear between "passed the check" and the first scenario of a passing run. The text is Xcode's (the same argv run directly, after touching a source file, prints it too); it reads as a kit failure.
- Suggested fix: capture the build's output and print it only when the build fails.
- Status: fixed in 1.1.0 (`test` keeps a `headless.json` build's output and prints it only when the build fails).

A4-12. [scenario] [nit] The lint reports a pointer syntax error alone
- Needed: every mistake in a scenario in one pass.
- Docs said: the static check lists the schema, pointer syntax, captures, routes and actions.
- What it took: a file with a pointer `state/count` and five other mistakes (unknown action, unknown argument, wrong type, action from the wrong route, unknown route) reported only the pointer, labelled `✗ lint-bad.json` / `'lint-bad' steps[7]`. With the pointer fixed, the other five and an uncaptured `${nope}` appeared, labelled `✗ lint-bad` / `steps[0]`.
- Suggested fix: report all findings together, with one label format.
- Status: fixed in 1.1.0 (the lint only decodes a file, then reports every finding at once under the scenario's name, each with its step).

A4-13. [API] [nit] `open` in the `map` result does not mean `goto` can take the action
- Needed: read which routes are one `goto` away.
- Docs said: a transition is `open` "when the screen offers its action with exactly that single outcome".
- What it took: `open-deep-link` (one required parameter) is `open: true`, and `goto country/flag` from the list answers `unreachable`: "'open-deep-link' needs arguments; use perform". As documented, but the word suggests more.
- Suggested fix: mark such a transition `open` only when `goto` would take it, or add `needsArguments`.
- Status: fixed in 1.1.0 (`open` is set only when `goto` would take the transition; otherwise the transition is `available`).

A4-14. [sample-limit] [minor] The live backend the app ships with no longer answers
- Needed: a first `up` that shows data.
- Docs said: nothing; this is the app's.
- What it took: `https://restcountries.com/v2/all` answers 301 and the app reports `unexpectedResponse`, so a stub was required, not optional. The kit's `stage`, `launch.arguments`, a wait condition, `relaunch` and a request counter in `context()` were enough to make the run deterministic and to prove that the list and details persist in SwiftData with zero requests after a relaunch.
- Suggested fix: none for the kit. Worth a sentence in the README that a networked app should stub at the session and stage its fixtures, with this shape as the example.
- Status: fixed in 1.1.0 (README "What .headless replaces": stub at the session with a `URLProtocol` and stage the fixtures).

---

## Adoption 5: HackingWithSwift Classic Project38, GitHub Commits (twostraws/HackingWithSwift, Unlicense), HeadlessKit 1.0.0, 2026-10-02

First UIKit adoption: a storyboard app (UINavigationController, table, pushed detail, action sheet) over Core Data.
Result: clone to green `headless test` in 16 minutes; 2 scenarios, 22 steps, 7 of 7 catalog pairs executed; no kit bug found; no kit source read.
The app is served beside its live view controllers through `HeadlessServer` (`HeadlessKit` + `HeadlessKitTransport`, no `HeadlessKitUI`); the route is read from the navigation stack.
Footprint: PASS (Release 0 symbols, 0 modules; Debug control 4454 symbols, 39 modules).

A5-1. [UIKit] [major] No UIKit adoption path: the README names only `.headless` and links the wrong products for it
- Needed: how an app with an `AppDelegate`/`SceneDelegate` and a storyboard enters headless mode.
- Docs said: README: "An app links `HeadlessKit` and `HeadlessKitUI`" and "The other products are for host tools and tests"; every adoption step is SwiftUI (`.headless`, `HeadlessServerView`, "in the `App`'s `init`"). The only UIKit-usable text is API.md "HeadlessServer": "for an app that serves without SwiftUI", with a five-line snippet and no word on where to call it, who retains the server, or which product holds it.
- What it took: guessed that `HeadlessServer` lives in `HeadlessKitTransport` (from the README's product table), linked that instead of `HeadlessKitUI`, started it from `scene(_:willConnectTo:)` where the storyboard's window and root already exist, kept the server and the adapter in a static, and wrapped `start()` in a `Task` with my own printing. It worked on the first `up`. 22 lines of serving code the SwiftUI adopter does not write.
- Suggested fix: a README section "Adopt in a UIKit app" with the `SceneDelegate` snippet and the product pair to link; better, a one-call entry in the kit, e.g. `HeadlessUIKit.serve(in: windowScene) { application }` that retains the server, publishes status and honors `HeadlessRefusal` as `HeadlessServerView` does.
- Status: fixed in 1.1.0 (the `HeadlessKitUIKit` product and `HeadlessUIKit.serve`; docs/UIKIT.md "Adopt in a UIKit app"; the README names the product pair for each kind of app).

A5-2. [UIKit] [major] "Views do not run in headless mode" is not true of UIKit, and the docs never say the UI may stay
- Needed: whether to replace the window's root (as `.headless` does) or keep the view controllers, and where navigation state must live.
- Docs said: API.md: "Views do not run in headless mode, so every navigation fact the adapter reads (a selected tab, a navigation path, a sheet's flag) must live in a model". README "What `.headless` replaces" says the same for SwiftUI only.
- What it took: kept the storyboard UI alive in the window and derived the route from UIKit itself: `navigation.presentedViewController as? UIAlertController`, else `navigation.topViewController as? DetailViewController`, else the list. No navigation state moved to a model: 0 lines. Then tested the other answer with a launch argument that swapped the window's root for an empty controller and kept the navigation controller detached: push, pop, the table's data source and the Core Data delete all worked (4 of 4 steps), but `present(_:animated:)` from a controller outside the window does nothing, so `open-filter` failed with `undeclaredTransition` (landed on `commits`).
- Suggested fix: say in the docs that a UIKit app serves beside its live view controllers and reads routes from them, that the window must stay attached for presented controllers, and that the "move navigation into a model" rule is for `.headless`, which removes the views.
- Status: fixed in 1.1.0 (docs/UIKIT.md: the UI stays and is driven live, "Keep the window attached"; the README and docs/API.md say the views-do-not-run rule is for `.headless`).

A5-3. [UIKit] [major] No readiness guidance or helper for view-controller transitions
- Needed: when a handler may return after `pushViewController(animated: true)`, `present` or `dismiss`, and what the route is during a transition.
- Docs said: "returns once their effect has completed: a readiness signal, never a duration"; `HeadlessWait.until` "for a handler that has nothing better to await". Nothing about UIKit transitions.
- What it took: `topViewController` and `presentedViewController` change at once on push and present, but `presentedViewController` stays set until a dismissal's animation ends, so the route must also check `isBeingDismissed`. Wrote `settle()`: `HeadlessWait.until` on `transitionCoordinator == nil` and neither `isBeingPresented` nor `isBeingDismissed`; awaited `dismiss`'s completion with a continuation. Handlers take 410 to 530 ms each with the app's animations, 15 to 73 ms with `UIView.setAnimationsEnabled(false)`; both runs pass.
- Suggested fix: ship the two helpers every UIKit adapter will write: the visible controller of a window (presented, then navigation top, then selected tab) and `await settle(root)`; document `UIView.setAnimationsEnabled(false)` for headless launches.
- Status: partly fixed in 1.1.0 (`HeadlessUIKit.settle(in:timeout:)`, which `serve` awaits after each handler; docs/UIKIT.md documents `isBeingDismissed` and `UIView.setAnimationsEnabled(false)`); a visible-controller helper is not shipped: docs/UIKIT.md shows the derivation instead.

A5-4. [UIKit] [minor] An alert or action sheet's choices cannot be called; the docs do not say what an action calls there
- Needed: "the same code the control calls" for the five filter buttons, whose behavior is in `UIAlertAction` handler closures.
- Docs said: "each action calls the same model methods the view calls". Nothing on closures UIKit owns.
- What it took: `UIAlertAction` exposes no handler, so the five closures moved into a `CommitFilter` enum and `applyFilter(_:)`, which the sheet and the adapter both call (+46 −31 lines in `ViewController.swift`, the only state-out-of-views move). The adapter also has to imitate UIKit: dismiss the sheet, then apply. By contrast the `@objc` bar-button selector (`changeFilter`), `tableView(_:didSelectRowAt:)` and `tableView(_:commit:forRowAt:)` are called as they are, 0 lines moved.
- Suggested fix: a short table in the UIKit section: target-action and `@IBAction` (call the method or `sendActions(for:)`), delegate and data-source methods (call them with the real table and index path), segues (`performSegue`), and alert actions (extract the handler, dismiss first).
- Status: fixed in 1.1.0 (docs/UIKIT.md "What an action calls": the table, and the alert-action pattern, which `Examples/UIKitCounterApp`'s `confirm` uses).

A5-5. [UIKit] [minor] `HeadlessServer` gives none of what `HeadlessServerView` gives: status, refusal, retention
- Needed: to see that the server is listening, and to refuse serving.
- Docs said: `onStatus`, `HeadlessStatus` and `HeadlessRefusal` are described for `HeadlessKitUI` only; for `HeadlessServer`, `start()` and `onTermination`.
- What it took: printed the endpoint and the start error myself; a failed `start()` would show only as the tool timing out. Whether `HeadlessLaunch.current`'s XCTest-host stop applies on this path is not said.
- Suggested fix: fold into the entry point proposed in A5-1.
- Status: fixed in 1.1.0 (`HeadlessUIKit.serve` keeps the server, reports `HeadlessStatus` to `onStatus`, printing it by default, and honors `HeadlessRefusal`; docs/UIKIT.md says the XCTest-host stop applies).

A5-6. [UIKit] [minor] Where to substitute dependencies in a UIKit launch is not said
- Needed: replace the GitHub request before the root view controller's `viewDidLoad` starts it.
- Docs said: "in the `App`'s `init`, before the models are built".
- What it took: assumed `application(_:didFinishLaunchingWithOptions:)` runs before the storyboard root loads its view; it does (the fixture is listed on the first launch of an erased device). The app needed a seam for it: a static `loadCommitsJSON` closure, 5 lines.
- Suggested fix: name `didFinishLaunchingWithOptions` as the UIKit place.
- Status: fixed in 1.1.0 (docs/UIKIT.md "Substitute dependencies" names `didFinishLaunchingWithOptions`).

A5-7. [CLI] [minor] `up` cannot stage a fixture or pass launch arguments for a `headless.json` project
- Needed: explore the app with `up` and `exec` on the same fixture the scenarios stage.
- Docs said: `stage` and `arguments` belong to a scenario installation's `launch`; "`upOptions` adds `up` options that fill the launch block" only for a project that writes its own tool. `help` lists `--state` and `--app-moves` for `up`.
- What it took: the first `up` showed an empty list. Copied the fixture by hand into `simctl get_app_container … data`, then `down` and `up`.
- Suggested fix: `up --launch <scenario or json>` or a default `launch` block in `headless.json`.
- Status: fixed in 1.1.0 (`headless up --launch <file>`).

A5-8. [README] [minor] The README and docs at tag v1.0.0 still install 1.0.0-rc.3
- Needed: the version to depend on and the tag to clone.
- Docs said: `exact: "1.0.0-rc.3"`, "Exact Version, `1.0.0-rc.3`", `--branch v1.0.0-rc.3` (twice) and the traits example: five places.
- What it took: used `1.0.0` and `v1.0.0` because the brief said so; an outside reader would install the release candidate.
- Suggested fix: update the five strings; check them in CI against the tag.
- Status: fixed in 1.1.0 (as A4-5).

A5-9. [API] [minor] `HeadlessWait.until` is documented without its types
- Needed: call it from a handler.
- Docs said: "`HeadlessWait.until(timeout:pollInterval:_:)` polls a condition on the main actor and returns `false` on timeout".
- What it took: two failed builds: `timeout` is a `Duration`, not seconds, and the call is `async throws`.
- Suggested fix: print the full signature, as the docs do for `WaitCondition`.
- Status: fixed in 1.1.0 (as A4-4).

A5-10. [README] [minor] Install is Xcode-GUI only; an old project file needs a hand edit
- Needed: add the package to a 2016 `project.pbxproj` (objectVersion 46) without opening Xcode.
- Docs said: File > Add Package Dependencies…, three GUI steps.
- What it took: wrote the `XCRemoteSwiftPackageReference`, two `XCSwiftPackageProductDependency` entries, two build files and the target's `packageProductDependencies` by hand (35 lines). It resolved by URL with Xcode's own git, no `-scmProvider system` needed.
- Suggested fix: show the pbxproj entries, or a small script, for agents and CI.
- Status: fixed in 1.1.0 (README "Without the Xcode GUI": the entries, and the `objectVersion` note for an old project file).

A5-11. [README] [minor] iOS 17 is the floor for the whole app, Release included
- Needed: link the kit into an app whose deployment target was 12 (15 is the lowest this Xcode builds).
- Docs said: "iOS 17 and macOS 14 or later", in the opening paragraph.
- What it took: raised the app's deployment target to 17.0 in both configurations, though Release carries nothing of the kit.
- Suggested fix: say so in Install; consider a lower package platform, since older UIKit apps are the ones with low targets.
- Status: partly fixed in 1.1.0 (README "Install" says first that the iOS 17 floor applies to the whole target, Release included); a lower package platform is open.

A5-12. [API] [nit] The `undeclaredTransition` hint misleads when a UIKit call silently did nothing
- Needed: understand why `open-filter` failed with the detached root.
- Docs said: the message "names the outcome to add".
- What it took: "add .stays to the outcomes of 'open-filter' on 'commits'" is the wrong advice: UIKit ignored `present`. Read the Simulator's behavior instead.
- Suggested fix: when an action that declares only moves lands on its origin, add "or the handler's navigation had no effect".
- Status: fixed in 1.1.0 (a landing on the origin now reads "the move did not happen … Either the handler's navigation had no effect, or the handler returned before it finished").

A5-13. [sample-limit] [minor] What this app could not exercise
- Needed: the brief's tab-bar and `@IBAction` questions.
- Docs said: nothing for UIKit.
- What it took: Project38 has no tab bar, no segue and no `@IBAction` (its buttons are made in code), one presented controller (an action sheet) and no text input; it had no `SceneDelegate` until the iOS 27 SDK forced one. Route derivation through `UITabBarController.selectedViewController` and action calls through `sendActions(for:)` are untested here.
- Suggested fix: a second UIKit sample with a tab bar and a form.
- Status: open (`Examples/UIKitCounterApp` covers `sendActions(for:)`, a bar button, a push and an alert; a tab bar, a segue and text input are documented in docs/UIKIT.md from Adoption 7, and a tab bar is still untested).

---

## Adoption 6: Scrumdinger (https://github.com/Sedlacek-Solutions/Scrumdinger, MIT), HeadlessKit 1.0.0, 2026-10-02

Result: adopted from the README and its three linked docs alone; no kit source was read. Clone to first green `headless test` took 18 minutes: first build at 12, first `up` at 14.
Size: adapter 370 lines (6 routes, 25 catalog actions), call site 7, service substitution 31, state moved out of views 322 new model lines and +97/−227 in 8 view files, `headless.json` 9, three scenarios 157 lines (48 commands).
Checks: 3 scenarios green, including a meeting run to its end by `tick`, a `relaunch` that reads the saved file, a staged fixture and five expected errors; a wrong expectation fails; `--lint` with the catalog caught 5 of 5 seeded mistakes; coverage 24 of 25; Release footprint PASS with the kit linked through a local package.
Kit bugs: none. The cost was the app's: all navigation, form and meeting state was view `@State`. The open risk is lifecycle parity (A6-1).

A6-1. [API] [major] View lifecycle effects are re-enacted by hand, and nothing checks the copy
- Needed: the list reloads its file in `.onAppear`; the meeting starts speech and its timer in `.task`, and writes the history in `.onDisappear`. Headless, none of these run.
- Docs said: README "What `.headless` replaces": move view-owned effects into the model, "or have the adapter's handlers do the same"; "A generic per-screen lifecycle hook, a headless `.task`, is not part of 1.0.0."
- What it took: the handlers call the bodies: `start-meeting` awaits the `.task` body, `tick` and `back` call the `.onDisappear` body after the pop, and `back` from detail calls the list's load. That SwiftUI runs `.onAppear` on a pop and `.onDisappear` after a self-dismiss is my reading; a headless run cannot confirm it. It decides real results here: a finished meeting is recorded twice, and going back to the list drops the unsaved history. About 10 minutes, plus the residual risk.
- Suggested fix: a "lifecycle parity" section listing the callbacks an adapter usually re-enacts, with the advice to cover each by one UI test; later, enter and leave hooks per route so those bodies have one home the session calls.
- Status: fixed in 1.2.0 (`-headlessViews live`: the views stay mounted and run their own callbacks, so the handlers call none. Run on this app: a pop ran `.onDisappear` once, a pop to the list ran its `.onAppear`, and a meeting that ran out dismissed itself and ran `.onDisappear` once. The default mode still needs the hand-called copy).

A6-2. [README] [major] The README at tag `v1.0.0` still installs `1.0.0-rc.3`
- Needed: the version to pin and the tag to clone.
- Docs said: `exact: "1.0.0-rc.3"` (Package.swift and the traits example), "Exact Version, `1.0.0-rc.3`" (Xcode), and `--branch v1.0.0-rc.3` twice. moves.md is headed "Design note for HeadlessKit 1.0.0-rc.3".
- What it took: I used `1.0.0` because my brief named it, and checked the tag with `git ls-remote --tags`. An adopter who copies the README pins the release candidate. About 2 minutes.
- Suggested fix: replace the five occurrences at release; add a release check that greps the README for a version other than the tag.
- Status: fixed in 1.1.0 (as A4-5; docs/moves.md is headed 1.0.0).

A6-3. [README] [major] No guidance for an app whose screens live in a local Swift package
- Needed: where to add the dependency when the `App` is five lines and every view, model and service is in local packages with internal types.
- Docs said: "Add the package to the app's Xcode project and link `HeadlessKit` and `HeadlessKitUI` to the app target"; "Add … to the app target only". The `Package.swift` example is the `.package(url:)` line alone.
- What it took: guessed. The dependency went into `Library/Package.swift`, with `.product(name: "HeadlessKit", package: "HeadlessKit")` on two targets and `HeadlessKitUI` on the one that holds the root view; nothing was added to the app target. It resolved by URL and the Release footprint still passed, which the docs do not promise for this shape. About 3 minutes.
- Suggested fix: one paragraph and the `.product` lines for package-based apps, stating that the adapter goes in the module that owns the model and that the footprint holds when a local package links the kit.
- Status: fixed in 1.1.0 (README "Screens in a local Swift package": the `.product` lines, which target links which product, and that the footprint held).

A6-4. [README] [minor] No recipe for a timer
- Needed: run a 10-minute meeting to its end without waiting. The timer is a `Task.sleep(for: .seconds(1))` loop the view starts from `.task`; the app has no clock type.
- Docs said: "Substitute what nobody can answer headless (a clock, …) in the `App`'s `init`"; a handler "awaits a readiness signal, never a duration". SyncUps' `tick` appears in API.md and moves.md only as an example of outcomes.
- What it took: inferred from the `tick` example: the model takes a flag that leaves the loop off, and `tick seconds=n` calls the timer's own beat function n times, with outcomes `[.stays, .route(detail)]`. It worked first time (about 310 beats and one skip, 1 ms of handler time). About 5 minutes of inference.
- Suggested fix: a short "Timers" recipe in "What `.headless` replaces" with exactly this shape, for an app with a clock and for one without.
- Status: fixed in 1.1.0 (README "Timers").

A6-5. [README] [minor] Launch-time view effects: the docs never say where they go
- Needed: the list is loaded from the file by `.onAppear`; headless, the app would start empty after every launch and `relaunch` would show nothing.
- Docs said: the Dependencies bullet covers substitution in the `App`'s `init`; "`application` runs once" is said of the closure, with refusal as its only named use.
- What it took: guessed that the `application` closure is the place: `.headless { model.preparedForHeadless() }` loads the scrums and turns the timer off. About 2 minutes.
- Suggested fix: say it in "View-owned effects": what the root view does on appear goes in the `application` closure.
- Status: fixed in 1.1.0 (README "Adopt in a SwiftUI app" and "Loads on appear, on disappear and at launch": the `application` closure).

A6-6. [scenario] [minor] `stage` re-applies on `relaunch`, so a fixture and a persistence check cannot share a scenario
- Needed: start from a prepared file, change it through the app, relaunch, and see the change.
- Docs said: clearly, in SCENARIOS.md: staging happens before every launch, "Never stage a path the scenario expects the app to keep across a `relaunch`".
- What it took: two scenarios: persistence without a fixture, built up by actions; the fixture one ends by asserting that the relaunch restored the staged file. About 2 minutes. The doc was right; the limit cost the split.
- Suggested fix: a way to stage once per installation, or a `relaunch` form that skips staging.
- Status: open.

A6-7. [CLI] [minor] Derived data inside the repository breaks a lint build phase; a build-tool plugin needs a flag
- Needed: a `build` argv that works for an app with a SwiftLint run-script phase and the SwiftLint build-tool plugin.
- Docs said: the example `headless.json` uses `-derivedDataPath .build/headless`; nothing on plugins.
- What it took: the app's `swiftlint` phase lints the working directory, found the package checkouts under `.build/headless/SourcePackages` and failed the build on third-party sources; fixed with `excluded: [.build]` in the app's `.swiftlint.yml`. The build also fails at "Validate plug-in" without `-skipPackagePluginValidation` (checked). About 3 minutes.
- Suggested fix: a note beside the example: tools that scan the repository see in-repository derived data, and a non-interactive build with a build-tool plugin needs `-skipPackagePluginValidation`. (I also passed `-skipMacroValidation`; whether this app needs it was not tested.)
- Status: fixed in 1.1.0 (README "headless.json": the note on `-skipPackagePluginValidation` and on tools that scan in-repository derived data).

A6-8. [scenario] [nit] No length expectation for an array
- Needed: "the history has exactly two entries".
- Docs said: the expectations are `route`, `notRoute`, `equals`, `exists`, `absent`, `matches`, `error`.
- What it took: `{"exists": "/state/history/1"}` with `{"absent": "/state/history/2"}`, or `equals` on the whole array.
- Suggested fix: a `count` expectation, `{"count": {"pointer": "/state/history", "value": 2}}`.
- Status: open.

A6-9. [API] [nit] The `application` closure's signature is not shown
- Needed: whether the closure may be async, may throw, and what it returns.
- Docs said: `.headless(when:endpointFile:onStatus:application:)` by name; "`application` runs once, on the main actor"; examples return the model.
- What it took: assumed a synchronous closure returning the application; it compiled.
- Suggested fix: print the two signatures in "Serving it: HeadlessKitUI", as API.md does for `HeadlessAction`.
- Status: fixed in 1.1.0 (README "Adopt in a SwiftUI app" and docs/API.md "Serving it: HeadlessKitUI" print the full declarations).

A6-10. [API] [nit] A text field and its button as one action
- Needed: "type a name, tap +", where + is disabled while the field is empty.
- Docs said: "An action the UI would disable is absent, not present and failing"; values that depend on the model "stay in the handler: throw `invalidArgument`".
- What it took: one action `add-attendee name=…` that sets the field and throws `invalidArgument` for an empty name. The two rules pull apart here: the action cannot be absent, since its own argument enables it.
- Suggested fix: one sentence and an example for an action whose argument is the enabling input; a `minLength` on string parameters would let the session refuse it.
- Status: partly fixed in 1.1.0 (docs/API.md "HeadlessScreen": one action that takes the text and throws `invalidArgument`); a `minLength` on string parameters: fixed in 1.2.0 (`ParameterSpec(…, minLength:)`, counted in characters with nothing trimmed, checked by the session and the lint).

A6-11. [CLI] [nit] `up` after `test` serves the last scenario's data; `swift run` adds about 3 s per `exec`
- Needed: a clean app for a few `exec` commands after a test run.
- Docs said: `up` keeps the installation's data; `reset` erases the device. Both true.
- What it took: `exec state` showed two scrums left by the last scenario's fixture until I ran `reset`. Each `swift run … exec` took 2 to 4 s, mostly SwiftPM.
- Suggested fix: have `test` say that its devices keep the last scenario's data, and mention running the built `headless` binary directly for interactive use.
- Status: partly fixed in 1.1.0 (README "Drive it from the command line": `up` after `test` serves the last scenario's data, and the built binary can be run directly); `test` itself does not say it.

A6-12. [sample-limit] [minor] The app has no control that deletes a scrum
- Needed: a delete-scrum scenario.
- Docs said: each action calls the same code the control calls.
- What it took: nothing calls `DataStorage.delete`, so no action was written. The app's only delete, swiping an attendee out of the form, is covered by `remove-attendee`, with an out-of-range index as an expected error.
- Suggested fix: none for the kit.

A6-13. [sample-limit] [minor] Scenarios pin app behavior that looks like bugs
- Needed: assertions on what the app really does.
- Docs said: nothing applies.
- What it took: driving the model headless showed, within minutes: a meeting that runs out is recorded twice (`updateProgress`, then `.onDisappear`); the history is never saved to the file, so it is lost on relaunch and on going back to the list; Done in the edit form drops the history; a meeting that speech permission refused is still recorded; both alerts bind to `.constant(…)` and cannot be dismissed, so they are `state` fields, not routes. Also, in the Simulator the app uses an in-memory file mock, so the headless launch substitutes the real `FileService`: the pattern of the docs, inverted. The scenarios assert the behavior as it is; nothing was fixed.
- Suggested fix: none for the kit; a line in the README that a first adoption tends to surface such behavior would set expectations.
- Status: open (no README line was added).

---

## Adoption 7: RxExample-iOS (ReactiveX/RxSwift, MIT), HeadlessKit 1.0.0, 2026-10-02

- Result: adopted. A UIKit app with an app delegate, storyboards and reactive bindings serves over `HeadlessServer` with its real UI kept on screen; 12 routes, 32 catalog actions, 4 scenarios (62 steps, 101 expectations, 8 expected errors) pass against the app's own controls, bindings and view models.
- Time from clone: kit linked and building 5 min, first `headless up` 11 min, first green `headless test` 17.5 min (an agent's pace; two app-side launch crashes took 3 of those minutes).
- Size: adapter 728 lines (576 of code; 70 are UIKit settle/drive helpers the kit could own, 41 are substitutions), entry wiring 8 lines, 7 app lines changed so the adapter can reach behavior (6 storyboard segue identifiers, 1 singleton made substitutable), `headless.json` 8 lines.
- Footprint PASS with `HeadlessKitTransport` linked into the app (Release 0 symbols / 0 modules, Debug control 4757 / 39). No kit bug found. Kit sources, tests, examples and CHANGELOG were never read; everything below was worked out from the README and its three linked documents.

A7-1. [UIKit] [major] No documented way for an app-delegate and storyboard app to enter headless mode
- Needed: where a UIKit app starts serving, which products it links, and who keeps the server alive.
- Docs said: README: "An app links `HeadlessKit` and `HeadlessKitUI`. The other products are for host tools and tests", then "Adopt in a SwiftUI app" only. API.md has one sentence, "The loopback JSON Lines server `HeadlessServerView` runs, for an app that serves without SwiftUI", and a six-line `HeadlessServer(session:endpointFile:onTermination:)` snippet with no call site. `HeadlessLaunch` guidance says "in the `App`'s `init`".
- What it took: guessed all of it. Linked `HeadlessKit` + `HeadlessKitTransport` (the product the README says an app does not link) and not `HeadlessKitUI`; called a static `start()` from `application(_:didFinishLaunchingWithOptions:)` under `#if DEBUG` when `HeadlessLaunch.isRequested`; kept the adapter and the server in a static so they outlive the call; started the server in a `Task { @MainActor in try await server.start() }`; printed status by hand since `onStatus` belongs to the SwiftUI view. It worked on the first launch, and the footprint check still passes with Transport linked. In a scene-based app the window does not exist yet in `didFinishLaunching`, so the adapter must look it up lazily on every `currentScreen()`.
- Suggested fix: an "Adopt in a UIKit app" README section with this exact call site, and a one-call entry (`HeadlessKitUIKit`, or a function in Transport) that mirrors `.headless { … }`: reads the launch, builds session and server, retains them, reports `HeadlessStatus`. Correct the product table: an app without SwiftUI links Transport.
- Status: fixed in 1.1.0 (as A5-1: `HeadlessKitUIKit`, `HeadlessUIKit.serve`, docs/UIKIT.md with both call sites, the corrected product table).

A7-2. [UIKit] [major] A handler returns before bindings scheduled on the main queue have delivered, and the kit has no way to wait for them
- Needed: the response's `state` to be the state after the action, when the control's event flows through `Observable.system(…, scheduler: MainScheduler.instance)`.
- Docs said: "The handler … returns once their effect has completed. When the effect is asynchronous, await it: a readiness signal, never a duration. `HeadlessWait.until(timeout:pollInterval:_:)` polls a condition … for a handler that has nothing better to await."
- What it took: `HeadlessWait.until` needs a predicate, and a calculator key has none (pressing `0` on `0`, or any key whose result equals what is shown). Without anything, the response is stale. Reproduction, `HeadlessExperiments/no-main-queue-turn.json` (launch argument `-rxHeadlessNoDrain` skips my wait): `goto calculator`, `perform press key=7` answers `/state/screen` = `"0"`, expected `"7"`. I wrote `mainQueueTurn()`: `withCheckedContinuation` resumed from `DispatchQueue.main.async`, which returns after everything already enqueued on the main queue has run. With it all 62 steps pass; in the green run's report a key press or a typed field takes 0 to 2 ms, a push, pop or alert 20 to 80 ms, and `sign-up` 321 to 354 ms (its simulated 300 ms delay), with no sleep anywhere.
- Suggested fix: ship it: `HeadlessWait.mainQueueDrained()`, documented as the readiness signal for main-queue-scheduled bindings (RxSwift `MainScheduler`, Combine `receive(on: DispatchQueue.main)`, `DispatchQueue.main.async` in view models). Better, a session option that drains once after every handler before the response is built, since an adopter who forgets it gets stale state with `ok: true`.
- Status: fixed in 1.1.0 (`HeadlessWait.mainQueueDrained()`; `HeadlessSession(…settle:)` awaits a settle after every handler; `HeadlessUIKit.serve` installs one that drains the main queue).

A7-3. [UIKit] [major] A push sent right after a pop does not land, and the error points at the declaration
- Needed: `goto examples` (back) followed at once by `goto numbers` in one scenario.
- Docs said: nothing about UIKit transitions. On `undeclaredTransition`: "the message says what was accepted and which declaration would accept it".
- What it took: one failed full run. `popViewController(animated: false)` with `UIView.setAnimationsEnabled(false)` still leaves a transition in flight briefly; the next handler's `performSegue` had not taken effect when the handler returned (dropped or deferred by UIKit; I did not determine which) and the step failed with `undeclaredTransition: 'open-numbers' on 'examples' landed on 'examples'; declared: numbers; … if the app may do this, add .stays to the outcomes of 'open-numbers' on 'examples'`. The advice is wrong here: the declaration was right, the handler returned too early. It did not show under `headless exec`, where each command is a separate process seconds apart. The fix was a UIKit idle test awaited by every handler: `navigationController.transitionCoordinator == nil`, the presented controller neither `isBeingPresented` nor `isBeingDismissed`, and `topViewController.viewIfLoaded?.window != nil`.
- Suggested fix: provide `HeadlessWait.untilIdle(_ navigationController:)` in a UIKit helper; document that non-animated UIKit navigation is still asynchronous; add to the `undeclaredTransition` message when the app stayed on the origin: "or the handler returned before the navigation finished".
- Status: fixed in 1.1.0 (`HeadlessUIKit.settle` waits until no view controller is in transition, after every handler; `Examples/UIKitCounterApp` pushes straight after a pop; the `undeclaredTransition` text, as A5-12).

A7-4. [UIKit] [major] Serving without showing the view controllers is not possible when behavior lives in their bindings, and the docs assume it always is
- Needed: to know whether a UIKit app can replace its UI with a status line as `.headless` does.
- Docs said: "Operate a real app without its UI"; "`.headless` replaces the whole view subtree … Nothing in those views runs … What the app does in its views must move where the adapter reaches it"; "every navigation fact the adapter reads … must live in a model".
- What it took: a decision the docs do not help with. In this app the calculator's state is a stream created in `viewDidLoad`, the numbers adder's state is three `UITextField`s, validation is bindings between outlets. There is no model to move anything to without rewriting each example. I kept the storyboard UI on screen and drove it; zero lines of behavior moved for the calculator, numbers, validation and both tables. Costs of that mode the docs never mention: animations must be disabled, transitions must be awaited (A7-3), alerts are real `UIAlertController`s, and a system permission prompt (this app asks for location at launch) appears over the app with no project hook to pre-grant it; it did not block serving.
- Suggested fix: document "live UI" as the supported UIKit mode, with its checklist (disable animations, keep foreground, await transitions, substitute services in `didFinishLaunching`), and say plainly that the view-free mode needs a model layer the app may not have. Add a `headless.json` key for `simctl privacy` grants.
- Status: partly fixed in 1.1.0 (docs/UIKIT.md documents the live UI as the UIKit mode, with its limits, and says the view-free mode needs a model layer); `simctl privacy` grants: fixed in 1.2.0 (`"privacy": ["location"]` in a launch block, a scenario's or the project-wide one in `headless.json`).

A7-5. [UIKit] [major] Nothing says how a route is derived from a `UINavigationController` stack and presented controllers
- Needed: `currentScreen()` for a navigation stack built by storyboard segues, with alerts on top.
- Docs said: only SwiftUI shapes: "a selected tab, a navigation path or a sheet's flag". "Keep no separate navigation stack in the adapter."
- What it took: worked out: the route is a `switch` over `navigationController.topViewController` cast to each controller class (a type check, not a name string), preceded by `navigationController.presentedViewController as? UIAlertController` when it is not `isBeingDismissed`, which becomes a sub-route (`simple-validation/alert`) whose state is the alert's title, message and button titles. `topViewController?.loadViewIfNeeded()` before reading outlets. One generic `AlertScreen` serves three routes with a catalog built per origin (`AlertScreen.catalog(backTo:)`), which the map-wide catalog handled well.
- Suggested fix: a UIKit paragraph in API.md under `HeadlessApplication` with this pattern, including presented controllers and the `isBeingDismissed` trap.
- Status: fixed in 1.1.0 (docs/UIKIT.md "Derive the route from the controllers", with presented controllers and the `isBeingDismissed` trap).

A7-6. [UIKit] [minor] No guidance on what an action calls when the behavior is a binding on a control
- Needed: "the same code the control calls" for `rx.tap`, `rx.text`, `rx.itemDeleted`, `rx.itemMoved`, `rx.modelSelected`, a bar button and a storyboard segue.
- Docs said: "each action calls the same model methods the view calls".
- What it took: worked out, all confirmed by the scenarios: `UIButton` → `sendActions(for: .touchUpInside)`; `UITextField` → set `text`, then `sendActions(for: .editingChanged)` (setting `text` alone fires nothing); `UIBarButtonItem` (Edit) → `UIApplication.shared.sendAction(item.action, to: item.target, from: item, for: nil)`; row tap → `tableView.delegate?.tableView?(_:didSelectRowAt:)`; swipe delete and drag → `tableView.dataSource?.tableView?(_:commit:forRowAt:)` and `…(_:moveRowAt:to:)`, which the reactive proxies observe; static-cell segues → `performSegue(withIdentifier:)`, which needed identifiers added to six anonymous storyboard segues. Availability must be read from the control (`isEnabled`, `isEditing`) and the action left out, since, as far as I know, `sendActions` does not check it (not tested here); that gave the expected `unknownAction` errors for free.
- Suggested fix: a "UIKit control cookbook" table in API.md, or the same as helpers (`HeadlessUIKit.tap(_:)`, `.type(_:into:)`).
- Status: fixed in 1.1.0 (docs/UIKIT.md "What an action calls"); helpers such as `tap(_:)` are not shipped.

A7-7. [README] [minor] The README at tag `v1.0.0` installs `1.0.0-rc.3`
- Needed: the version to pin and the tag to clone.
- Docs said: `exact: "1.0.0-rc.3"`, "Exact Version, `1.0.0-rc.3`", `gh repo clone … -- --branch v1.0.0-rc.3` (twice), `traits` example with rc.3; API.md and moves.md speak of "Behavior changes in 1.0.0-rc.3".
- What it took: `git ls-remote --tags` showed `v1.0.0` and `v1.0.0-rc.3` are the same commit; I used `1.0.0` and `--branch v1.0.0`.
- Suggested fix: bump every version string at release; a release check that greps the README for the previous tag.
- Status: fixed in 1.1.0 (as A4-5).

A7-8. [API] [minor] `HeadlessWait.until` is documented by label only
- Needed: to call it.
- Docs said: "`HeadlessWait.until(timeout:pollInterval:_:)` polls a condition on the main actor and returns `false` on timeout".
- What it took: two failed builds: the parameters are `Duration`, not seconds as everywhere else in the docs (`timeout` in seconds for `wait`), and the call `throws`.
- Suggested fix: print the full signature and defaults in API.md, as for every other type, and say what it throws.
- Status: fixed in 1.1.0 (as A4-4).

A7-9. [CLI] [minor] `headless up` reports a launch crash without its reason
- Needed: why the app exited at launch (twice, both app faults: Rx frameworks not embedded, then iOS 27's scene life cycle assertion).
- Docs said: the tool printed "the app on headlesskit-rx-a exited during launch; check its launch arguments (an unknown one can stop it) and the device log".
- What it took: `simctl launch --console-pty` for the dyld message, then parsing the newest `.ips` in `~/Library/Logs/DiagnosticReports` for the UIKit assertion.
- Suggested fix: on a launch exit, print the app's stderr (dyld errors land there) and the path and termination reason of the newest crash report for the bundle.
- Status: fixed in 1.1.0 (a launch that exits prints the end of the app's standard error and the newest crash report for its executable, with its exception and termination lines).

A7-10. [README] [minor] Install is described only through Xcode's dialogs
- Needed: to add the package from the command line.
- Docs said: "In Xcode, choose File > Add Package Dependencies…".
- What it took: 41 hand-written `project.pbxproj` lines (`XCRemoteSwiftPackageReference`, two `XCSwiftPackageProductDependency`, two build files, `packageReferences`, `packageProductDependencies`) and `objectVersion` 46 → 52. Resolution by URL with `xcodebuild` worked at once with the system's GitHub credentials; no `-scmProvider system` was needed.
- Suggested fix: show the pbxproj entries, or note that a `Package.swift`-less project needs Xcode once.
- Status: fixed in 1.1.0 (as A5-10).

A7-11. [UIKit] [minor] Substituting dependencies has no UIKit counterpart in the docs
- Needed: no network and no random sign-up result in headless mode.
- Docs said: "Substitute what nobody can answer headless … in the `App`'s `init`, before the models are built."
- What it took: the equivalent is `didFinishLaunching`, before the first `viewDidLoad`. `URLProtocol.registerClass` answers every `URLSession.shared` request locally with no app change (three users for the editing table, a GitHub where only `taken` exists), so the app's own request and parsing code still runs. The sign-up dice (`arc4random() % 5`) needed one app line: `static let sharedAPI` became `static var sharedAPI: GitHubAPI`, replaced by a subclass that overrides only `signup`.
- Suggested fix: name `didFinishLaunching` in the Dependencies bullet and mention `URLProtocol` as the zero-change network substitute.
- Status: fixed in 1.1.0 (docs/UIKIT.md "Substitute dependencies": `didFinishLaunching`, and `URLProtocol.registerClass`).

A7-12. [sample-limit] [minor] A `UIAlertAction`'s handler cannot be run
- Needed: `dismiss` on an alert to do what its button does.
- Docs said: nothing.
- What it took: UIKit has no public way to invoke a `UIAlertAction`'s handler, so `dismiss` calls `alert.dismiss(animated: false)` and no handler runs. Here the only consumer is a `print`, so nothing observable is lost; in an app whose alert buttons do work, the alert must be built through a seam the adapter can call. Also not modeled: the image picker, geolocation, the two network searches, the picker and partial-updates examples (they land on route `unsupported`), and "add" on the editable table, which the app does not offer.
- Suggested fix: a doc note in the UIKit section.
- Status: fixed in 1.1.0 (docs/UIKIT.md "What an action calls": a `UIAlertAction`'s handler cannot be called; extract it).

A7-13. [scenario] [nit] Positive: catalog, lint and coverage paid for themselves
- Needed: confidence that 62 hand-written steps name real actions.
- Docs said: "A catalog is more to write, and it makes the map the app's inventory".
- What it took: 12 `RouteDeclaration`s and 32 `ActionSpec`s. `test --lint` on a deliberately broken file caught an unknown action, `'field' must be 1 to 3, got 9`, and `'calculatr'` with a "did you mean". `--coverage` reported 28 of 32 pairs executed. `ParameterSpec(allowed:)` gave the calculator's expected `invalidArgument` without handler code.
- Suggested fix: none; keep.

---

## Round 2 on 1.0.1-rc.1 (Shell, Ice Cubes, Countries), 2026-10-02

Three more outside adoptions, each pinned to `v1.0.1-rc.1` and working from the docs at that tag:
Shell (UIKit, coordinators, sign-in), Ice Cubes (large SwiftUI app over 13 local packages) and
clean-architecture-swiftui (Countries) a second time. All three reached green scenarios in 17 to
19 minutes with a Release footprint of 0, and found one kit bug (C2-5). The clones were deleted;
these findings are the record.

### Shell (UIKit), S2


**Kit bugs: none found.** Everything the docs describe behaved as described.

S2-1. [UIKit] [major] `settle` does not cover a control whose target starts a Swift `Task`, and the docs give no pattern for it
- Needed: a handler that returns when a sign-in, a save, a delete or a sign-out has finished. In this
  app every one is `button → Task { await viewModel.x() } → use case → actor → delegate → another Task →
  push or present`. 7 of 22 handlers needed their own wait.
- Docs said: UIKIT.md lists what `settle` does not wait for (a background queue, a timer, a non-VC
  animation) and points to `HeadlessWait.until`. Swift concurrency is not named, and it is the common
  case in a current app. The docs did try to cover it, generically.
- What it took: `HeadlessWait.until` on a UI fact. The trap: right after the tap nothing has started,
  so "not loading and an error is shown" is already true from the previous attempt, and the handler
  returns the stale result. I wrote an 11-line helper that counts `@Published` emissions to know the
  attempt has started. Worked first time, but it is the hardest part of the adapter and the likeliest
  place for an adopter to ship a flaky handler.
- Suggested fix: a UIKIT.md section "A control that starts a Task", naming the stale-condition trap,
  with the pattern; ideally a kit helper, such as a `HeadlessWait` that takes a publisher or an
  "after the next change of" form.
Status: partly fixed in 1.1.0 (docs/UIKIT.md "A control that starts a Task" and docs/API.md name the stale-condition trap and the `HeadlessWait.until` pattern). A kit wait for "the next change": fixed in 1.2.0 (`HeadlessWait.untilChanged(timeout:pollInterval:_:after:until:)` snapshots a value, runs the trigger and waits until it differs and the work is over; `settle:` on `.headless` and `HeadlessServerView`). Finding the `Task`s an action started is refused: it needs Task introspection.

S2-2. [UIKit] [minor] The root view controller does not exist yet when `serve` runs in a coordinator app with a scene delegate
- Needed: where to call `serve` and what the adapter may assume. Here the window exists in
  `willConnectTo`, but the root is assigned later, in a `Task` after the keychain restore.
- Docs said: the scene-delegate example is `try AppHeadless(window: window)` with a root already
  there; the look-it-up-on-every-call pattern and `LaunchingScreen` appear only under "Without a
  scene delegate". Partly covered, under the wrong heading.
- What it took: applying that section's pattern anyway: a `launching` route with app moves to
  `login` and `dogs`, and `wait route` as every scenario's first step. No trouble once found.
- Suggested fix: move the pattern out of "Without a scene delegate" into "Start serving" as "when
  the root arrives later (async boot, coordinators)".
Status: fixed in 1.1.0 (docs/UIKIT.md "When the root arrives later").

S2-3. [UIKit] [minor] Reaching `private` controls is not mentioned
- Needed: `login.loginButton`, the text fields, each view model.
- Docs said: examples read `controller.saveButton` as if it were visible; nothing about access. Not
  covered.
- What it took: 21 modifiers widened in 6 files, the bulk of the app diff. I chose `private(set)`.
- Suggested fix: one paragraph: expect to widen access, prefer `private(set)` or a `#if DEBUG`
  extension in the controller's own file, and say which the kit recommends.
Status: fixed in 1.1.0 (docs/UIKIT.md "Reaching private controls").

S2-4. [API] [minor] No guidance on whether an operation the app rejects is `ok: false` or state
- Needed: to express "sign-in was rejected" and assert it as an expected error.
- Docs said: API.md's `actionFailed` row says the message is "the text the app would show", which
  hints at throwing; UIKIT.md throws `HeadlessError(.actionFailed, …)` only for a missing button.
  Nothing says which to choose. Not covered.
- What it took: the handler throws `HeadlessError(.actionFailed, <banner text>)` when the app shows
  its error, and state carries the same text. It reads well in scenarios (`error` + `/state/error`).
  The cost: a thrown handler skips `settle` and the landing check, and the catalog cannot say "this
  action can fail", so `.stays` is not declared and nothing documents the failure but the summary.
- Suggested fix: a short "Modeling a refused operation" section with the recommended choice.
Status: fixed in 1.1.0 (docs/API.md "Errors": throw `actionFailed` with the user-facing text and show it in state; what a throw skips).

S2-5. [UIKit] [minor] The network stub is named but not shown, and its one trap is not mentioned
- Needed: a fixture-backed `URLProtocol` that can tell a right password from a wrong one.
- Docs said: UIKIT.md and the README name `URLProtocol.registerClass` and `stage`. Covered as a
  technique; no code.
- What it took: 80 lines. The trap: inside a `URLProtocol`, `request.httpBody` is nil for a
  `URLSession` request; the body is in `httpBodyStream`. I knew it; an adopter who does not gets a
  stub that never matches a login body.
- Suggested fix: ship a 40-line sample `FixtureProtocol` in the docs or an example, with the stream
  read and a "no fixture fails closed" default.
Status: partly fixed in 1.1.0 (docs/UIKIT.md names the `httpBodyStream` trap and fail-closed misses; no sample protocol shipped).

S2-6. [sample-limit] [minor] Wall-clock rules in a view model cannot be driven
- Needed: failed attempts closer than 1 s, and the 30 s lockout.
- Docs said: substitute a clock, or give the model a flag (README "Dependencies", "Timers"). Covered.
- What it took: nothing added; I ordered scenarios around it and left the lockout unmodeled. The
  first hand-driven `exec` pair hit it at once.
- Suggested fix: none needed in the kit; a scenario `sleep` would be the wrong tool. Worth one line
  in UIKIT.md that `Date()` comparisons need a seam like any clock.
Status: open (sample limit; the README's clock and timer advice applies).

S2-7. [scenario] [minor] No way to deliver a deep link, and the UIKit doc does not mention them
- Needed: open `shell://reset-password?token=…`, the only way into the reset screen.
- Docs said: the README mentions a deep link only as a SwiftUI one-shot trigger. Not covered for
  UIKit; no scenario step or `exec` command opens a URL.
- What it took: an action `open-reset-link(token)` that calls `SceneDelegate.handleDeepLink` (made
  internal), then waits for the presented controller.
- Suggested fix: a recipe in UIKIT.md (call the scene delegate's handler from an action), or a host
  step that runs `simctl openurl` on the installation's device.
Status: fixed in 1.2.0 (the scenario step `openURL` and `headless open <url>` deliver the link with `simctl openurl` to a running app; a link that starts the app is not supported).

S2-8. [API] [minor] `Route` collides with an app type of the same name
- Needed: `var route: Route` in a screen.
- Docs said: nothing about name clashes. Not covered.
- What it took: the app has its own `enum Route`; inside the app module it shadows the kit's. I saw
  it coming and wrote `typealias ScreenRoute = HeadlessKit.Route` before the first build, so I did
  not see the compiler's message.
- Suggested fix: a note in API.md, or a non-colliding alias in the kit.
Status: open (a `Route` name clash is resolved with `HeadlessKit.Route`; not documented).

S2-9. [UIKit] [nit] Alerts: telling them apart, and text fields
- Needed: three different alerts are all `UIAlertController`, so the documented `as?` cast does not
  distinguish them; one has a text field.
- Docs said: cast to the class; extract a `UIAlertAction` handler. Nothing on which alert it is, or
  on alert text fields. Partly covered.
- What it took: `alert.view.accessibilityIdentifier` for the one whose OK has a handler,
  `textFields` and the presenter for the others; set `alert.textFields?.first?.text`, dismiss,
  settle, then call the extracted method.
- Suggested fix: two sentences in "Presented controllers".
Status: partly fixed in 1.2.0 (docs/UIKIT.md "Several alerts of one class on one controller": a shared constant, or an `accessibilityIdentifier` set where the alert is presented); an alert's text field is open.

S2-10. [CLI] [nit] An `exec` argument of the wrong type answers in plain text, not JSON
- Needed: a uniform response when exploring. `exec perform delete index=abc` prints
  `Error: 'delete': 'index' must be an integer within ±9007199254740991, got 'abc'` on stderr, exit 1.
- Docs said: "an `exec` command the command line rejects" exits 1; the examples are `exec frob` and
  a bad `--format`. Loosely covered.
- What it took: nothing.
- Suggested fix: say that a value the command line cannot convert is rejected by the tool, in text.
Status: partly fixed in 1.1.0 (README says a value the command line cannot convert is rejected by the tool, in text; the output is unchanged).

S2-11. [README] [nit] Which device the tool creates is not stated
- Needed: to know what the scenarios run on. It made an iPhone SE (3rd generation) on iOS 27.0, the
  newest runtime, with two runtimes installed.
- Docs said: devices are named `<devicePrefix><installation>`, created and erased. Not covered.
- What it took: nothing; I read it off `simctl list` after the runs.
- Suggested fix: one sentence on the device type and runtime chosen, and whether it can be set.
Status: fixed in 1.2.0 (README "Quick start": the runtime and iPhone model the tool chooses, and that a device created beforehand under that name, an iPad say, is used as it is).

S2-12. [README] [nit] Resolving "on its own" goes to the default DerivedData, not the build's
- Needed: to resolve before the first build, into the derived data the `headless.json` build uses
  (`.build/headless`). I added `-derivedDataPath` to the documented command and it failed: `The flag
  -scheme, -testProductsPath, or -xctestrun is required when specifying -derivedDataPath`. With
  `-scheme Shell` it resolved in 3 s. I did not run the documented form as written; without
  `-derivedDataPath` it would resolve into Xcode's default location, which the build does not use.
- Docs said: `xcodebuild -resolvePackageDependencies -project <App>.xcodeproj`. Covered, incompletely.
- What it took: adding `-scheme Shell`.
- Suggested fix: show the form with `-scheme <App> -derivedDataPath .build/headless`.
Status: fixed in 1.1.0 (README "Without the Xcode GUI": the resolve command with `-scheme` and `-derivedDataPath`).

What worked without friction, for balance: the pbxproj recipe (exact entries, pasted, resolved by URL
with Xcode's own git, no `-scmProvider` needed); `HeadlessUIKit.serve` and automatic settling for
every push, pop, present and dismiss; the bar-button, table-row and swipe-delete recipes; the
`isBeingDismissed` warning; directory staging; `up --launch`; the lint's static reachability check;
`--coverage`; the error messages, each of which said what to do next.

### Ice Cubes (SwiftUI, local packages), I2


I2-1. [README] [major] An app split over many local packages has no documented way to place the adapter
- Needed: the timeline's model is `internal` in the Timeline package, the status detail's in StatusKit, and
  navigation and settings are in the app target; all are view-owned `@State`.
- Docs said: "Screens in a local Swift package" covers one package that holds the screens and the call site:
  "Put the adapter in the module that owns the model". Nothing for an adapter whose models live in several modules.
- What it took: the kit in two places (pbxproj and one `Package.swift`), a 104-line public facade in the Timeline
  package that owns its own view model and returns `JSONValue`, two `public` keywords in StatusKit instead of a
  third site, and a resolution probe to learn the pins must match exactly.
- Suggested fix: a section for multi-package apps: a facade per package versus widening access, that each site
  needs the same requirement, and that a view-owned `@State` model has no instance in headless mode (own one in
  the adapter, or hoist it).
- Docs at this tag: partly (single-package case only).
Status: fixed in 1.1.0 (README "Screens in a local Swift package": several packages, the facade, matching requirements, view-owned models).

I2-2. [CLI] [major] A `HeadlessRefusal` is invisible to the host: `up` waits 120 s, then suggests a rebuild
- Needed: to learn why `headless up` (no `--launch`) did not come up. My adapter had refused: no fixtures staged.
- Docs said: API.md: throw `HeadlessRefusal` to refuse serving; the status is `.refused`, shown in the view and
  given to `onStatus`. The README's "A launch that exits" covers only an app that exits.
- What it took: 120 s, then `did not accept a connection within 120 s (no endpoint published); is it a Debug
  build that serves headless mode? Rebuild with headless build`. I knew the cause only because I wrote the refusal.
- Suggested fix: publish `.refused` and `.failed` where the tool looks (beside the endpoint file, or a stderr
  line by default as `HeadlessUIKit.serve` prints), have `up` and `test` stop at once with the reason, and on any
  timeout print the stderr tail as they do for an exit.
- Docs at this tag: no.
Status: fixed in 1.1.0 (`status.json` beside the endpoint file; `up` and `test` stop at once with the app's reason; a timeout prints the standard error so far).

I2-3. [API] [major] A flat route fits a per-tab stack of typed destinations only by enumeration
- Needed: routes for (tab, `[RouterDestination]` of any depth, a sheet over it), with 29 destinations and 25 sheets.
- Docs said: outcome sets and `narrowedTo:` (API.md, moves.md), with tab-keeps-its-path as a known case. Nothing
  on stacks, depth, or a destination that carries a value.
- What it took: every action that uncovers something (`back`, `close`, `show-settings`, `leave`) declares every
  route the stack can show and narrows by peeking under the top; a catch-all `unmodeled` route so an unmodeled
  destination is not an undeclared landing; identity (which status) in state, not in the route. The same
  destination on another tab would need a prefixed copy, so routes grow as tabs times destinations.
- Suggested fix: a recipe for NavigationStack path plus sheet plus tabs; consider an outcome that means "whatever
  is underneath" and a way to share one route declaration across tabs.
- Docs at this tag: the mechanism yes, the pattern no.
Status: documented in 1.2.0 as a pattern, no API (README "More than one position", docs/moves.md "More than one position"): the route stays flat, the other positions go in `context()`, `back` is narrowed to the screen underneath, identical destinations share a route. The enumeration remains.

I2-4. [README] [minor] An `.onAppear` that navigates has to be copied into the launch closure and into each action
- Needed: the signed-out timeline tab raises the add-account sheet every time it appears.
- Docs said: "Loads on appear": one model method both call; "What the kit cannot check": the copy is yours, no
  per-screen lifecycle hook in 1.x.
- What it took: `AppNavigation.timelineTabDidAppear`, called by the view, by the `application` closure and by the
  `show-timeline` handler; unverified against the UI.
- Suggested fix: none beyond what the docs admit; an example with a tab's appearance would have saved a design step.
- Docs at this tag: yes.
Status: fixed in 1.1.0 (README "Loads on appear": an `.onAppear` that navigates).

I2-5. [README] [minor] The SwiftUI path names only `protocolClasses` for the network; `registerClass` is in UIKIT.md
- Needed: stub a client that hardcodes `URLSession.shared`, whose configuration cannot be changed.
- Docs said: README: a `URLProtocol` "set in the URLSessionConfiguration's protocolClasses". UIKIT.md:
  `URLProtocol.registerClass` answers `URLSession.shared`.
- What it took: finding it in the UIKit page; writing the 51-line protocol; one failed build because a
  `URLProtocol` subclass in a target with default MainActor isolation must be `nonisolated`.
- Suggested fix: name `registerClass` in the README's network bullet; show a short deny-by-default fixture
  protocol (with the `nonisolated` note) that records misses, since every networked adopter writes one.
- Docs at this tag: yes, in the other page.
Status: fixed in 1.1.0 (README "The network" names `URLProtocol.registerClass`, the `nonisolated` note and fail-closed misses; no sample protocol shipped).

I2-6. [README] [minor] What still runs in headless mode outside the replaced view is not listed
- Needed: to be sure nothing contacts a third party: `App.init`, the app delegate, Scene-level
  `.onChange(of: scenePhase)`, SDK start-up, sessions other than `URLSession.shared`, WebSocket tasks.
- Docs said: "Nothing in those views runs"; substitute dependencies in `App.init`.
- What it took: reading the app delegate and the scene-phase handler by hand and gating two SDKs; no way from the
  kit to show that nothing left the device.
- Suggested fix: a short checklist of what `.headless` does not remove, and that `registerClass` does not cover
  sessions with their own configuration.
- Docs at this tag: partly.
Status: fixed in 1.1.0 (README "What still runs").

I2-7. [CLI] [minor] The launch stderr log is hard to find and gone after `down` or a finished `test`
- Needed: to read my stub's miss lines after a test run.
- Docs said: "`tmp/headless-launch/stderr.log` in the device's data directory and is replaced on each launch".
- What it took: two wrong guesses (the app's data container, then a shut-down device where the file no longer
  exists), then `up` again and `find` while booted: `~/Library/Developer/CoreSimulator/Devices/<udid>/data/tmp/…`.
- Suggested fix: give the full host path and its lifetime; or have `down` and `test` copy it out, or a
  `headless log` command.
- Docs at this tag: the location yes, the lifetime no.
Status: fixed in 1.1.0 (`up` prints the log's host path; `down` and a failed `test` scenario copy it out; README says how long it lives).

I2-8. [scenario] [minor] No project-wide launch block: an app that cannot serve without fixtures repeats it everywhere
- Needed: the same `stage` for every scenario and for `up`.
- Docs said: deliberately "headless.json has no launch key"; `up --launch <file>`; or write a `HeadlessProject`.
- What it took: the block in both scenarios plus `HeadlessLaunch.json`; a bare `up` hits I2-2.
- Suggested fix: an optional default launch in `headless.json` that a scenario's block extends or replaces.
- Docs at this tag: yes (as a decision).
Status: fixed in 1.2.0 (`"launch"` in `headless.json`, which a bare `up` launches with; same as A4-7).

I2-9. [README] [minor] The kit linked through a shared package lands in every Debug target that links the package
- Needed: nothing; seen in the footprint control (widget extension: 3110 symbols, 24 module strings).
- Docs said: "Do not add them to a widget, extension or test target", about Xcode targets only.
- What it took: reading the control output. Release is clean.
- Suggested fix: one sentence in "Screens in a local Swift package".
- Docs at this tag: no.
Status: fixed in 1.1.0 (README "Screens in a local Swift package").

I2-10. [README] [nit] The pbxproj recipe shows only `upToNextMajorVersion`
- Needed: an exact pin in a hand-edited project file.
- Docs said: "write `exact:` … or Exact Version in Xcode"; the pbxproj block has no exact form.
- What it took: knowing `kind = exactVersion; version = "…";` from elsewhere.
- Suggested fix: add the two lines as an alternative. Docs at this tag: no.
Status: fixed in 1.1.0 (README: the `exactVersion` form).

I2-11. [README] [nit] `xcodebuild -resolvePackageDependencies -project <App>.xcodeproj` needs `-scheme` with `-derivedDataPath`
- Needed: to resolve into the derived data the `headless.json` build uses.
- Docs said: the command without either flag.
- What it took: one error (`The flag -scheme … is required when specifying -derivedDataPath`).
- Suggested fix: mention it beside the command. Docs at this tag: no.
Status: fixed in 1.1.0 (README: `-scheme` with `-derivedDataPath`).

I2-12. [API] [nit] No guidance for "the write reached disk" when the store is UserDefaults
- Needed: a wait before `relaunch` for `@AppStorage`-backed settings.
- Docs said: wait with a condition "that holds once its data is on disk"; a condition is a synchronous predicate.
- What it took: a condition whose predicate calls `CFPreferencesAppSynchronize` (a side effect in a predicate).
- Suggested fix: one line on UserDefaults. Docs at this tag: the rule yes, this case no.
Status: open, design.

What worked without friction: URL resolution of the private repository by Xcode's own SCM; the pbxproj recipe in
a project with file-system-synchronized groups; an app product with a space in its name; `goto` through
`narrowedTo:`; `--report`, `--coverage`, `--lint`, `--no-build`, `--app-moves off`; exit codes; the footprint
script on an app with four extensions.

### Countries (SwiftUI, second adoption), C2


**C2-1. [README] [minor] The pbxproj recipe shows only `upToNextMajorVersion`; an exact pin has to be guessed.**
- Needed: pin `1.0.1-rc.1` exactly without the Xcode GUI.
- Docs said: "To pin one release exactly … write `exact: "<version>"`, or Exact Version in Xcode"; the "Without the Xcode GUI" block has only `kind = upToNextMajorVersion; minimumVersion = 1.0.0;`.
- What it took: guessed `kind = exactVersion; version = "1.0.1-rc.1";` (quoted for the hyphen). Worked first time.
- Suggested fix: one line under the block with the exact form. Docs tried to cover pinning, not this file.
Status: fixed in 1.1.0 (README: the `exactVersion` form).

**C2-2. [README] [major] "Loads on appear" assumes the app has a model; an app whose loads, search text, path and `@Query` results are all view `@State` has to grow one first, and the docs do not say what that costs or how to treat `@Query`.**
- Needed: `countriesState`, `details`, `searchText`, `navigationPath` and the queried `countries` all lived in `@State`; loads went through `Binding<Loadable>.load` on that state.
- Docs said: "What `.headless` replaces" does state the rule (navigation `@State` and view-owned effects move to a model), and: "Give the work one home: a model method that both the view modifier and the adapter's handler call", with a `Library` model that already exists; for SwiftData only "apply `.headless` inside whatever provides it". Nothing on `@Query`, whose results exist only in a view.
- What it took: a new 129-line `@Observable` model, +21/-66 in two views, a shared `FetchDescriptor` so the view's `Query` and the adapter's `mainContext.fetch` cannot drift, and the app's view tests no longer compile (42 lines use the removed API). This was most of the adoption. I did not need to put `.headless` inside the view: `modelContainer.mainContext` was reachable from the composition root, which the docs' SwiftData advice does not mention as an option.
- Suggested fix: a short section "When the state is in the views" with this shape: move `@State` to an `@Observable` model, share the `FetchDescriptor` for `@Query`, read `modelContainer.mainContext` from the root; and say plainly that view tests built on the old initializers will need changing. Docs partly covered (where loads go: yes; this shape: no).
Status: fixed in 1.1.0 (README "When the state is in the views", `@Query` included); extended in 1.2.0 with focus as model intent, typed destinations, and the statement that nothing extracts view state, with replaced or with live views).

**C2-3. [API] [minor] The docs do not say whether a load that ends on the app's error screen should throw from the handler or only show in `state()`.**
- Needed: `open-country` whose details request fails. In the UI nothing "fails": the screen shows an error view with Retry.
- Docs said: both. "Keep the load's status in the model anyway (`isLoaded`, an error), so `state()` can report how it ended", and `actionFailed` "is the error's `LocalizedError.errorDescription` …, the text the app would show".
- What it took: a judgement call. I did both: the state says `status: failed, error: …` and the handler rethrows the stored error. The launch load can only use state, so one failure reads two ways in the same app (`04-backend-down` step 0 asserts on state, step 2 on `error`).
- Suggested fix: one rule in "Loads on appear": for example "a handler whose load ended in an error the screen shows rethrows it; a launch load reports through state and a wait condition". Not covered.
Status: fixed in 1.1.0 (docs/API.md "Errors": a handler rethrows, a launch load reports through state and a wait condition).

**C2-4. [README] [minor] A flag in the model is not the route: view structure decides too, and the docs' navigation advice stops at "move the flag to a model".**
- Needed: `detailsSheet` is already in `AppState`, but the sheet modifier is attached to the *loaded* details view, so `detailsSheet == true` with no country pushed, or over a failed load, shows no sheet.
- Docs said: "A selected tab, a navigation path or a sheet's flag kept in a view's `@State` must move to a model. The adapter derives the route from model state." The one-shot-trigger paragraph (which uses this very app's `countryCode`) was exact and saved me from deriving the route from it.
- What it took: reading where `.sheet` is attached and repeating that condition in `currentScreen()`. My first manual session showed the consequence (`sheetRequested: true` on `countries`).
- Suggested fix: add to "What the kit cannot check": a presentation flag counts only where the view that presents it is on screen; repeat the view's condition in `currentScreen()`. Not covered.
Status: fixed in 1.1.0 (README "A flag is not the route").

**C2-5. [kit-bug] [minor] `test --lint`: a `bestEffort` on a `steps` step is reported alone and hides every other finding, against SCENARIOS.md.**
- Needed: lint a file with nine mistakes.
- Docs said: "It reports every finding of a file in one pass … Only a file that does not decode (not JSON, an unknown key, a wrong type) is reported alone", and lists "the teardown-only rules" among the schema checks.
- What it took: with `"bestEffort": true` on `steps[6]` the output was the single line `steps: steps[6]: bestEffort is only allowed in teardown` under the file name (`lint-a.json`), not the scenario name, with the phase printed twice. Removing that key showed the other eight findings.
- Suggested fix: report teardown-only violations with the rest, or list them in the docs among the decode failures; drop the doubled `steps:` prefix. Docs covered it, and the behavior contradicts them.
Status: fixed in 1.1.0 (a teardown-only key on a step is linted with the file's other findings, without the doubled prefix).

**C2-6. [scenario] [nit] A step that expects an error prints the same `✓` line as a success, and an unexpected error hides the step's other failed expectations.**
- Needed: read a run and see which steps were refusals.
- Docs said: the line format (`<mark> <phase>[<index>] ["<name>"] <command>: <origin> → <route>`); "Every expectation is checked and every failure is reported".
- What it took: `✓ steps[1] "the details request fails" perform open-country: countries → country` passed with `actionFailed`; only the step's name tells. In `unexpected-error`, the same step with `equals /state/status loaded` reported the error alone, not the failed `equals`.
- Suggested fix: append the code on such lines (`… → country (actionFailed, expected)`), and list the other failed expectations under an unexpected error. Not covered.
Status: partly fixed in 1.1.0 (a step that expected its error prints `(<code>, as expected)`); open: an unexpected error still hides the step's other failed expectations.

**C2-7. [CLI] [minor] `exec perform search text=` is refused, so the command line cannot send an empty string; and `exec` has no way to leave `actions` out.**
- Needed: clear the search field in a manual session; read responses without 1 kB of actions.
- Docs said: "`perform <action> [k=v…]`", and the conversion to the declared kind; for output, "To leave `actions` out: `… | jq 'del(.actions)'`".
- What it took: `Error: expected name=value, got 'text='` (exit 1). A scenario's `"text": ""` works, so the manual session cannot do what the scenario does; I worked around it with `text=7`. For output I wrapped every call in `jq`, and my wrapper then swallowed that error message, which goes to stderr as plain text.
- Suggested fix: accept `k=` as the empty string for a string parameter; add `exec --no-actions` (or `--brief`). Output order: covered and good; empty values: not covered.
Status: fixed in 1.1.0 (`name=` sends the empty string; `exec --no-actions`).

**C2-8. [CLI] [nit] The launch block is repeated in every scenario and must be remembered on every manual `up`.**
- Needed: the same staged fixtures for most scenarios and for manual sessions.
- Docs said: "`headless.json` has no `launch` key. A launch block belongs to a scenario's installation, or to the file `up --launch` names" — deliberate, and `up --launch <scenario>` is a good answer for one session.
- What it took: four copies of `{"stage": {"Documents/fixtures": …}}`; a plain `up` gives an app with nothing staged, which looks like a broken backend unless the stub says otherwise (mine answers 503).
- Suggested fix: keep it as is but say in the README's network paragraph what the stub should do when nothing is staged, and give the 20-line `URLProtocol` the paragraph describes (I wrote 46 lines from the description). Docs covered the mechanism, not the sample.
Status: partly fixed in 1.1.0 (README: a request with no fixture should fail and be recorded); the project-wide launch block: fixed in 1.2.0 (`"launch"` in `headless.json`; a scenario opts out of the fixtures with `"stage": {}`).

**C2-9. [scenario] [nit] Lint's impossible-expectation message names start routes the action is not offered on.**
- Needed: understand `steps[4]: expect route 'country/flag' cannot hold: 'open-country' lands on country from countries, country, country/flag`.
- Docs said: after a failing step "the app may be on any route".
- What it took: `open-country` exists only on `countries`; the list is the candidate starts, not the routes that declare it.
- Suggested fix: name only the candidate starts whose catalog has the action. Docs covered the candidate-starts rule, not the message.
Status: open.

**C2-10. [scenario] [nit] No numeric comparison.**
- Needed: assert that the deep link over an open sheet really waited (`/execution/milliseconds` ≥ 1500) and that a count is above zero.
- Docs said: `equals`, `exists`, `absent`, `matches` (strings only).
- What it took: asserted the landing only. Suggested fix: `atLeast`/`atMost`. Not covered.
Status: open.

**C2-11. [API] [nit] The docs never say which module declares `HeadlessLaunch`.**
- Needed: `HeadlessLaunch.isRequested` in the function that builds the `URLSession`, a file with no SwiftUI wiring.
- Docs said: the product table gives `HeadlessKit` "Screen/action model, `HeadlessSession`, wire types"; the `HeadlessLaunch` section names no module.
- What it took: `import HeadlessKit`, unguarded; it compiled in Debug and Release. Suggested fix: name the module in the section's first line. Not covered.
Status: fixed in 1.1.0 (docs/API.md "HeadlessLaunch" names the module).

Not kit findings: `headless build` passes through xcodebuild's `error: the following command failed
with exit code 0 but produced no further output` on a build that succeeds (Xcode beta noise;
`test` hides it, as documented).

## Known limits of 1.0.0-rc.3 (review of aiarcheology#1017)

R-1. [scenario] [minor] A `problem` seen only by an `unless` read is not reported
- The runner's state read for `unless` is not a step response, so an undeclared action seen only there, on a step that is then skipped, fails nothing; the next step that reaches the screen fails on it.
- Status: open.
