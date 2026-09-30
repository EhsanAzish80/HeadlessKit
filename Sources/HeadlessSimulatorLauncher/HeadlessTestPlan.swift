//
//  HeadlessTestPlan.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessScenario

/// What `headless test` runs after the static route check. A scenario that does not load or names
/// an undeclared route is reported and counted as failed, and does not run; one such file must not
/// stop the others. Only when none remains is nothing built.
struct HeadlessTestPlan: Equatable {

	/// The scenarios that passed the check, in the order given: built for and run.
	let runnable: [Scenario]
	/// The outcomes that failed the check, in the order given: reported, never run.
	let rejected: [HeadlessRouteLint.Outcome]

	init(_ outcomes: [HeadlessRouteLint.Outcome]) {
		runnable = outcomes.compactMap { outcome in
			guard case .checked(_, let scenario, let failures) = outcome, failures.isEmpty else { return nil }
			return scenario
		}
		rejected = outcomes.filter { $0.passed == false }
	}
}

#endif
#endif
