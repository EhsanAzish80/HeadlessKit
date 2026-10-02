//
//  NavigationMap.swift
//  HeadlessKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation

/// One edge of the navigation map: from the route that declares it to `to`.
///
/// Derived, never authored: ``RouteDeclaration/transitions`` projects a route's catalog outcomes
/// and app moves into edges, the shape every peer since protocol version 1 reads.
public struct TransitionDeclaration: Codable, Hashable, Sendable {
	/// The action that takes this edge; `nil` when the app moves there on its own, such as from
	/// launching to home once it is ready.
	public let action: String?
	public let to: Route
	/// One line saying when this edge applies.
	public let condition: String

	package init(action: String?, to: Route, condition: String) {
		self.action = action
		self.to = to
		self.condition = condition
	}

	/// An edge to a route of the adopter's own route type, such as a `String`-backed enum.
	package init(action: String?, to route: some RawRepresentable<String>, condition: String) {
		self.init(action: action, to: Route(route), condition: condition)
	}
}

/// A route of the app: its catalog of actions, when the map has one, and where the app can move
/// from it on its own.
public struct RouteDeclaration: Codable, Hashable, Sendable {
	public let route: Route
	public let summary: String
	/// The route's catalog entries: every action it can offer, with every way each can end. `nil`
	/// when the map has no catalog; `[]` when the route offers no actions.
	public let actions: [ActionSpec]?
	/// Where the app can move from this route on its own, such as from launching to home once it
	/// is ready, or to a prompt it raises by itself.
	public let appMoves: [ActionOutcome]
	/// Every edge of a map file written before catalogs existed, in its order, kept verbatim so it
	/// round-trips; only ever set by decoding a route without `actions` that has action edges.
	package let legacyEdges: [TransitionDeclaration]

	public init(route: Route, summary: String, actions: [ActionSpec]? = nil, appMoves: [ActionOutcome] = []) {
		self.route = route
		self.summary = summary
		self.actions = actions
		self.appMoves = appMoves
		self.legacyEdges = []
	}

	/// A route of the adopter's own route type, such as a `String`-backed enum.
	public init(
		route: some RawRepresentable<String>,
		summary: String,
		actions: [ActionSpec]? = nil,
		appMoves: [ActionOutcome] = []
	) {
		self.init(route: Route(route), summary: summary, actions: actions, appMoves: appMoves)
	}

	/// The route's edges, as every peer since protocol version 1 reads them: one per catalog entry's
	/// **route** outcome (`.stays` is no edge; `.route` to this route itself is one), then one
	/// action-less edge per app move. A route decoded from an older map file keeps that file's edges,
	/// in its order.
	public var transitions: [TransitionDeclaration] {
		guard legacyEdges.isEmpty else { return legacyEdges }
		let catalog = (actions ?? []).flatMap { entry in
			(entry.outcomes ?? []).compactMap { outcome in
				outcome.route.map { TransitionDeclaration(action: entry.name, to: $0, condition: outcome.condition) }
			}
		}
		let moves = appMoves.compactMap { move in
			move.route.map { TransitionDeclaration(action: nil, to: $0, condition: move.condition) }
		}
		return catalog + moves
	}

	private enum CodingKeys: String, CodingKey {
		case route, summary, actions, transitions
	}

	/// Strict: a map file must decode whole, its catalog included (``CatalogEntry``). App moves are
	/// its action-less edges; its action edges are recomputed from the catalog when it has one, and
	/// kept as legacy edges when it has none.
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		route = try container.decode(Route.self, forKey: .route)
		summary = try container.decode(String.self, forKey: .summary)
		actions = try container.decodeIfPresent([CatalogEntry].self, forKey: .actions)?.map(\.spec)
		let edges = try container.decode([TransitionDeclaration].self, forKey: .transitions)
		appMoves = edges.filter { $0.action == nil }.map { ActionOutcome.route($0.to, when: $0.condition) }
		legacyEdges = actions == nil && edges.contains { $0.action != nil } ? edges : []
	}

	public func encode(to encoder: Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encode(route, forKey: .route)
		try container.encode(summary, forKey: .summary)
		// Absent and empty differ: `[]` says the route offers no actions in a map that has a catalog.
		// Without `navigatesTo`: the outcomes say it, and a peer that reads only `navigatesTo` ignores
		// `actions`.
		try container.encodeIfPresent(actions?.map(CatalogEntry.init(spec:)), forKey: .actions)
		// Always sent: an older peer requires it.
		try container.encode(transitions, forKey: .transitions)
	}
}

