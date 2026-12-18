# Scenario reference

A scenario is a JSON file of steps a user takes in one or more installations of the app, with
what must hold after each. `headless test` runs every `*.json` in the scenarios directory
(`HeadlessScenarios/` by default), sorted by name; `ScenarioRunner` runs one from Swift.
The examples come from `Examples/CounterApp/HeadlessScenarios/counter.json`. `docs/API.md` covers
the adapter the steps drive.

Reading is strict: an unknown key anywhere is an error, so a misspelt `expect` fails the file
instead of asserting nothing.

## The file

```json
{
	"schemaVersion": 1,
	"name": "counter",
	"installations": { "a": {} },
	"steps": [
		{ "on": "a", "perform": { "action": "increment" },
			"expect": [ { "route": "counter" }, { "equals": { "pointer": "/state/count", "value": 1 } } ] }
	],
	"teardown": []
}
```

| Key | Required | Meaning |
|-|-|-|
| `schemaVersion` | yes | `1`, the only version this build reads. |
| `name` | yes | The scenario's name in the output and the report. |
| `installations` | yes | At least one installation, by name. Each is an independent copy of the app with its own data and its own device. |
| `steps` | yes | The steps, in order. The run stops at the first failing step. |
| `teardown` | no | Steps that run after `steps` whatever happened in them, to clean up what a run created outside the installations, such as server-side data. They continue past their own failures. |

## Installations and launch

```json
"installations": {
	"a": {},
	"b": { "launch": {
		"arguments": ["-seed", "demo"],
		"environment": { "API_BASE_URL": "http://localhost:8080" },
		"stage": { "Documents/data.json": "Fixtures/data.json", "Documents/fixtures": "Fixtures/countries" } } }
}
```

An installation has one optional key, `launch`, which the scenario format does not interpret: the
project's launcher does (`HeadlessProject.prepareLaunch`). Installation names are 1 to 40
lowercase letters, digits or `-`, starting with a letter or digit, since each names a device:
`<devicePrefix><name>`.

For a `headless.json` project, `launch` accepts six optional keys.

- `resources` sets up Photos, simulated location, appearance and the app locale. See
  [Simulator resources](AUTOMATION.md#simulator-resources) for the JSON and when each applies.
- `requires` lists capability names the adapter must report as true at launch. A missing
  capability fails setup before any scenario step runs. An empty array clears inherited requirements.

- `arguments`: an array of strings, passed to the app after the arguments that ask for headless
  mode. `-interface` and `-headlessAppMoves` are refused: the tool sets them. So is an argument
  with a NUL character (`\u0000`), which would end it where the app receives it.
- `environment`: an object mapping a variable's name to its string value. The variables are added
  to the app's environment on every launch, relaunches included, and reach only the app: the tool
  hands them to that one `simctl launch` as `SIMCTL_CHILD_<name>`. A name must be non-empty and
  contain no `=`; a value must be a string; neither may contain a NUL character (`\u0000`). A
  launch block that breaks one of these rules is refused before any simulator is touched.
- `privacy`: an array of privacy services to grant the app before it launches, so a headless
  launch meets no system permission prompt: `"privacy": ["location"]`. Each is granted with
  `xcrun simctl privacy <device> grant <service> <bundle identifier>`, in the order written,
  after the install and before anything is staged or launched, on every launch, relaunches
  included. The names are `simctl`'s own (`xcrun simctl privacy` lists them: `location`,
  `location-always`, `photos`, `photos-add`, `contacts`, `calendar`, `microphone`, …), and the
  tool keeps no list of them: a name `simctl` does not know fails the launch with `simctl`'s
  error, which on the iOS 27.0 runtime reads "Failed to create TCC authorization record", not
  "unknown service"; the tool's message names the service it was granting. Only the shape is checked when the block is read: a non-empty string that does not
  start with `-`. A grant answers the prompt; it does not test it, and it does not supply the
  usage-description key the app needs to ask at all. Notifications are not a `simctl privacy`
  service.
