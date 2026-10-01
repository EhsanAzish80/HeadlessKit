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
	/// ```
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