/// A catalog entry as a map reads it. ``ActionSpec``'s wire decoding is lenient on purpose: an
/// older or newer peer's field is dropped, never fatal to a response. A map is the declaration
/// itself, and a dropped outcome set or constraint would silently check less, so here `outcomes` is
/// required (no `navigatesTo` fallback) and a constraint that is present must read. It is written
/// without `navigatesTo`, which the outcomes already say; one that is present is ignored.
private struct CatalogEntry: Codable {
	let spec: ActionSpec

	init(spec: ActionSpec) {
		self.spec = spec
	}

	func encode(to encoder: Encoder) throws {
		try spec.encode(to: encoder, navigatesTo: false)
	}

	private enum CodingKeys: String, CodingKey {
		case outcomes, parameters
	}

	init(from decoder: Decoder) throws {
		let lenient = try ActionSpec(from: decoder)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let outcomes: [ActionOutcome]
		do {
			outcomes = try container.decode([ActionOutcome].self, forKey: .outcomes)
		} catch {
			throw DecodingError.dataCorrupted(DecodingError.Context(
				codingPath: decoder.codingPath,
				debugDescription: "its outcomes are missing or could not be read",
				underlyingError: error
			))
		}
		let parameters = try container.decode([CatalogParameter].self, forKey: .parameters).map(\.spec)
		spec = ActionSpec(name: lenient.name, summary: lenient.summary, parameters: parameters, outcomes: outcomes, problem: lenient.problem)
	}
}

/// A catalog entry's parameter as a map reads it: ``ParameterSpec``'s wire decoding drops a
/// constraint it cannot read, which would leave the parameter silently unconstrained.
private struct CatalogParameter: Decodable {
	let spec: ParameterSpec

	private enum CodingKeys: String, CodingKey {
		case allowed, minLength, maxLength, minimum, maximum
	}

	init(from decoder: Decoder) throws {
		spec = try ParameterSpec(from: decoder)
		let container = try decoder.container(keyedBy: CodingKeys.self)
		// Absent or null is no constraint, as on the wire; anything else must read.
		func require(_ key: CodingKeys, _ read: () throws -> Void) throws {
			do {
				try read()
			} catch {
				throw DecodingError.dataCorrupted(DecodingError.Context(
					codingPath: decoder.codingPath,
					debugDescription: "'\(key.stringValue)' could not be read",
					underlyingError: error
				))
			}
		}
		try require(.allowed) { _ = try container.decodeIfPresent([String].self, forKey: .allowed) }
		try require(.minLength) { _ = try container.decodeIfPresent(Int.self, forKey: .minLength) }
		try require(.maxLength) { _ = try container.decodeIfPresent(Int.self, forKey: .maxLength) }
		try require(.minimum) { _ = try container.decodeIfPresent(Double.self, forKey: .minimum) }
		try require(.maximum) { _ = try container.decodeIfPresent(Double.self, forKey: .maximum) }
	}
}

/// Every route an app has and the transitions that are **possible** between them, each under its
/// condition. It describes what can happen, never what the current screen offers now: that is what
/// the live actions say.
public struct NavigationMap: Codable, Hashable, Sendable {

	public let routes: [RouteDeclaration]

	/// No declaration: nothing is known about the app's routes, so nothing is rejected.
	public static let empty = NavigationMap(routes: [])

	public init(routes: [RouteDeclaration]) {
		self.routes = routes
	}

	public var isEmpty: Bool { routes.isEmpty }

	/// The declared routes, in declaration order.
	public var routeNames: [Route] { routes.map(\.route) }

	public func declaration(for route: Route) -> RouteDeclaration? {
		routes.first { $0.route == route }
	}