- `stage`: an object mapping a destination in the app's data container to a source, a file or a
  directory, copied before the app launches. The source is relative to the directory of
  `headless.json`, must exist, and must stay inside that directory once symlinks are resolved.
  That is checked when the launch block is read, and each source is checked again just before
  its copy: the path that was read must still be a file or a directory as it was, must not
  itself have become a symlink, must be reached through no symlink, and must still be inside
  the `headless.json` directory; otherwise the launch is refused and that entry is not copied.
  The second check narrows the window; it is not a guarantee against a writer that changes
  the source while the copy itself runs.
  The destination is relative to the app's data container (`Documents/…`, `Library/…`), with no
  `.` or `..` components; the directory it goes into must stay inside the container once symlinks
  are resolved. Intermediate directories are created. Entries are copied in destination order,
  after an app still running on the device is terminated.
  - **A file** replaces an existing file, or a symlink, which is never followed. Onto an existing
    directory it is refused.
  - **A directory** replaces the destination whole. Whatever is there (a directory with
    everything in it, a file, a link) is removed, then the directory is copied with everything
    in it, hidden files included. Nothing is merged, and an empty source leaves an empty
    directory. A symlink anywhere inside the source is refused, when the block is read and again
    just before it is copied: the copy would carry the link, not what it points to.

Staging happens before **every** launch, `relaunch` included, so a staged path is overwritten each
time. Never stage a path the scenario expects the app to keep across a `relaunch`: the copy would
replace what the app wrote. With a staged directory that is the whole directory.

