//
//  ActionLint.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// The scenario checks a map's catalog makes possible: actions no route declares, argument sets no
/// entry accepts, and expectations no landing can meet (docs/moves.md, "Semantic lint").
///
/// Sound by contract: a step fails only when sending it can never succeed. Whatever is filled in
/// at run time (`${…}`) is not judged, and every doubt widens the routes a step can start on.
package enum ActionLint {

	/// Each step's failures, without its location, one array per step: `steps` then `teardown`.
	/// Nothing without a catalog: the map then says nothing about actions.
	package static func failures(in scenario: Scenario, map: NavigationMap) -> (steps: [[String]], teardown: [[String]]) {
		let checked = check(scenario, map: map)
		return (checked.steps, checked.teardown)
	}

	/// Each step's warnings, without its location, one array per step of `steps`: what the catalog
	/// allows and the run may still refuse. Today one: a `goto` that only an action with several
	/// targets can take (``Lint/gotoWarnings(_:starts:)``). Nothing without a catalog.
	package static func warnings(in scenario: Scenario, map: NavigationMap) -> [[String]] {
		check(scenario, map: map).warnings
	}

	private static func check(_ scenario: Scenario, map: NavigationMap) -> (steps: [[String]], teardown: [[String]], warnings: [[String]]) {
		guard map.hasCatalog else {
			return (scenario.steps.map { _ in [] }, scenario.teardown.map { _ in [] }, scenario.steps.map { _ in [] })
		}
		let lint = Lint(map: map)
		// Per installation; absent is every route, as at the start of the scenario.
		var candidates: [String: Set<Route>] = [:]
		var steps: [[String]] = []
		var warnings: [[String]] = []
		for step in scenario.steps {
			let installation = try? scenario.installation(for: step, label: "")
			let starts = installation.flatMap { candidates[$0] } ?? lint.everyRoute
			var failures = lint.catalogWide(step)
			if isUnconditional(step) {
				failures += lint.startDependent(step, starts: starts, catalogWideFailed: failures.isEmpty == false)
			}
			steps.append(failures)
			// A step that fails is fixed first, and one that may fail on purpose is left alone.
			warnings.append(failures.isEmpty && isUnconditional(step) ? lint.gotoWarnings(step, starts: starts) : [])
			if let installation {
				// A step that fails here cannot pass, so what it expects says nothing about where the
				// app is next: judged from there, one mistake would be reported again on every later step.
				candidates[installation] = failures.isEmpty ? lint.closed(lint.after(step, starts: starts)) : lint.everyRoute
			}
		}
		// The teardown runs from wherever the steps stopped: only the catalog-wide checks apply.
		return (steps, scenario.teardown.map(lint.catalogWide), warnings)
	}

	/// Whether the step's outcome is known to be a success when the run goes on: no `unless`, not
	/// best effort, and no expected error.
	private static func isUnconditional(_ step: Step) -> Bool {
		step.unless == nil && step.bestEffort == false && expectsError(step) == false
	}

	/// A step that expects an error may test a refusal on purpose.
	private static func expectsError(_ step: Step) -> Bool {
		step.expect.contains { if case .error = $0 { true } else { false } }
	}

	/// Whether `value` holds a `${…}` anywhere: filled in at run time, so present but unjudged.
	private static func isPlaceholder(_ value: JSONValue) -> Bool {
		switch value {
		case .string(let text): text.contains("${")
		case .array(let elements): elements.contains(where: isPlaceholder)
		case .object(let members): members.values.contains(where: isPlaceholder)
		case .null, .bool, .number: false
		}
	}

	private struct Lint {
		let map: NavigationMap
		let everyRoute: Set<Route>

		init(map: NavigationMap) {
			self.map = map
			self.everyRoute = Set(map.routeNames)
		}

		// MARK: Catalog-wide

		/// On every `perform`, steps and teardown alike: a name no route declares, or arguments no
		/// entry of that name accepts, is a mistake whether or not the step runs.
		func catalogWide(_ step: Step) -> [String] {
			guard let perform = step.perform, ActionLint.expectsError(step) == false,
				  perform.action.contains("${") == false else { return [] }
			let entries = self.entries(perform.action, on: everyRoute)
			guard entries.isEmpty == false else {
				return ["unknown action '\(perform.action)' (no route declares it)"]
			}
			return argumentProblem(perform.arguments, entries: entries.map(\.entry)).map { [$0] } ?? []
		}

		// MARK: Start-dependent

		/// The same checks narrowed to the routes the step can start on, and the expectations no
		/// landing from there can meet.
		func startDependent(_ step: Step, starts: Set<Route>, catalogWideFailed: Bool) -> [String] {
			if let perform = step.perform {
				guard perform.action.contains("${") == false, catalogWideFailed == false else { return [] }
				let entries = self.entries(perform.action, on: starts)
				guard entries.isEmpty == false else {
					let declared = list(Set(self.entries(perform.action, on: everyRoute).map(\.route)))
					return ["'\(perform.action)' is declared on \(declared), but this step can only start on \(list(starts))"]
				}
				if let problem = argumentProblem(perform.arguments, entries: entries.map(\.entry)) {
					return ["\(problem) (on every route this step can start on: \(list(starts)))"]
				}
				// Only where the session would run it: an entry that refuses the arguments lands nowhere.
				let accepting = self.accepting(perform.arguments, among: entries)
				let landings = self.landings(of: accepting)
				return expectedRoutes(of: step).filter { landings.contains($0) == false }.map {
					"expect route '\($0)' cannot hold: '\(perform.action)' lands on \(list(landings)) from \(list(starts))"
				}
			}
			if let goto = step.goto {
				// Filled in at run time (or undeclared, which the route check reports): the step may
				// land anywhere, so no expectation of it can be judged.
				guard let target = literal(goto.rawValue) else { return [] }
				let origins = gotoOrigins(target, from: starts)
				guard starts.contains(target) || origins.isEmpty == false else {
					let leading = starts.filter { gotoEntries(target, from: $0, takenOnly: false).isEmpty == false }
					guard leading.isEmpty == false else {
						return ["goto '\(target)' cannot be reached: no action on \(list(starts)) leads there"]
					}
					return ["goto '\(target)' cannot be reached: every action on \(list(leading)) that leads there needs arguments; use perform"]
				}
				// Already there, the app stays wherever its own moves take it: any candidate.
				let landings = gotoLandings(target, from: origins).union(starts.contains(target) ? starts : [])
				return expectedRoutes(of: step).filter { landings.contains($0) == false }.map {
					"expect route '\($0)' cannot hold after goto '\(target)': it lands on \(list(landings))"
				}
			}
			if let wait = step.wait {
				guard let target = waitedRoute(wait) else { return [] }
				return expectedRoutes(of: step).filter { $0 != target }.map {
					"expect route '\($0)' cannot hold after wait route '\(target)'"
				}
			}
			// A relaunch starts anywhere, and an opened URL takes the app wherever the app decides.
			guard step.relaunch == false, step.openURL == nil else { return [] }
			return expectedRoutes(of: step).filter { starts.contains($0) == false }.map {
				"expect route '\($0)' cannot hold: the app can only be on \(list(starts)) here"
			}
		}

		/// A `goto` the catalog allows that the run refuses unless the live screen narrows an action:
		/// every action on the routes it can leave by that can land on the target can land elsewhere
		/// too, and `goto` takes only an action whose one target is the route (`unreachable`
		/// otherwise). A refinement (`narrowedTo:`) is live, in the adapter, and neither a scenario nor
		/// a map file shows it, so this is a warning, never a failure.
		func gotoWarnings(_ step: Step, starts: Set<Route>) -> [String] {
			guard let goto = step.goto, let target = literal(goto.rawValue) else { return [] }
			let origins = gotoOrigins(target, from: starts)
			var several: Set<String> = []
			for origin in origins {
				for entry in gotoEntries(target, from: origin, takenOnly: true) {
					guard Set((entry.outcomes ?? []).map { $0.target(from: origin) }) != [target] else { return [] }
					several.insert(entry.name)
				}
			}
			guard several.isEmpty == false else { return [] }
			let names = several.sorted().map { "'\($0)'" }.joined(separator: ", ")
			return ["goto '\(target)' can only take \(names), which can also land elsewhere: goto takes it only while the screen narrows it to '\(target)' (narrowedTo:), and is refused as unreachable otherwise; narrow it in the adapter, or use perform"]
		}

		/// Where the app can be after `step`, from `starts`, before its own moves are added. Every
		/// route whenever the step's outcome is not known: a relaunch, an opened URL (the app acts on
		/// it after the step has answered, so not even the step's own `expect route` says where it
		/// ends up), an expected error, a doubt, or anything filled in at run time.
		func after(_ step: Step, starts: Set<Route>) -> Set<Route> {
			guard step.relaunch == false, step.openURL == nil, ActionLint.isUnconditional(step) else { return everyRoute }
			if let expected = expectedRoutes(of: step).first {
				return [expected]
			}
			if let goto = step.goto {
				guard let target = literal(goto.rawValue) else { return everyRoute }
				return gotoLandings(target, from: gotoOrigins(target, from: starts))
			}
			if let wait = step.wait {
				// Waiting moves nothing: the app is where its own moves took it (already closed under
				// them), or on the route waited for. A route filled in at run time is one of `starts`
				// when the wait succeeds, and the steps after a failed wait never run.
				return waitedRoute(wait).map { [$0] } ?? starts
			}
			if let perform = step.perform {
				guard perform.action.contains("${") == false else { return everyRoute }
				let landings = self.landings(of: accepting(perform.arguments, among: entries(perform.action, on: starts)))
				// No entry that accepts the arguments: the step cannot pass, and later steps are judged without it.
				return landings.isEmpty ? everyRoute : landings
			}
			return starts
		}

		/// `routes` and every route the app's own moves reach from them, any number of times: between
		/// two requests the app may move on its own repeatedly.
		func closed(_ routes: Set<Route>) -> Set<Route> {
			var closed = routes
			var frontier = routes
			while frontier.isEmpty == false {
				frontier = map.appMoves(from: frontier).subtracting(closed)
				closed.formUnion(frontier)
			}
			return closed
		}

		// MARK: Helpers

		/// Every catalog entry named `name` on one of `routes`, in map order.
		private func entries(_ name: String, on routes: Set<Route>) -> [(route: Route, entry: ActionSpec)] {
			map.routes.compactMap { declaration in
				guard routes.contains(declaration.route), let entry = map.catalogEntry(name, on: declaration.route) else { return nil }
				return (declaration.route, entry)
			}
		}

		/// Where the app can land after one of `entries`, each from its route: the union of what the
		/// session accepts after each.
		private func landings(of entries: [(route: Route, entry: ActionSpec)]) -> Set<Route> {
			entries.reduce(into: Set<Route>()) { landings, candidate in
				landings.formUnion(Self.accepted(candidate.entry.outcomes ?? [], from: candidate.route, map: map))
			}
		}

		/// What the session accepts after an action with `outcomes` on `origin`, in the wider mode,
		/// so a run with `--app-moves off` is covered too.
		private static func accepted(_ outcomes: [ActionOutcome], from origin: Route, map: NavigationMap) -> Set<Route> {
			AcceptedLandings(outcomes: outcomes, origin: origin, map: map, appMoves: .oneHop).accepted
		}

		/// The entries of `entries` that accept `arguments`, as the session would check them on each
		/// entry's route: the only ones the step can run, so the only ones it can land through.
		private func accepting(
			_ arguments: [String: JSONValue],
			among entries: [(route: Route, entry: ActionSpec)]
		) -> [(route: Route, entry: ActionSpec)] {
			entries.filter { argumentProblem(arguments, entries: [$0.entry]) == nil }
		}

		/// The catalog entries on `origin` that can land on `target`; with `takenOnly`, those `goto`
		/// can run as it stands, with no arguments (the session's `needsNoArguments`).
		///
		/// The session's rule is narrower: it takes the one live action whose *effective* outcomes
		/// have the single target, and refuses when two do. Neither half can be judged from the
		/// catalog without failing a step that succeeds:
		/// - an entry with several targets may be narrowed live (`narrowedTo:`) to this one, and
		///   `goto` then takes it, so "can land there" is all the catalog says about the target;
		/// - the catalog lists what a route can offer, not what the screen offers now, so of two
		///   entries that both qualify the screen may offer one, and `goto` then takes it.
		/// A required parameter is certain: a refinement replaces outcomes, never parameters.
		private func gotoEntries(_ target: Route, from origin: Route, takenOnly: Bool) -> [ActionSpec] {
			(map.declaration(for: origin)?.actions ?? []).filter { entry in
				(entry.outcomes ?? []).contains { $0.target(from: origin) == target }
					&& (takenOnly == false || entry.parameters.allSatisfy { $0.isRequired == false })
			}
		}

		/// The routes of `starts`, other than `target` itself, that `goto target` can leave by.
		private func gotoOrigins(_ target: Route, from starts: Set<Route>) -> Set<Route> {
			starts.filter { $0 != target && gotoEntries(target, from: $0, takenOnly: true).isEmpty == false }
		}

		/// Where `goto target` can leave the app from any of `origins`: the target and one hop of the
		/// app's own moves, as the session accepts after the action `goto` takes.
		private func gotoLandings(_ target: Route, from origins: Set<Route>) -> Set<Route> {
			origins.reduce(into: [target]) { landings, origin in
				landings.formUnion(Self.accepted([.route(target)], from: origin, map: map))
			}
		}

		/// The step's literal `expect route`s that the map declares; an undeclared one is the route
		/// check's to report.
		private func expectedRoutes(of step: Step) -> [Route] {
			step.expect.compactMap { expectation in
				guard case .route(let route) = expectation else { return nil }
				return literal(route.rawValue)
			}
		}

		/// The route a `wait route` names, when it is literal and declared.
		private func waitedRoute(_ wait: Wait) -> Route? {
			guard wait.condition == HeadlessSession.routeCondition else { return nil }
			return literal(wait.arguments["route"]?.stringValue)
		}

		/// `text` as a declared route, or `nil` when it is filled in at run time or not declared.
		private func literal(_ text: String?) -> Route? {
			guard let text, text.contains("${") == false, everyRoute.contains(Route(text)) else { return nil }
			return Route(text)
		}

		/// `a, b, c`, in map order.
		private func list(_ routes: Set<Route>) -> String {
			routes.isEmpty ? "none" : map.ordered(routes).map(\.rawValue).joined(separator: ", ")
		}

		/// Why no entry accepts `arguments`, in the words of the closest entry, or `nil` when one does.
		///
		/// Names are taken as given; only literal values are checked. A value with a `${…}` counts as
		/// present, so a required one is never missing, and its value is the run's to check.
		private func argumentProblem(_ arguments: [String: JSONValue], entries: [ActionSpec]) -> String? {
			var closest: (rank: [Int], message: String)?
			for entry in entries {
				let declared = Dictionary(entry.parameters.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
				let symbolic = Set(arguments.filter { ActionLint.isPlaceholder($0.value) }.keys)
				// A filled-in value of a declared parameter is present: the parameter is made optional
				// and the value left out. An undeclared name is unknown whatever its value, so it stays.
				let checked = arguments.filter { symbolic.contains($0.key) == false || declared[$0.key] == nil }
				let parameters = entry.parameters.map { parameter in
					symbolic.contains(parameter.name) ? parameter.optional : parameter
				}
				let message: String
				do {
					_ = try Arguments.validated(checked, against: parameters, subject: "'\(entry.name)'")
					return nil
				} catch let error as HeadlessError {
					message = error.message
				} catch {
					message = "\(error)"
				}
				// Closest: fewest unknown names, then fewest missing ones, then fewest bad values.
				let rank = [
					arguments.keys.filter { declared[$0] == nil }.count,
					parameters.filter { $0.isRequired && (checked[$0.name] ?? .null) == .null }.count,
					checked.filter { name, value in
						declared[name].flatMap { value == .null ? nil : Arguments.problem(with: value, for: $0) } != nil
					}.count
				]
				if closest.map({ rank.lexicographicallyPrecedes($0.rank) }) ?? true {
					closest = (rank, message)
				}
			}
			return closest?.message
		}
	}
}

#endif