	/// Whether `from` declares a transition to `to` taken by `action`. The pair is what matters: an
	/// action renamed to an already-declared target is still undeclared.
	package func declares(action: String, from: Route, to: Route) -> Bool {
		declaration(for: from)?.transitions.contains { $0.action == action && $0.to == to } ?? false
	}

	/// Where `action` from `route` is declared to lead, in declaration order; empty when the map
	/// declares no edge for it.
	package func targets(of action: String, from route: Route) -> [Route] {
		declaration(for: route)?.transitions.filter { $0.action == action }.map(\.to) ?? []
	}

	/// Where the app can move on its own in **one** step from any of `routes`: the targets of their
	/// app moves.
	public func appMoves(from routes: Set<Route>) -> Set<Route> {
		Set(self.routes.filter { routes.contains($0.route) }.flatMap { declaration in
			declaration.appMoves.compactMap(\.route)
		})
	}

	/// Whether the map is the app's catalog of actions: a route declares `actions`. A valid map has
	/// them on every route or on none (see ``problems``).
	public var hasCatalog: Bool {
		routes.contains { $0.actions != nil }
	}

	/// Everything wrong with the declaration itself, one message each, in a stable order; empty for
	/// a valid map. The session refuses every `perform` and `goto` while this is not empty.
	public var problems: [String] {
		var problems: [String] = []
		var seen: Set<Route> = []
		var twice: [Route] = []
		for declaration in routes {
			if seen.insert(declaration.route).inserted == false, twice.contains(declaration.route) == false {
				twice.append(declaration.route)
			}
		}
		problems += twice.map { "route '\($0)' is declared twice" }
		// Map-wide or nothing: a route left out of the catalog would be silently skipped by every
		// check that reads the catalog as the inventory.
		let outside = routes.filter { $0.actions == nil }.map { "'\($0.route)'" }
		if hasCatalog, outside.isEmpty == false {
			problems.append(
				"the catalog is map-wide, but these routes declare no actions: \(outside.joined(separator: ", ")) (declare actions: [] on a route that offers none)"
			)
		}
		let declared = routeNames
		for declaration in routes {
			let route = declaration.route
			if let actions = declaration.actions {
				var names: Set<String> = []
				var repeated: [String] = []
				for entry in actions {
					if names.insert(entry.name).inserted == false, repeated.contains(entry.name) == false {
						repeated.append(entry.name)
					}
				}
				problems += repeated.map { "'\($0)' is declared twice on '\(route)'" }
				for entry in actions {
					problems += entry.problems(on: route, declaredRoutes: declared).map { "'\(entry.name)' on '\(route)': \($0)" }
				}
			}
			for move in declaration.appMoves {
				guard let target = move.route else {
					problems.append("'\(route)' lists .stays among its app moves; an app move goes somewhere else")
					continue
				}
				if declared.contains(target) == false {
					problems.append("an app move of '\(route)' leads to '\(target)', which the map does not declare")
				}
			}
		}
		return problems
	}

	/// The catalog entry for `action` on `route`, when the map has one.
	package func catalogEntry(_ action: String, on route: Route) -> ActionSpec? {
		declaration(for: route)?.actions?.first { $0.name == action }
	}

