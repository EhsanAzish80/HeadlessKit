//
//  Transitions.swift
//  HeadlessKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation

/// Whether the session also accepts the app's own moves after an action.
public enum AppMoves: String, Sendable, CaseIterable {
	/// An action may land one move on the app's own past where it declares: a prompt the app
	/// raises on its own while the action runs, say, or a screen that gives way as a sheet closes.
	case oneHop
	/// Only what the action declares. For auditing a map: every failure is then a missing
	/// declaration or a race the one hop would have absorbed.
	case off
}

/// The routes an action may land on, snapshotted from its effective outcomes before the handler
/// runs.
///
/// ```
/// D        = { o.route ?? origin | o in outcomes }    -- the declared targets
/// explicit = origin ∈ D                               -- .stays or .route(origin)
/// hop      = (map non-empty and appMoves == .oneHop) ? appMoves(D) : ∅
/// accepted = D ∪ hop, minus origin unless explicit
/// ```
///
/// `appMoves(D)` is **one** hop: a transitive closure would accept a `close` that did nothing, by
/// way of a chain of the app's own moves back to where it started. Only a declared target counts
/// as staying: an action that declares only moves and lands where it started fails, even when an
/// app move would lead back there.
package struct AcceptedLandings: Equatable {
	/// What the action declares, for a message: `stays` first when it declares `.stays`, then its
	/// other targets in map order.
	package let declared: [String]
	/// What the app's own moves add, in map order.
	package let appMoves: [Route]
	package let accepted: Set<Route>

	package init(outcomes: [ActionOutcome], origin: Route, map: NavigationMap, appMoves mode: AppMoves) {
		let targets = Set(outcomes.map { $0.target(from: origin) })
		let hop = map.isEmpty == false && mode == .oneHop ? map.appMoves(from: targets) : []
		var accepted = targets.union(hop)
		if targets.contains(origin) == false {
			accepted.remove(origin)
		}
		self.accepted = accepted
		let stays = outcomes.contains { $0.route == nil }
		declared = (stays ? ["stays"] : []) + map.ordered(stays ? targets.subtracting([origin]) : targets).map(\.rawValue)
		appMoves = map.ordered(accepted.subtracting(targets))
	}
}

#endif
