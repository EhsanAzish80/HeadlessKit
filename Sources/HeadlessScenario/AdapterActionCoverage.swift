//
//  AdapterActionCoverage.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// Which of the catalog's `(route, action)` pairs a run drove (docs/moves.md, "Adapter action
/// coverage"). It says which declared actions the scenarios performed, not which UI controls exist.
///
/// Read from the step reports alone: `execution` for what ran, `action`, `errorCode` and `route` for
/// what was refused or skipped, and a failed step's stored response for an offered action whose
/// declaration does not resolve (the runner fails every such step, so its response is kept).
package struct AdapterActionCoverage: Equatable, Sendable {

	/// One action on one route: `meeting/record next`.
	package struct Pair: Hashable, Sendable, CustomStringConvertible {
		package let route: Route
		package let action: String

		package init(route: Route, action: String) {
			self.route = route
			self.action = action
		}

		package var description: String { "\(route) \(action)" }
	}

	/// The codes with which the app refuses a `perform` before its handler runs.
	private static let refusals: Set<String> = [
		HeadlessError.Code.unknownAction, .invalidArgument, .invalidDeclaration
	].reduce(into: []) { $0.insert($1.rawValue) }

	/// Every pair of the catalog, in map order.
	package let declared: [Pair]
	/// Pairs whose handler ran: `execution.origin`, `execution.action`.
	package let executed: Set<Pair>
	/// Pairs refused before a handler ran, at the route the refusal happened on, with every code seen.
	package let rejected: [Pair: [String]]
	/// Pairs not sent because their `unless` held, at the route the `unless` read, or at
	/// ``unknownRoute`` when that read named none.
	package let skipped: Set<Pair>
	/// Pairs a response offered with a `problem`.
	package let offeredUndeclared: Set<Pair>
	/// `perform`s the app never answered, by action name: no route says where they were.
	package let unanswered: Set<String>
	/// Steps that passed because the app answered with the error they expect, where no handler ran:
	/// the session's own check refused the command (`StepReport.rejectedBy`). In run order.
	package let refusedBeforeHandler: [RefusedStep]
	/// The map's app moves, in map order.
	package let declaredAppMoves: [AppMove]
	/// The declared app moves a run showed: the app was on `from` in one answer and on `to` at the
	/// start of the next command of the same installation, or an action landed on `to` when the
	/// only one of its outcomes with a move there ends on `from`.
	package let observedAppMoves: Set<AppMove>
	/// Declared app moves that may have happened and were not seen to: an action landed past its
	/// outcomes, and more than one of them has a move to where it landed. The report does not say
	/// which outcome the action took, so none of those moves is credited.
	package let possibleAppMoves: Set<AppMove>

	/// An expected error that is no evidence about the app: its step, and the check that answered.
	package struct RefusedStep: Equatable, Sendable {
		package let scenario: String
		package let location: String
		package let check: String
	}

	/// One move the app makes on its own: `launching → home`.
	package struct AppMove: Hashable, Sendable, CustomStringConvertible {
		package let from: Route
		package let to: Route

		package var description: String { "\(from) → \(to)" }
	}

	/// Where a skipped step stood when its report names no route: still counted, never dropped.
	package static let unknownRoute = Route("?")

	private let map: NavigationMap

	/// `map` must have a catalog; without one every pair is undeclared.
	package init(map: NavigationMap, reports: [ScenarioReport]) {
		self.map = map
		declared = map.routes.flatMap { declaration in
			(declaration.actions ?? []).map { Pair(route: declaration.route, action: $0.name) }
		}
		var executed: Set<Pair> = []
		var rejected: [Pair: [String]] = [:]
		var skipped: Set<Pair> = []
		var offered: Set<Pair> = []
		var unanswered: Set<String> = []
		for step in reports.flatMap({ $0.steps + $0.teardown }) {
			if let execution = step.execution {
				executed.insert(Pair(route: execution.origin, action: execution.action))
			}
			offered.formUnion(Self.offeredUndeclared(in: step.response))
			guard step.command == "perform", let action = step.action else { continue }
			if step.skipped {
				skipped.insert(Pair(route: step.route ?? Self.unknownRoute, action: action))
			} else if let route = step.route {
				if step.execution == nil, let code = step.errorCode, Self.refusals.contains(code) {
					let pair = Pair(route: route, action: action)
					if rejected[pair, default: []].contains(code) == false {
						rejected[pair, default: []].append(code)
					}
				}
			} else {
				unanswered.insert(action)
			}
		}
		declaredAppMoves = map.routes.flatMap { declaration in
			declaration.appMoves.compactMap(\.route).map { AppMove(from: declaration.route, to: $0) }
		}
		let moves = Set(declaredAppMoves)
		var refused: [RefusedStep] = []
		var observed: Set<AppMove> = []
		var possible: Set<AppMove> = []
		for report in reports {
			// Where each installation's last answer left the app; nothing before its first answer, nor
			// after a relaunch or a step the app did not answer.
			var last: [String: Route] = [:]
			for step in report.steps + report.teardown {
				if let check = step.rejectedBy, step.passed, step.skipped == false {
					refused.append(RefusedStep(scenario: report.scenario, location: step.location, check: check))
				}
				guard let installation = step.installation else { continue }
				if step.command == "relaunch" { last[installation] = nil }
				func note(_ from: Route?, _ to: Route?) {
					guard let from, let to, from != to, moves.contains(AppMove(from: from, to: to)) else { return }
					observed.insert(AppMove(from: from, to: to))
				}
				if let execution = step.execution {
					// Between the last answer and this handler, then past the action's own outcomes.
					note(last[installation], execution.origin)
					let outcomes = map.catalogEntry(execution.action, on: execution.origin)?.outcomes ?? []
					let targets = Set(outcomes.map { $0.target(from: execution.origin) })
					if let landed = step.route, targets.contains(landed) == false {
						// One outcome with a move there: the action took it. Several: any of them may
						// have been the one, and which is not in the report.
						let explaining = targets.filter { $0 != landed && moves.contains(AppMove(from: $0, to: landed)) }
						if explaining.count == 1 {
							explaining.forEach { note($0, landed) }
						} else {
							possible.formUnion(explaining.map { AppMove(from: $0, to: landed) })
						}
					}
				} else {
					note(last[installation], step.route)
				}
				last[installation] = step.route
			}
		}
		refusedBeforeHandler = refused
		observedAppMoves = observed
		possibleAppMoves = possible.subtracting(observed)
		self.executed = executed
		self.rejected = rejected
		self.skipped = skipped
		self.offeredUndeclared = offered
		self.unanswered = unanswered
	}

	/// The pairs a stored response offered with a `problem`, at its route.
	private static func offeredUndeclared(in response: JSONValue?) -> [Pair] {
		guard let document = response?.objectValue, let route = document["route"]?.stringValue else { return [] }
		return (document["actions"]?.arrayValue ?? []).compactMap { action in
			guard let members = action.objectValue, members["problem"]?.stringValue != nil,
				  let name = members["name"]?.stringValue else { return nil }
			return Pair(route: Route(route), action: name)
		}
	}

	/// The report `headless test --coverage` prints: the headline, then one indented line for each
	/// kind of gap that has any, every pair in map order (routes as the map declares them, actions
	/// as their route's catalog does; anything undeclared after, by name). Each declared pair that
	/// did not run is listed once: rejected before skipped before never executed. A pair that was
	/// refused or skipped where the catalog does not declare it is not a gap in the catalog's
	/// coverage: it is listed once, with what happened to it, on its own line.
	///
	/// ```
	/// Adapter action coverage: 40 of 42 declared pairs executed.
	///   never executed: syncUp/speechRestricted cancel, meeting/past back
	///   rejected only: meeting/past edit (invalidArgument)
	///   attempted but not declared there: meeting/past frob (unknownAction), syncUp cancel (skipped)
	///   expected errors refused before a handler ran: minimum/maximum (edit steps[4]) (the session's check answered, …)
	///   app moves never observed: launching → home (a move is seen between two answers …)
	/// ```
	///
	/// The last two are not about pairs. An expected error that no handler produced tests the
	/// declaration: the step is listed under the check that refused it. A declared app move the
	/// run never showed was declared from reading the code, and nothing confirms it.
	package func report() -> String {
		let declaredSet = Set(declared)
		let attempted = Set(rejected.keys).union(skipped).subtracting(executed)
		let rejectedOnly = Set(rejected.keys).intersection(declaredSet).subtracting(executed)
		let skippedOnly = skipped.intersection(declaredSet).subtracting(executed).subtracting(rejectedOnly)
		let neverExecuted = declaredSet.subtracting(executed).subtracting(rejectedOnly).subtracting(skippedOnly)
		let undeclaredAttempts = attempted.subtracting(declaredSet)
		let stale = executed.subtracting(declaredSet)
		var lines = ["Adapter action coverage: \(declaredSet.intersection(executed).count) of \(declared.count) declared pairs executed."]
		func add(_ label: String, _ items: [String], note: String = "") {
			guard items.isEmpty == false else { return }
			lines.append("  \(label): \(items.joined(separator: ", "))\(note)")
		}
		add("never executed", ordered(neverExecuted).map(\.description))
		add("rejected only", ordered(rejectedOnly).map { "\($0) (\(rejected[$0, default: []].joined(separator: ", ")))" })
		add("skipped only", ordered(skippedOnly).map(\.description))
		add("attempted but not declared there", ordered(undeclaredAttempts).map { pair in
			"\(pair) (\((rejected[pair, default: []] + (skipped.contains(pair) ? ["skipped"] : [])).joined(separator: ", ")))"
		})
		add("offered but undeclared", ordered(offeredUndeclared).map(\.description))
		add("executed but not declared", ordered(stale).map(\.description),
			note: " (the map file is stale; regenerate it with exec --format declaration map)")
		add("unanswered", unanswered.sorted())
		// By check, in the order first met: what each such step exercised is the declaration.
		var checks: [String] = []
		for step in refusedBeforeHandler where checks.contains(step.check) == false { checks.append(step.check) }
		add("expected errors refused before a handler ran", checks.map { check in
			let steps = refusedBeforeHandler.filter { $0.check == check }.map { "\($0.scenario) \($0.location)" }
			return "\(check) (\(steps.joined(separator: ", ")))"
		}, note: " (the session's check answered, not the app: such a step is no evidence about the app)")
		add("app moves never observed", declaredAppMoves.filter { observedAppMoves.contains($0) == false }.map { move in
			possibleAppMoves.contains(move) ? "\(move) (possible: an action landed there, and another move explains it too)" : move.description
		}, note: " (a move is seen between two answers of one installation; one before the first answer is not)")
		return lines.joined(separator: "\n")
	}

	/// `pairs` in map order: by route as the map declares it, then by action as that route's
	/// catalog lists it; a route or an action the map lacks after the declared ones, by name.
	private func ordered(_ pairs: Set<Pair>) -> [Pair] {
		let routeOrder = Dictionary(map.routeNames.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
		func key(_ pair: Pair) -> (Int, String, Int, String) {
			let routeIndex = routeOrder[pair.route] ?? Int.max
			let actionIndex = map.declaration(for: pair.route)?.actions?.firstIndex { $0.name == pair.action } ?? Int.max
			return (routeIndex, pair.route.rawValue, actionIndex, pair.action)
		}
		return pairs.sorted { key($0) < key($1) }
	}
}

#endif