	/// The **effective spec** of a live action on `route`: the one the session lists, validates
	/// arguments against, takes with `goto` and holds the landing to. Fails with
	/// `invalidDeclaration` when the declaration is not where the map says it must be, or is wrong.
	///
	/// Does not check the map's own ``problems``; the session refuses those first.
	package func resolve(_ action: HeadlessAction, on route: Route) -> Result<ActionSpec, HeadlessError> {
		let subject = "'\(action.name)' on '\(route)'"
		func failure(_ message: String) -> Result<ActionSpec, HeadlessError> {
			.failure(HeadlessError(.invalidDeclaration, message))
		}
		switch action.declaration {
		case .inline(let spec):
			guard hasCatalog == false else {
				return failure("\(subject) declares its spec inline, but the app has a catalog: reference its entry")
			}
			let problems = spec.problems(on: route, declaredRoutes: isEmpty ? nil : routeNames)
			guard problems.isEmpty else {
				return failure("\(subject): \(problems.joined(separator: "; "))")
			}
			return .success(spec)
		case .reference(let refinement):
			guard hasCatalog else {
				return failure("\(subject) references the catalog, but the app declares none")
			}
			guard let entry = catalogEntry(action.name, on: route) else {
				let names = declaration(for: route)?.actions?.map(\.name) ?? []
				return failure("\(subject) has no catalog entry (catalog: \(names.isEmpty ? "none" : names.joined(separator: ", ")))")
			}
			guard let refinement else { return .success(entry) }
			guard refinement.isEmpty == false else {
				return failure("\(subject) narrows to no outcomes")
			}
			// By target: a refinement may restate an outcome with other words, never add a landing.
			let declared = Set((entry.outcomes ?? []).map { $0.target(from: route) })
			if let wider = refinement.first(where: { declared.contains($0.target(from: route)) == false }) {
				return failure("\(subject) narrows to '\(wider.target(from: route))', which the entry does not declare")
			}
			// A refinement says which landings hold now; when each applies is the catalog's to say,
			// unless the refinement words it itself.
			let narrowed = entry.narrowed(to: refinement.map { outcome in
				guard outcome.condition.isEmpty,
					  let condition = entry.outcomes?.first(where: { $0.target(from: route) == outcome.target(from: route) })?.condition
				else { return outcome }
				return outcome.when(condition)
			})
			let problems = narrowed.problems(on: route, declaredRoutes: nil)
			guard problems.isEmpty else {
				return failure("\(subject): \(problems.joined(separator: "; "))")
			}
			return .success(narrowed)
		}
	}

	/// `routes` in declaration order; any the map does not declare follow, sorted by name.
	public func ordered(_ routes: Set<Route>) -> [Route] {
		let declared = routeNames.filter(routes.contains)
		let others = routes.subtracting(declared).sorted { $0.rawValue < $1.rawValue }
		return declared + others
	}

	/// The declared route closest to `text`, for a "did you mean" hint; `nil` for an empty map or
	/// when no route is plausibly what `text` meant (see ``closest(to:among:)``).
	package func closest(to text: String) -> Route? {
		Self.closest(to: text, among: routeNames)
	}

	/// Why `route` is rejected, in the wording every reporter of an unknown route uses.
	package func unknownRouteMessage(_ route: String) -> String {
		Self.unknownRouteMessage(route, known: routeNames)
	}

	// MARK: - Without a map

	/// The route in `known` closest to `text` by edit distance, ignoring case; ties go to the earlier
	/// one. `nil` when `known` is empty, or when even the closest is more than
	/// `max(2, text.count / 3)` edits away: a typo is a few edits, and the nearest of unrelated
	/// names (`nowhere` against `sidebar`) is no hint at all.
	package static func closest(to text: String, among known: [Route]) -> Route? {
		let target = Array(text.lowercased())
		var best: (route: Route, distance: Int)?
		for route in known {
			let distance = editDistance(target, Array(route.rawValue.lowercased()))
			if let best, distance >= best.distance { continue }
			best = (route, distance)
		}
		guard let best, best.distance <= max(2, target.count / 3) else { return nil }
		return best.route
	}

	/// `unknown route 'hme'; did you mean 'home'? (known: launching, home, …)`
	package static func unknownRouteMessage(_ route: String, known: [Route]) -> String {
		"unknown route '\(route)'\(suggestion(for: route, known: known))"
	}

	/// `; did you mean 'home'? (known: launching, home, …)` — the part of every unknown-route message
	/// that helps fix it, appended to it; only ` (known: …)` when no route is close enough to suggest.
	package static func suggestion(for route: String, known: [Route]) -> String {
		let list = "(known: \(known.map(\.rawValue).joined(separator: ", ")))"
		guard let closest = closest(to: route, among: known) else { return " \(list)" }
		return "; did you mean '\(closest)'? \(list)"
	}

	/// Levenshtein distance, one row at a time.
	private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
		guard a.isEmpty == false else { return b.count }
		guard b.isEmpty == false else { return a.count }
		var previous = Array(0...b.count)
		var current = [Int](repeating: 0, count: b.count + 1)
		for i in 1...a.count {
			current[0] = i
			for j in 1...b.count {
				let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
				current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
			}
			swap(&previous, &current)
		}
		return previous[b.count]
	}
}

#endif
