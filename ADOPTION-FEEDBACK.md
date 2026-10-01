# Adoption feedback

Findings from adopting HeadlessKit in apps nobody here wrote, kept as the backlog for improving the
kit. One section per adoption, written by an agent that followed `README.md` as an outside adopter
would, without reading the sources first. Each finding says what the adopter needed, what the README
said, and what it took. Do not edit another adoption's section; add a "Status" line when a finding is
fixed, with the version.

Format per finding: `<id>. [<area>] [<severity>] <title>` — Needed / README said / What it took /
Suggested fix. Areas: README, API, CLI, scenario, kit-bug, sample-limit. Severity: blocker, major, minor, nit.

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
   Status: partly fixed in 1.0.0-rc.2 (`up` prints the device, the endpoint, the protocol version, the route count and the metadata); `exec wait route route=…` still repeats `route`: open.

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
- Status: partly fixed in 1.0.0-rc.2 (README "Install" gives Xcode's Add Package Dependencies steps); a command-line path (a pbxproj snippet or `headless init`) stays open.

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
- Status: fixed in 1.0.0-rc.2 (`up` prints the device, the endpoint, the protocol version, the route count and the metadata); A1-7's `exec wait route route=…` repetition is open.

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
- Status: open (a per-screen lifecycle hook is deferred past 1.0.0; README "What .headless replaces" documents the readiness and dependency pattern).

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

## Known limits of 1.0.0-rc.3 (review of aiarcheology#1017)

R-1. [scenario] [minor] A `problem` seen only by an `unless` read is not reported
- The runner's state read for `unless` is not a step response, so an undeclared action seen only there, on a step that is then skipped, fails nothing; the next step that reaches the screen fails on it.
- Status: open.
