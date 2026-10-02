# Moves: what an action declares can happen after it

Design note for HeadlessKit 1.0.0 (aiarcheology#1017). It replaces the scalar `navigatesTo`
and the map's per-action transitions of the release candidate before it. Below, "rc.2" is that
release candidate and "rc.3" is the build that became 1.0.0. [API.md](API.md) is the reference; this note
says why the model is shaped this way and what it rejected.

## The problem

In rc.2 an action names one `navigatesTo`, or none, and a `NavigationMap` may also list edges per
action. Three adoptions hit the same wall:

- **Food Truck B1.** `open-city` on `city` moves to another city. With a map the session removes the
  origin from what it accepts, so the declared edge `city → city` fails, after the handler already
  changed the city.
- **Backyard Birds B2.** `show.backyards` lands on `backyards` or on `backyard` (the tab keeps its
  path). The action's `navigatesTo` silently overrides the map's two edges. The adopter declared
  every edge twice and dropped `navigatesTo` where it disagreed.
- **SyncUps A3-4, A3-14, A3-16.** `next` stays except on the last speaker; `tick` stays until the
  meeting ends; `startMeeting` lands on the record screen or on one of two alerts. Each had to be
  split, left undeclared, or lose `goto`. Staying actions appear nowhere statically, so a lint and a
  coverage check had to parse Swift with regexes. Parameters cannot say `5…30` or "one of 16 themes".

The root cause is two places to declare a move, and a declaration that can name only one landing.

## The model

**An action declares an outcome set. A declaration lives in exactly one place: inline on the live
action when the app has no catalog, or in the catalog when it has one.**

```swift
public struct ActionOutcome: Hashable, Codable, Sendable {
	public let route: Route?          // nil: the app stays on the route the action ran on
	public let condition: String      // documentation only; "" when there is nothing to say
	public static let stays: ActionOutcome
	public static func stays(when condition: String) -> ActionOutcome
	public static func route(_ route: Route, when condition: String = "") -> ActionOutcome
	public static func route(_ route: some RawRepresentable<String>, when condition: String = "") -> ActionOutcome
}

public struct ActionSpec {             // what a client sees; one type, inline or catalog
	public init(_ name: String, summary: String, parameters: [ParameterSpec] = [],
				outcomes: [ActionOutcome] = [.stays])
	public let outcomes: [ActionOutcome]?   // nil only when decoded from a peer older than rc.3
	public var navigatesTo: Route? { get }   // projection, see "Compatibility"
	public let problem: String?              // set by the session on a live action that fails resolution
}

public struct HeadlessAction {
	/// Inline: the spec travels with the handler. Only valid when the map has no catalog.
	public init(_ name: String, summary: String, parameters: [ParameterSpec] = [],
				outcomes: [ActionOutcome] = [.stays], handler: @escaping Handler)
	/// Reference: the catalog entry (current route, name) is the spec. Only valid with a catalog.
	/// `narrowedTo` is a live refinement: a subset of the entry's outcomes that holds right now.
	public init(_ name: String, narrowedTo: [ActionOutcome]? = nil, handler: @escaping Handler)
}

public struct RouteDeclaration {
	public init(route: Route, summary: String, actions: [ActionSpec]? = nil, appMoves: [ActionOutcome] = [])
	// + the `some RawRepresentable<String>` overload, as in rc.2
	public var transitions: [TransitionDeclaration] { get }   // projection, never authored
}
```

An outcome's identity is its target: `route`, or the origin for `.stays`. The condition is prose
for people and the map's graph; no rule reads it.

`ActionOutcome`, not `Outcome`: an adopter's adapter imports HeadlessKit next to its own types, and
HeadlessScenario already has `HeadlessRouteLint.Outcome`.

### The smallest adopter writes nothing new

```swift
HeadlessAction("increment", summary: "Add one.") { … }                                   // stays
HeadlessAction("open-settings", summary: "Open Settings.", outcomes: [.route("settings")]) { … }
```

`outcomes` defaults to `[.stays]`, the rc.2 map's rule for an action without edges.

**Behavior change:** in rc.2 an app without a map did not check an action without `navigatesTo`;
in rc.3 it stays, and a move fails with `undeclaredTransition`. The failure names the action and
the fix (declare the outcome). Food Truck (no map) is the regression case for this.

### With a catalog

The catalog is the map's `actions` lists. SyncUps' record screen:

```swift
RouteDeclaration(route: SyncUpsRoute.record, summary: "A meeting in progress.", actions: [
	ActionSpec("next", summary: "Next speaker.",
			   outcomes: [.stays(when: "not the last speaker"), .route(SyncUpsRoute.endMeeting, when: "the last speaker")]),
	ActionSpec("tick", summary: "Advance the meeting clock.",
			   parameters: [ParameterSpec("seconds", .integer, minimum: 1, maximum: 3600)],
			   outcomes: [.stays, .route(SyncUpsRoute.detail, when: "the meeting ran out and was saved")]),
	ActionSpec("end", summary: "End meeting.", outcomes: [.route(SyncUpsRoute.endMeeting)])
])

// The screen: behavior and availability only.
HeadlessAction("next") { _ in model.nextButtonTapped(); return nil }
HeadlessAction("startMeeting", narrowedTo: authorized ? [.route(SyncUpsRoute.record)] : nil) { … }
```

Declaration arrays are ordinary Swift values, so a form's six field actions can be one array
reused by the add and edit routes, and a screen type can keep its entries next to its handlers
(`static let catalog: [ActionSpec]`) for the map to reference (`actions: RecordScreen.catalog`).
Where the array is written is the adopter's choice; the map is still the one place the session
reads.

## Exactly one place, enforced

The catalog is **map-wide**: either every `RouteDeclaration` has `actions` (possibly `[]`, "this
route offers no actions") or none has. A map that mixes the two is invalid. Per-route catalogs were
considered and rejected: "this map is the inventory" must be one yes-or-no fact, or a lint and a
coverage report silently skip the routes that opted out.

`actions: nil` (absent) and `actions: []` (explicitly empty) are different on the wire: absent is
omitted, empty is encoded as `[]`.

One resolution function turns a live action into the **effective spec** the session uses for the
response's `actions`, argument validation, `goto` and the landing check:

| Map | Live action | Effective spec |
|-|-|-|
| no catalog | inline | its inline spec |
| no catalog | reference | **invalidDeclaration**: "'next' on 'record' references the catalog, but the app declares none" |
| catalog | reference, entry found | the entry; with `narrowedTo`, the entry with outcomes replaced by the refinement, each keeping the entry's `when` for its target unless it gives its own |
| catalog | reference, no entry | **invalidDeclaration**: "'next' on 'record' has no catalog entry (catalog: end, tick)" |
| catalog | inline | **invalidDeclaration**: "'next' on 'record' declares its spec inline, but the app has a catalog: reference its entry" |
| catalog | reference, refinement not a non-empty subset of the entry's targets | **invalidDeclaration**: "narrows to 'syncUp', which the entry does not declare" |

`invalidDeclaration` is a new error code (codes are an open set within v1): the **adapter's
declaration** is wrong, as opposed to `undeclaredTransition` (the **app** went somewhere the
declaration does not allow). It fires on `perform` before any handler runs, so no effect is
applied and no `execution` is reported. For `goto`, see [goto](#goto).

The same code fires when the map itself is invalid (`NavigationMap.problems` is non-empty): every
`perform` and `goto` fails until the adapter is fixed; `state`, `help`, `map` and `wait` still work,
and `map` lists the problems. The map is a declaration for the whole connection (rc.2's protocol
rule), so the session reads `navigationMap` **once**, on first use, and derives everything from that
value: problems, resolution, app moves, and the route checks of `goto` and `wait route`. Problems:

- a route declared twice; a mixed catalog; an action name twice in one route's catalog;
- an empty outcome set; two outcomes with the same target (`.stays` and `.route(own route)` count
  as the same target in a catalog entry); an outcome or app move to a route the map does not declare;
  `.stays` among `appMoves`; a catalog entry without outcomes (a map file whose `outcomes` did not
  decode is refused, never read as "unknown");
- a parameter declared twice; `allowed` on a non-string, or empty; bounds on a string or boolean;
  a bound that is not finite; `minimum > maximum`; a non-integral bound on an integer.

An inline spec is checked the same way when it is resolved (its routes against the map when there
is one), and a wait condition's parameters when it is waited on. Adopters assert
`map.problems.isEmpty` in a unit test; the lint checks a map file's problems before anything else.

**An action that fails resolution is visible on every response, not only when performed.** The
response lists it with whatever spec it has plus a new optional field `problem` (the resolution
error's message): an inline spec keeps its own outcomes; an action with no spec of its own (a
reference without an entry or without a catalog) is sent as `{name, summary: "", parameters: [],
outcomes: []}`, every field rc.2's decoder requires. The scenario runner fails any step whose
response offers an action with a `problem`, so the first scenario that reaches a screen with an
undeclared action fails, whether or not it performs it; coverage lists such pairs (below). An
rc.2 client ignores `problem`. So `outcomes == nil` means only "sent by a peer older than rc.3".

The `map` result gains `problems` (strings): the map's own problems, then one line per live action
on the current screen that fails resolution. Its `undeclared` keeps the rc.2 shape `{action, to}`
(rc.2's dot renderer requires `to`): a live action's effective outcome to a route the map does not
declare.

## The session's acceptance rule

For `perform` (and `goto` through its action), in order, all **before** the handler is awaited:

1. Find the live action by name on the current screen (`unknownAction` if absent).
2. With the session's one copy of the map, refuse if it has problems, then resolve the effective
   spec (`invalidDeclaration` for either).
3. Validate the arguments against the effective spec's parameters (`invalidArgument`).
4. Snapshot the accepted landings from the effective outcomes:

```
origin   = the route the action runs on
D        = { o.route ?? origin  |  o in effective.outcomes }      -- the declared targets
explicit = origin ∈ D                                             -- .stays or .route(origin)
hop      = (map non-empty and appMoves == .oneHop) ? appMoves(D) : ∅
accepted = D ∪ hop, minus origin unless explicit
```

`appMoves(D)` is one hop: the targets of the app moves declared on the routes in D (rc.2's hop1,
kept: a transitive closure would accept a `close` that did nothing by a chain of the app's own moves
back to the origin). Then the handler runs, and a landing outside `accepted` fails with
`undeclaredTransition: 'tick' on 'meeting/record' landed on 'syncUps'; declared: stays, syncUp;
accepted after the app's own moves: none; if the app may do this, add .route("syncUps") to the
outcomes of 'tick' on 'meeting/record'`. The last clause names the exact declaration to add (the
landed route, the action and the route it ran on): it is the migration aid for the `.stays` default.
A landing on the origin says instead that the move did not happen (`the app is still on
'meeting/record'. Either the handler's navigation had no effect, or the handler returned before it
finished (await it, or settle). If staying is a real outcome, add .stays to the outcomes of 'tick'
on 'meeting/record'`): after 1.0.0 it no longer leads with `add .stays`, because an action that
declared only moves and stayed usually has a handler to fix, not a declaration. A
landing on a route a non-empty map does not declare asks first to `declare route 'X' in the map`,
since an outcome to it would be a map problem.

Every rule here works on **targets**, never on `ActionOutcome` equality: an outcome's target is its
`route`, or the origin for `.stays`. Duplicate detection, refinement inclusion and the singleton
test for `goto` all compare targets for a known origin; conditions never take part. (Swift's
synthesized `==` compares both fields and is not used for these rules.)

This reproduces rc.2 exactly where rc.2 was right: an rc.2 action edge set becomes the same
outcome set; a scalar `navigatesTo` is a singleton; "no edge" is `.stays`. It differs only where
the adoptions failed: the origin is accepted when declared (B1), one declaration replaces two (B2),
and stays-or-moves is one set (A3-4).

A refinement narrows the set for this one call and never widens it (resolution rejects a widening).
It is read when the screen's actions are, before the handler, and travels in the snapshot.

## goto

`goto <route>`, in order:

1. A route the map does not declare: `invalidArgument` (rc.2, unchanged).
2. A map with problems: `invalidDeclaration`.
3. Already there: nothing runs, `ok` (rc.2, unchanged).
4. Resolve every live action. Any that fails: `invalidDeclaration` naming it. `goto` never acts on
   an incomplete picture: the failed action might also lead there.
5. The candidates are the actions whose **effective** outcomes have the single target `route` and
   whose parameters are all optional. Exactly one: perform it under the rule above.
6. Otherwise `unreachable`: several candidates ("use perform"), one that needs arguments ("'x' needs
   arguments; use perform", as in rc.2), or none. When an offered action's
   set contains the route among others, the message says so: "'startMeeting' may lead there but
   can also land on syncUp/speechDenied, syncUp/speechRestricted; use perform".

So `startMeeting` keeps its three-outcome declaration, and `goto meeting/record` works whenever the
screen narrows it to the record screen.

The `map` result marks a route's projected transition `open` when `goto` would take it now (rule
5: the offered action's effective set is exactly that singleton, it has no required parameter, and
it is the only such action; and the target is not the current route, where `goto` runs nothing),
and `available` when the offered action can land there but `goto` would not take it. In 1.0.0,
`open` did not look at parameters, at a second candidate, or at whether the target was the
current route.

## Parameters

```swift
ParameterSpec(_ name: String, _ kind: Kind, required: Bool = true, summary: String = "",
			  allowed: [String]? = nil, minimum: Double? = nil, maximum: Double? = nil)
```

`allowed` applies to `string`; `minimum`/`maximum` (inclusive, either or both) to `integer` and
`number`. On the wire: `"allowed": [...]`, `"minimum": n`, `"maximum": n`, omitted when absent.
After the type check the runtime rejects `'theme' must be one of: bubblegum, buttercup, …; got
'pink'` and `'minutes' must be 5 to 30, got 31` with `invalidArgument`. A model-dependent address (an
order id, an index into today's list) is resolved in the handler, which throws `invalidArgument`
for one that names nothing. The app's own rules, cross-parameter ones included, stay in the app
and reach the client as `actionFailed` ([API.md](API.md#errors)).

One validator, in two parts that both the session and the lint call (`package`):
- **per value**: `ParameterSpec`'s check of one present value (type, then `allowed`, then bounds);
- **per argument set**: unknown names, missing required names, then the per-value check of each
  present value. `Arguments.validated` is this function.

The lint passes a scenario's argument **names** as given (keys are never substituted) and only its
**literal values**: a value containing `${` counts as present, so a required `${value}` is never
reported missing, and its value is not checked.

## Semantic lint

`headless test --lint` (and the pre-run check of `test`) adds these checks when the map file has a
catalog; with a map without one it says `Action checks skipped: the map has no catalog.`, and with
no map at all `Route and action checks skipped: no navigation map is configured (headless.json
"map").` A map file with problems is refused first.

**Contract: a step fails the lint only when sending it can never succeed.** Two kinds of check:

*Catalog-wide*, on every `perform` step (steps and teardown, `unless` and `bestEffort` included,
like rc.2's route checks: a name that exists nowhere is a typo whether or not the step runs), except
a step that expects an `error` (a scenario may test `unknownAction` on purpose):
- **unknown action**: no route's catalog has the name. A name containing `${` is not checked.
- **unknown argument / missing required argument / out-of-range literal**: no entry of that name, on
  any route, accepts the argument set; the shared validator decides (see [Parameters](#parameters)).

*Start-dependent*, which narrow the same checks to the routes the step can start on, and add
**impossible expectation**, with accepted sets computed with `oneHop` (the wider mode, so
`test --app-moves off` stays covered):
- a `perform` whose `expect route Y` is outside every candidate's accepted set for its entry,
  counting only the entries that accept the step's arguments (after 1.0.0);
- a `goto X` where X is neither a candidate start nor a target of any entry on a candidate start
  that has no required parameter (after 1.0.0: `goto` runs its action with no arguments), or
  whose `expect route Y` is outside {X} ∪ one hop (or C, when X is a candidate start);
- a `wait route X` whose `expect route Y` is not X;
- a step with no command (a `state` read) whose `expect route Y` is outside C.

The candidate starts are a set C per installation, in file order, closed under the app's own moves
(`appMoves`, transitively: between two requests the app may move on its own any number of times):

- the start of a scenario, after `relaunch`, after `openURL` (the app acts on the link after the
  step has answered, so not even that step's `expect route` says where it ends up, and its
  `expect route` is not judged either), the teardown, and after any step that expects an
  `error`, has `unless`, is `bestEffort` or fails the lint: every route (start-dependent checks then
  reduce to the catalog-wide ones; a failing step cannot pass, so its impossible expectation must
  not report every later step again);
- after a step with an `expect route X`: {X}; else after `goto X`: X's accepted set as `goto`'s
  action would have it ({X} ∪ one hop); else after `wait route X`: {X}; else after a `perform`: the
  union of the accepted sets of its entry over C; else C;
- then closed under app moves.

Start-dependent checks run only on steps in `steps` with no `unless`, no `bestEffort` and no
`error` expectation. An app with no app moves (SyncUps' record screen has one) gets precise checks;
an app whose every route can raise a prompt on its own (ML Browser) mostly gets the catalog-wide
ones, which is what soundness costs.

Dynamic cases (substituted values, live refinements, the app's own timing) remain runtime checks.

## Adapter action coverage

`headless test --coverage` needs a map file with a catalog. After the run it prints, from the
catalog and the steps' reports:

- **declared**: every `(route, action)` in the catalog;
- **executed**: pairs with `execution` (a handler ran: `execution.origin`, `execution.action`;
  `goto` included, through the action it took);
- **rejected**: `perform` steps whose response arrived with a refusal code (`unknownAction`,
  `invalidArgument`, `invalidDeclaration`) and no `execution`, at the response's route, which is
  where the refusal happened; a step with no response (transport failure) is "unanswered", never
  rejected;
- **skipped**: steps whose `unless` held, at the route the `unless` read (`?` when the report
  names none: still counted); the action name is substituted best-effort and printed as written
  when a variable is missing;
- `rejected only` and `skipped only` list **declared** pairs: they are gaps in the catalog's
  coverage. A pair refused or skipped where the catalog does not declare it is listed once on
  **attempted but not declared there**, with what happened to it;
- **offered but undeclared**: any response that listed an action with a `problem`;
- **executed but not declared**: an `execution` pair the map file's catalog lacks. The session
  refuses unreferenced actions, so this means the map file is stale: "regenerate it with
  `exec --format declaration map`".

```
Adapter action coverage: 40 of 42 declared pairs executed.
  never executed: syncUp/speechRestricted cancel, meeting/past back
  rejected only: meeting/past edit (invalidArgument)
  attempted but not declared there: meeting/past frob (unknownAction), syncUp cancel (skipped)
```

Two more lines are not about pairs: `expected errors refused before a handler ran` lists the
steps that passed on an error the session's own check produced, by check (`StepReport.rejectedBy`),
and `app moves never observed` lists the map's app moves no run showed
([SCENARIOS.md](SCENARIOS.md#--coverage)).

`StepReport` gains two optional fields, `action` (a `perform`'s action name) and `errorCode` (the
response's error code), so coverage needs no stored response. It is adapter action coverage: it
says which declared actions the scenarios drove, not which UI controls exist.

## Compatibility (protocol v1, no bump)

| Payload | New peer reading old (rc.2) | Old peer reading new |
|-|-|-|
| `ActionSpec` | `outcomes` = `[.route(navigatesTo)]` when present, else `nil` (unknown, never invented as `.stays`); decoded defensively, like `execution` | `navigatesTo` is sent only for an honest singleton `[.route(x)]`; `outcomes` is ignored, so an old client sees no destination for a multi-outcome action |
| `ParameterSpec` | no constraints | `allowed`/`minimum`/`maximum` ignored |
| `RouteDeclaration` (map result, map file) | app moves = its action-less `transitions`; its action edges are kept verbatim as a legacy projection (so `--format declaration` and `--format dot` round-trip an old app's map, and a host's route checks accept the file); no catalog, so no action lint. A session refuses `perform` and `goto` on a map with legacy edges (`invalidDeclaration`: "route 'home' carries action edges from an rc.2 map file; declare them as outcomes"); `NavigationMap.problems` does not list it | `transitions` is always sent (rc.2's decoder requires it, and `condition` on each); `actions` is ignored, so its entries omit `navigatesTo` (a response's actions keep it); the strict decoder ignores one that is present |
| `ActionSpec.problem` | absent → `nil` | ignored; a missing reference still carries `summary` and `parameters`, which rc.2's decoder requires |
| error code | — | `invalidDeclaration` decodes (open set) |
| `map` result `problems` | absent | ignored; `undeclared` keeps `{action, to}` |
| `StepReport.action`, `.errorCode` | absent → `nil` | ignored |

In the new format `transitions` is derived: app moves (authoritative, from `appMoves`) plus one
edge per catalog route outcome. On decoding a map with a catalog, its action edges are recomputed
from the catalog and the file's are ignored. No authored API produces a legacy edge.

The price of no-catalog mode: the map holds no action edges, so the `map` result and the dot graph
show routes and app moves only. The live screen's actions, with their effective outcomes, are in
every response.

Old clients cannot see alternatives or constraints; the session still enforces them.

## More than one position

A route is one name, and an app with a tab bar, a stack per tab and a sheet has several positions
at once. The model above is unchanged by that; this is how to fit such an app into it (the
README's "More than one position" has the adapter code).

- **The route is the position the user is looking at**: the top of the selected tab's stack, or
  the sheet over it. The other positions are reported in `context()`, not as routes: the
  acceptance rule compares one landing with one outcome set, and stays that simple.
- **A pop or a dismissal lands on what is underneath**, which the catalog cannot know. The entry
  declares every route `back` can uncover; the live action narrows it with `narrowedTo:` to the
  one underneath now, and the session holds the landing to that.
- **No wildcard outcome.** An outcome meaning "whatever is underneath" was refused: its accepted
  set is every route, so the landing check would pass for any screen, a wrong one included, and
  the lint and the map's graph would have an edge to everywhere. The price is the enumeration
  in the catalog.
- **Identical destinations share a route across tabs**, with one catalog entry; a route per tab
  only where the screens differ. That keeps a 29-destination app from declaring 29 routes per
  tab.
- **A split view is a container screen**: one route, both panes in `state()`, and actions named
  for the pane they act in. Two routes at once would need two landings per action.
- **Route equality cannot prove a pop** between two screens with the same route. A scenario
  asserts the depth or the identity too, from `state()` or `context()`.

Nothing here is enforced by the kit, and it saves no adapter lines: it settles the design
question an adopter with tabs meets first.

## Known limits

Accepted when the design was reviewed; adopters should know them.

- **No catalog, no action edges in the map.** Without a catalog the `map` result and the dot graph
  show routes and the app's own moves only. The live screen's actions, with their outcomes, are in
  every response.
- **A `problem` seen only by an `unless` read is not reported.** The runner reads the state to
  decide an `unless`; that read is not a step response, so an undeclared action seen only there,
  on a step that is then skipped, fails nothing. The next step or scenario that reaches the screen
  fails on it.
- **Prompt-heavy apps get mostly catalog-wide lint.** When most routes declare app moves (a paywall
  or consent prompt can appear over any screen), the candidate starts grow to most routes, and the
  start-dependent checks rarely fire. Unknown actions, misspelled arguments and out-of-range
  literals are still caught.
- **A stale catalog's extra entries read as "never executed".** An entry the app no longer offers
  looks like a coverage gap; regenerate the map file after changing the adapter. The other
  direction (executed but not declared) is diagnosed.
- **No map: an action that declares nothing must stay.** A change from rc.2, which did not check
  such an action; the failure names the outcome to add.
- **`goto` still accepts one hop of the app's own moves** after the action it takes, as in rc.2.

## Rejected alternatives

From the gpt-6.1-sol review (aiarcheology#1004).

**(a) Outcome sets on live actions only, no catalog.** The smallest change for the session:
`navigatesTo` becomes a set on `HeadlessAction`. But the declaration then exists only while a
screen is live, so a lint, a coverage report or a map file cannot see staying actions or
parameters without a second declaration mechanism, which brings back two places. Kept as the
**no-catalog mode** of (b): an app that never wants the inventory pays nothing for it.

**(c) Keep the scalar `navigatesTo`, let the map win when both exist.** The smallest patch. It
fixes B2's precedence and could allow an explicit self-edge, but it keeps two declarations that can
disagree, still cannot say "stays or moves" without a new edge kind, and declares neither staying
actions nor parameters, so lint and coverage stay out of reach.

**(b) chosen:** the map is the catalog, the catalog is optional, and a spec lives in exactly one
place: visible on every response, enforced on `perform` and `goto`.

## Migrating from rc.2

| rc.2 | rc.3 |
|-|-|
| `HeadlessAction(..., navigatesTo: x)` | `HeadlessAction(..., outcomes: [.route(x)])`, or a catalog entry |
| an action with map edges and no `navigatesTo` | the edges' targets as its outcome set |
| `TransitionDeclaration(action: nil, to: x, condition: c)` | `appMoves: [.route(x, when: c)]` |
| `RouteDeclaration(..., transitions:)` | `RouteDeclaration(..., actions:, appMoves:)` |
| `ActionSpec(name:summary:parameters:navigatesTo:)` | `ActionSpec(_:summary:parameters:outcomes:)` |
| `action.spec` | `action.name`; the effective spec is what the session's responses list (resolution is `package`, not public API) |
| a hand-written check of what the UI cannot send | `ParameterSpec(..., allowed:)`, `minimum:`, `maximum:`; a rule of the app's stays in the app |