`headless up --launch <file>` launches with the same block outside a scenario: the file is a
scenario, whose installation `--state` names gives the block, or a JSON object that is the block
itself. `headless test --launch <file>` runs the scenarios on another block; see
[A block for one run](#a-block-for-one-run-test---launch).

### The project-wide block

`headless.json` may hold a `launch` of its own, the same shape, for what every launch shares:

```json
{ "app": "…", "launch": { "arguments": ["-backend", "fixture"],
                           "stage": { "Documents/fixtures": "Fixtures/countries" } } }
```

Every launch starts from it: `up`, `up --launch`, each installation of each scenario, and every
`relaunch`. An installation's own `launch` is laid over it field by field:

- a field the installation leaves out (`arguments`, `environment`, `privacy`, `stage`) is the
  project's;
- a field it has replaces the project's **whole**, `[]` and `{}` included.

So an installation with no `launch` runs on the project's block, and one that must not get the
fixtures writes `"launch": { "stage": {} }` and keeps the project's arguments and environment.
Nothing is merged inside a field: `"environment": { "MODE": "live" }` is the whole environment,
not one more variable, and a scenario that adds one staged file restates the project's entries.
An empty `stage` stops the copying; it does not erase files an earlier launch staged on a device
that kept its data (a scenario's first launch erases the device, `up` does not).

The project's block is checked when `headless.json` is read, so a missing fixture or a reserved
argument fails `test` and `up` before anything is built or launched.

A device the tool creates takes the Mac's language and region. Pin both here, so a formatted
price or date reads the same on every machine:
`"arguments": ["-AppleLocale", "en_US", "-AppleLanguages", "(en)"]`. The parentheses are part of
the second value, which is a list. An installation that states its own `arguments` restates
them.

### A block for one run: `test --launch`

`headless test --launch <file>` runs the scenarios with one more launch block, to try another
mode without editing `headless.json`:

```json
{ "arguments": ["-backend", "fixture", "-headlessViews", "live"] }
```

The file, relative to the working directory, is a JSON object that is the block itself, with
the same four keys. A scenario file is refused: `up` launches one installation and can take
that installation's block, but a run launches every installation of every scenario.

The three blocks are laid one over the other, **project < `--launch` < scenario**, each by the
rule above:

| Field in | The launch uses |
|-|-|
| the project's block only | the project's |
| the file, not the installation | the file's, whole, in place of the project's |
| the installation's own block | the installation's, whole, whatever the file and the project say |

The file is nearer the project than the scenario on purpose. It stands for "the project's block,
for this run", so an installation that pins what its scenario depends on (its own `arguments`,
or `"stage": {}` to get no fixtures) still gets it. `test` says so under the scenario's name,
once per installation:
`note: installation 'a' states its own arguments; --launch's are not used there`. Because a
present field replaces the whole, the file restates the project's arguments it wants to keep.

The file is read and checked before anything is built: an unknown key, a missing `stage` source
or a reserved argument is a usage error (exit 64) that names the file. `--launch` cannot be
combined with `--lint`, which launches nothing.

## Steps

A step does at most one command (`goto`, `perform`, `wait`, `relaunch` or `openURL`), then checks its
`expect` list against the response, then takes its `capture`s. A step with no command reads the
current screen (a `state` command) and checks that.

| Key | Meaning |
|-|-|
| `name` | Optional; shown in the output and in failures. |
| `on` | The installation. It may be omitted when the scenario has exactly one installation. |
| `goto` | A route. |
| `perform` | An object: `action`, the action's name; `arguments`, an object of argument values (optional). |
| `wait` | An object: `condition`, the condition's name; `arguments`, an object (optional); `timeout`, in seconds (optional). |
| `relaunch` | `true`: quit the installation's app and launch it again with its data. |
| `openURL` | A URL to open in the running app, as a deep link arrives. |
| `expect` | Expectations the response must meet; see below. |
| `capture` | Variable name to JSON pointer: values to keep for later steps. |
| `bestEffort` | Teardown only: a failure is a warning, not a failed run. |
| `unless` | Teardown `perform` only: skip the step when every expectation holds. |

### name and on

```json
{ "name": "the count lives in memory", "on": "a", "relaunch": true }
```

With more than one installation, every step needs `on`.

### goto

```json
{ "on": "a", "goto": "settings", "expect": [ { "route": "settings" } ] }
```

Takes the one action the current screen offers whose outcomes lead only to the route; see
[goto](API.md#goto) in `docs/API.md`. The output names the action it took:
`goto settings via open-settings`.

### perform

```json
{ "on": "a", "perform": { "action": "set-step", "arguments": { "value": 3 } } }
```

Arguments are JSON values of the declared types: `3` for an integer parameter, never `"3"`.

### wait

```json
{ "on": "a", "wait": { "condition": "route", "arguments": { "route": "settings" }, "timeout": 10 } }
```

Waits until a condition the app defines holds, or the built-in `route`. `timeout` is in seconds,
at most 600; without it the app's default applies (30 s). The tool itself waits for the answer
no longer than the step timeout (660 s by default), so with a shorter `stepTimeout` keep every
`wait` below it; see [The run](#the-run).

### relaunch

```json
{ "on": "a", "relaunch": true, "expect": [ { "equals": { "pointer": "/state/count", "value": 0 } } ] }
```

The app is terminated and launched again, without reinstalling, with its data. Its response is
the screen after the launch. See [The run](#the-run) for what the termination does not do.

### openURL

```json
{ "on": "a", "openURL": "counter://settings?step=${count}" },
{ "on": "a", "wait": { "condition": "route", "arguments": { "route": "settings" } },
  "expect": [ { "equals": { "pointer": "/state/step", "value": 2 } } ] }
```

Hands the URL to the installation's device (`simctl openurl`), which opens it in the app that
claims its scheme. The app receives it where it receives any link: SwiftUI's `onOpenURL`, or the
scene delegate's `scene(_:openURLContexts:)`. The adapter needs no action for it, so the scenario
tests the app's real link handling, not a copy of it. `${…}` is substituted, as in any string.

- **Follow it with a `wait`.** The step returns once the link is handed over, and answers with
  the screen as it is then, which is usually the screen before the app acted. Its own `expect`
  is checked against that response; expect the landing on the `wait` after it.
- **A running app only.** The step first reads the app's state, and fails without opening
  anything when the app does not answer. A link that starts the app (a cold start) is not
  supported: `openurl` on a stopped app launches it without the headless arguments, so nothing
  would be serving. Launch first, then open. The check and the delivery are two steps, and a
  cold start cannot be excluded between them: an app that exits just after it answered is
  started by the link. The read after the link goes to the process that answered before, so the
  step then fails ("stopped answering after the link was handed over") and the run ends by
  terminating the installation; `headless open` asks again on the connection it kept, and
  terminates the app when that fails.
- **Custom schemes.** `myapp://…` needs only the scheme in the app's `CFBundleURLTypes`. A
  universal link (`https://…`) depends on the domain association and is not promised to reach
  the app.
- **The "Open in “App”?" alert.** The Simulator holds a custom-scheme link behind that alert
  until someone taps Open (seen on the iOS 27.0 runtime), and a scenario's first launch erases
  the device, so the approval cannot be given beforehand by hand. The tool records it itself
  before each link, as a tap on Open would: `simctl spawn <device> defaults write
  com.apple.launchservices.schemeapproval "com.apple.CoreSimulator.CoreSimulatorBridge--><scheme>"
  <bundle identifier>`, on the installation's own device and for the project's app. The key
  holds the scheme as the link spells it (`Example.App://…` is asked for under `Example.App`),
  and its lowercased spelling too when that differs. This is a
  Simulator preference written on the tool's own device, never on the host or on another
  device, and not a documented interface; it was verified on the iOS 27.0 runtime only. On a
  runtime that stops reading it the
  alert shows again, the link is not delivered, and the `wait` after the step times out. An
  `http` or `https` link asks for no approval and none is written.
- **In a SwiftUI app, attach `onOpenURL` after `.headless`**, or on a view that `.headless` does
  not replace. A modifier inside the replaced view goes with it, and the link reaches nothing.
- The URL must have a scheme and is opened as written: one that would need its characters
  encoded first is refused, when the file is checked for a literal and when the step runs for
  one with `${…}`.
- **What is printed.** A link carries tokens, so the output, a failure and `--report` name it
  as the scenario writes it, `${…}` unresolved, with every query value and the fragment replaced
  by `…`: `openURL shell://reset/${env:TOKEN}?user=…`. What a placeholder filled in is therefore
  never printed, in the path and the host either. A literal token outside the query is printed
  as written: put it in a variable. The launcher's and `simctl`'s own error text is quoted with
  the link in that same form, whether the text spells it as written or percent-decoded, and with
  any hidden part it quotes alone replaced by `…` (parts under four characters cannot be told
  from the rest of a message and are left). `headless open` has no placeholders: it names the
  link as typed, less its query values and fragment.

A launcher of your own delivers the link in `InstallationLauncher.openURL(_:installation:)`; the
default implementation fails the step as unsupported. A launcher that wraps another forwards it.

### expect

```json
{ "on": "a", "perform": { "action": "increment" },
	"expect": [ { "route": "counter" }, { "equals": { "pointer": "/state/count", "value": 3 } } ] }
```

Every expectation is checked and every failure is reported, not just the first. A response with an
error fails the step unless the step expects an `error`. A response that offers an action with a
`problem` fails the step whatever it expects; see [The run](#the-run).

### capture

```json
{ "on": "a", "perform": { "action": "set-step", "arguments": { "value": 3 } },
	"expect": [ { "equals": { "pointer": "/state/step", "value": 3 } } ],
	"capture": { "step": "/state/step" } }
```

A capture is taken only when the step's expectations hold, so `${step}` is usable from the next
step on. A pointer that finds nothing fails the step. Variables are shared by every installation
in the run.

### bestEffort

```json
"teardown": [ { "on": "a", "perform": { "action": "sign-out" }, "bestEffort": true } ]
```

For cleanup that must be tried from wherever a failed run stopped, where it may have nothing to do
after a successful one. The failure is printed as a warning (`⚠︎`) and does not fail the run. Only
teardown steps may be best effort. If a best-effort `relaunch` fails, later steps on that
installation still count. A required cleanup that cannot run fails the scenario.

### unless

```json
"teardown": [ { "on": "a", "perform": { "action": "delete-account" },
	"unless": [ { "absent": "/context/account" } ] } ]
```

Before the step, the runner reads the installation's state; when every expectation in `unless`
holds, the step is skipped and printed with `–`. On any doubt (a failed read, an unresolved
`${…}`, a route the app does not declare) the step runs as written. Only a teardown `perform` may
have `unless`, with at least one expectation, no `error` expectation, no `${…}` in a pointer, and
no `capture`. Prefer predicates that fail safe on a typo, such as `equals` or `notRoute`.

## Expectations

Each expectation has exactly one key.

| Key | Holds when |
|-|-|
| `route` | The app is on this route. |
| `notRoute` | The app is on any route but this one. |
| `equals` | The value at `pointer` equals `value`, as JSON. |
| `exists` | Something is at the pointer. |
| `absent` | Nothing is at the pointer. |
| `matches` | The value at `pointer` is a string matching the regular expression `regex`. |
| `error` | The command failed with this error code. |

```json
{ "route": "counter" }
{ "notRoute": "settings" }
{ "equals": { "pointer": "/state/step", "value": 3 } }
{ "exists": "/execution" }
{ "absent": "/error" }
{ "matches": { "pointer": "/state/error", "regex": "^Could not save" } }
{ "error": "actionFailed" }
```

`route` and `notRoute` are checked against the app's declared routes, so a misspelt route fails
instead of holding. A number is a number whatever its spelling: `3` equals `3.0`.

**An expected error must reach app code.** `error` holds for any refusal with that code, the
kit's included. A value outside a declared `allowed`, `minLength` or bound is refused before the
handler runs, and an adapter's own `invalidArgument` is the adapter's: neither is evidence about
the app ([API.md](API.md#errors)). Expect a refusal the app made, and that a handler ran:

```json
{ "on": "a", "perform": { "action": "save" },
	"expect": [ { "error": "actionFailed" }, { "exists": "/execution" },
		{ "equals": { "pointer": "/state/error", "value": "A title is required." } } ] }
```

`/execution` is absent when the command was refused before its handler; `--coverage` lists a
pair that only ever ended so as `rejected only`. Match text only where `state()` reads it from
the app's model or a live control (`/state/error`), never a message the adapter wrote.

## Pointers

A pointer is a JSON Pointer (RFC 6901) into the step's response document, the response exactly as
it travels: `/id`, `/ok`, `/route`, `/state`, `/actions`, `/context`, `/result`, `/error` and
`/execution` (`/execution/origin`, `/error/code`, `/state/count`, `/actions/0/name`). The empty
pointer is the whole document. Array indices are canonical: `/actions/01` addresses nothing.
`docs/API.md` describes each field.

## Variables

Any string in a command (the `goto` route, the `perform` action and argument values, the `wait`
condition and argument values, the `openURL` link) or in an expectation's `route`, `notRoute`, `equals` value or
`matches` pattern may use (an `error` code is compared as written):

- `$${` writes a literal `${`. For example, `$${customer}` sends the text `${customer}`
  without reading a capture. The recorder escapes included strings automatically.
- `${name}`: a variable an earlier step captured. A string that is exactly `${name}` takes the
  captured JSON value with its type, so `"value": "${step}"` compares as the number 3; inside a
  longer string it is inserted as text.
- `${env:NAME}`: the runner's environment variable `NAME`. Credentials belong here, never in a
  scenario file.

For environment references in argument data, links, `equals` values and `matches` patterns,
the runner masks matching text in step failures, warnings and saved response strings with
`[redacted]`. Assertions and captures still use the original values. Keep route, action and
condition names public, including the target of `wait route`. Avoid secrets in app state,
object keys and logs. Review reports before sharing because an app can transform a value
so it no longer matches the original text.

In a `matches` pattern a substituted value matches literally, never as regex syntax. Pointers and
keys are never substituted. A variable that was never captured, or an environment variable that is
not set, fails the step.

## The static check

`headless test --lint` checks the scenarios without building or launching anything. It reports
every finding of a file in one pass, each with its step, under the scenario's name; a mistake the
schema rules reject no longer hides the file's other findings; that includes a teardown-only
key on a step (`steps[6]: bestEffort is only allowed in teardown`). Only a file that does not decode
(not JSON, an unknown key, a wrong type) is reported alone, with where and why. It checks:

- the schema: strict keys, the schema version, at least one installation, at most one command per
  step, `on` naming an installation, and the teardown-only rules;
- pointer syntax: each pointer is empty or starts with `/` and one of the response's top-level
  keys, escapes `~` only as `~0` or `~1`, and contains no `${`;
- captures: every `${name}` is captured by an earlier step;
- routes, when `headless.json` names a `map`: every route in `goto`, `wait route`, `expect` and
  `unless` is declared, with a "did you mean" suggestion;
- actions and arguments, when the map has a catalog (below).

`--lint` also prints **warnings**, which never fail the check, for a file that passes it: a step
whose `expect` is written out and empty (`"expect": []`), a step with no command, no `expect` and
no `capture`, a last step that acts (`perform`, `openURL`) while nothing reads what it did, and,
with a catalog, a `goto` that only an action with several targets can take (below). Each is `   warning: steps[0]: expect is empty, so the step asserts nothing: …` under its file,
and the summary ends with their count: `All 3 scenario(s) passed the check. 1 warning.` A step
that only moves the app along (a `perform` or a `goto` before the step that expects) is not
warned about.

Without a map it prints `Route and action checks skipped: no navigation map is configured (headless.json "map").`
With a map that has no catalog it prints `Action checks skipped: the map has no catalog.` It
cannot know the app's state keys: `/state/nope` passes, and fails only in a run. `headless test`
runs the same check first; a scenario that fails it is reported and not run, and the others run.
`HeadlessRouteLint` runs it from a unit test.

A map file with problems ([Problems](API.md#problems-invaliddeclaration)) checks no scenario:
the app would refuse every `perform` and `goto`. The map's problems are refused first, before
anything else about the invocation is judged: before `--coverage`'s need for a catalog and before
the scenarios are looked for. The check prints each problem, prefixed with the map file's path,
then `The navigation map has N problem(s); fix the adapter's declaration and regenerate the map
file. No scenario was checked.`, and exits 1; `headless test` stops there before building.

### Action checks

With a catalog, the check holds the steps to it. The contract: a step fails the check only
when sending it can never succeed. Two kinds of check:

- **Catalog-wide**, on every `perform` in `steps` and `teardown`, `unless` and `bestEffort` steps
  included: an action no route declares (`unknown action 'frob' (no route declares it)`), and
  arguments that no entry of that name accepts on any route: an unknown name, a missing required
  one, or a literal value its type, `allowed` or bounds refuse. The message is the app's own, as
  `perform` would answer.
- **Start-dependent**, only on steps in `steps` with no `unless`, no `bestEffort` and no `error`
  expectation: the same checks, narrowed to the routes the step can start on; a `goto` to a
  route that no action on those routes leads to, or that only actions with a required parameter
  lead to (`goto` runs its action with no arguments: `every action on … that leads there needs
  arguments; use perform`); and an `expect route` that no landing from there can meet, after a
  `perform`, a `goto`, a `wait route` or a step with no command. A `perform`'s landings come only
  from the catalog entries that accept the step's arguments, and a `goto`'s only from the routes
  it can leave by. The
  routes a step can start on follow from the steps before it, per installation, and include
  every route the app's own moves reach from them. At the start, after a `relaunch`, after
  a step that expects an error, and after a step that fails the check, the app may be on any
  route, and these checks reduce to the catalog-wide ones: one mistake is reported once. Landings are computed as with `--app-moves oneHop`, so a run with
  `--app-moves off` is covered too.

Not checked: an action name that contains `${…}`; a value that contains `${…}`, which counts as
present and is left to the run (argument names are never substituted); and every step that
expects an `error`, which may test a refusal on purpose. What depends on the run (substituted
values, an action's `narrowedTo:`, the app's own timing) is checked by the app when the step
runs. One case is warned of instead: a start-dependent `goto` whose every way there, from the
routes it can leave by, is an action that can also land elsewhere. `goto` takes only an action
with the one target, so the run refuses it as `unreachable` unless the screen narrows the action
with `narrowedTo:`: `warning: steps[1]: goto 'record' can only take 'start', which can also land
elsewhere: …`. In an app whose routes mostly declare app moves, such as a prompt that can appear over any
screen, the start-dependent checks rarely fire; the catalog-wide ones still do.

```
✓ counter
All 1 scenario(s) passed the check.
```

## The run

`headless test` builds the app (unless `--no-build`), then runs each scenario in turn:

- Each scenario starts on freshly erased devices, one per installation, named
  `<devicePrefix><installation>`. Nothing carries over between scenarios.
- Each route the steps name is checked against what the launched app declares, before the first
  step.
- `relaunch` terminates the app (`simctl terminate`) and launches it again, keeping its data. Do
  not assume a graceful shutdown: writes the app has not finished may be lost. Before a
  `relaunch`, wait for persistence, for example with a `wait` on a condition the app defines that
  holds once its data is on disk.
- A step whose response offers an action with a `problem` fails, whatever it expects, an
  expected error included: `offered action 'next' on 'meeting/record' is not declared: …`. So
  the first step that reaches a screen with an undeclared action fails, whether or not it
  performs it. The state a teardown step's `unless` reads is not a step response: a `problem`
  seen only there fails nothing, and the next step that reaches the screen fails on it.
- Teardown always runs, and every installation is terminated at the end.
- **The step timeout.** The tool waits for the answer to each step's command for at most the
  step timeout: `--step-timeout <seconds>`, else `stepTimeout` in `headless.json`, else 660 s,
  which is the longest `wait` (600 s) and a minute. A step the app does not answer in that time
  fails, with the connection still open: `the app on <device> did not answer `perform save`
  within 60 s, and the connection stayed open: the process is running. Either its main thread is
  blocked …, or the command is still waiting in the app …`, then the `sample` command that shows
  which. A `wait` whose own timeout is not below the step timeout fails the same way in an app
  that works: `test` notes such a step under the scenario's name before it runs, and its failure
  says so. A launch is not a step: it has its own 120 s. The README's
  [An app that does not answer](../README.md#an-app-that-does-not-answer) has the whole text and
  how to inspect the app. An `openURL` step's two reads of the app's state are bounded by it too.
- `--app-moves off` launches every installation in map-audit mode; see
  [Where an action may land](API.md#where-an-action-may-land). The default run is the gate.

### Output

```
▶︎ counter
  ✓ steps[0] state → counter
  ✓ steps[3] "the count lives in memory" relaunch → counter
  ✓ steps[4] goto settings via open-settings: counter → settings
  ✓ steps[5] perform set-step: settings → settings
   time: launch a 28.4 s (boot 14.2, install 3.1, launch 4.0 after 1 retry, connect 7.1); relaunch a 1.9 s (boot 0.2, install 0.0, launch 0.6, connect 1.1); steps 2.3 s
✅ counter (30.9 s)
All 1 scenario(s) passed.
```

Each step is one line: `<mark> <phase>[<index>] ["<name>"] <command>`, then
`: <origin> → <route>` when a handler ran (from the response's `execution` and `route`),
`→ <route>` when none did, or nothing when the app did not answer. The command is as the scenario
writes it (`perform set-step`, `goto settings`, `wait route`, `relaunch`, `openURL counter://settings?step=…`,
`state`), with `${…}` unresolved and a link's query values left out; a `goto` adds `via <action>` when the action's name is not the route's. A step that
expected an error and got it ends with the code: `… → country (actionFailed, as expected)`. Marks: `✓`
passed, `–` skipped because `unless` held, `⚠︎` a best-effort failure, `✗` a failure. A failed
scenario prints `❌ <name>` and each failure indented beneath it. The last line counts the
scenarios that passed or failed.

The `time:` line above the verdict says where the scenario's time went: each launch with its
phases (`boot`: erase and boot; `install`: install, privacy grants and staged files; `launch`:
`simctl launch`, its retries included and counted; `connect`: until the app answers the
handshake), a `relaunch` step's launch among them, then the steps and the teardown, and
`slowest steps[n] … s` when one step took a second or more. A relaunch's time is in its step's too.

A failure prints what it expected beside what it got with what cannot be seen written out: a
non-ASCII space or separator, a control or a format character is `\u{202F}`, so
`expected "9:30 AM", got "9:30\u{202F}AM"` shows the narrow no-break space a locale puts before
`AM`. A route and a regular expression are not JSON, so there a backslash is doubled and an
ASCII control character is written out too: `\d` reads `\\d`. A `wait` that times out adds where the app was: `when the wait timed out the app was on
'home'; state: {…}` (the state cut at 1,000 characters; the report has the response whole). A
step the app does not answer within the step timeout asks for its state once more, with at most
5 s for the whole exchange, and adds either `asked for its state after the timeout, the app
answered: it was on …` or that it did not answer either. That answer is in no report: a long
state there ends `… (cut)`.

### --report

`headless test --report <file>` also writes every scenario's report to `<file>`, as a
pretty-printed JSON array of `ScenarioReport`, replaced atomically. Scenarios that failed the
check are included with their reason as `setupFailure`; when the build fails, every scenario that
would have run is included as not run, with the build's error. A usage error (exit 64) writes no
report. `--report` and `--lint` cannot be combined.

```json
[
  {
    "completedAllSteps" : true,
    "durationSeconds" : 30.9,
    "scenario" : "counter",
    "steps" : [
      {
        "action" : "set-step",
        "bestEffort" : false,
        "command" : "perform",
        "execution" : { "action" : "set-step", "milliseconds" : 0, "origin" : "settings" },
        "failures" : [ ],
        "index" : 5,
        "installation" : "a",
        "phase" : "steps",
        "route" : "settings",
        "skipped" : false
      }
    ],
    "teardown" : [ ]
  }
]
```

A step report has `phase`, `index`, `name`, `installation`, `command`, `route` (after the step),
`failures`, `bestEffort`, `skipped`, `execution` when a handler ran, `action` for a `perform` (the
action's name, substituted when its `${…}` resolved), `errorCode` when the app answered with an
error, `rejectedBy` when the session refused a `perform` or a `goto` before any handler ran (never
for a `wait`: its predicate is the app's code, and nothing records whether it ran; the check that
refused it: `unknownAction`, a parameter's `allowed`, `minLength`, `maxLength`, `minimum/maximum`,
`the type`, `a missing required value`, `an undeclared name`, or else the error's code),
`durationSeconds` (the step's wall time, a `relaunch`'s launch included), and, for a failed step
only, the whole `response`. A scenario report has `scenario`,
`setupFailure` (why it could not start), `steps`, `teardown`, `completedAllSteps`,
`durationSeconds` and `launches`: one entry per launch that succeeded, in order, with
`installation`, `relaunch`, `seconds`, `phases` (`name`, `seconds`: `boot`, `install`, `launch`,
`connect`) and `retries` (launch attempts that failed first). A report written before `action`,
`errorCode`, `rejectedBy`, `durationSeconds` or `launches` existed reads without them.

### --coverage

`headless test --coverage` prints, after the run's summary, which `(route, action)` pairs of the
map's catalog the scenarios executed. It needs `headless.json`'s `map` with a catalog; without a
map, or with a map that has none, it is a usage error (exit 64). It cannot be combined with
`--lint`, which runs nothing. It never changes the exit status: it is a measure, not a gate.

```
Adapter action coverage: 40 of 42 declared pairs executed.
  never executed: syncUp/speechRestricted cancel, meeting/past back
  rejected only: meeting/past edit (invalidArgument)
  attempted but not declared there: meeting/past frob (unknownAction), syncUp cancel (skipped)
```

The headline counts the catalog's pairs whose handler ran: a step's `execution` (`origin`,
`action`), the action a `goto` took included. Then one line for each kind of gap that has any,
in this order, each pair once, in map order:

| Line | Pairs |
|-|-|
| `never executed` | Declared, and neither run, rejected nor skipped. |
| `rejected only` | A declared pair whose `perform` the app refused before its handler (`unknownAction`, `invalidArgument`, `invalidDeclaration`), at the route it answered from, with the codes seen. |
| `skipped only` | A declared pair whose `perform` was skipped because its `unless` held, at the route the `unless` read. |
| `attempted but not declared there` | A pair refused or skipped at a route whose catalog does not declare it, with the codes seen and `skipped`. A skip whose report names no route shows the route as `?`. |
| `offered but undeclared` | An action a response offered with a `problem`. |
| `executed but not declared` | A handler ran for a pair the map file's catalog lacks: the map file is stale; regenerate it with `exec --format declaration map`. |
| `unanswered` | A `perform` the app never answered, by action name. |
| `expected errors refused before a handler ran` | Not pairs: steps that passed because the app answered with the error they expect, where no handler ran (`rejectedBy`), grouped by the check that refused them, each as `<scenario> steps[n]`. The session's check answered, not the app. |
| `app moves never observed` | Not pairs: the map's app moves (`launching → home`) that no run showed. A move is seen when one answer has the app on its origin and the same installation's next command starts on its target, or when an action lands on its target though the only one of its outcomes with a move there ends on its origin. When several outcomes have one, which the action took is not known: those moves stay on the line, marked `(possible: …)`. A move before an installation's first answer is not seen. |

It is adapter action coverage: it says which declared actions the scenarios drove, not which
controls the UI has. An entry the app no longer offers reads as never executed until the map file
is regenerated.
