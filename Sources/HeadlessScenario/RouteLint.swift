//
//  RouteLint.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// The static check a scenario tool runs before it builds or launches anything: every route a
/// scenario names, against a checked-in copy of the app's navigation map; every pointer, against
/// the response document's keys; and every `${name}`, against the captures of the steps before it.
///
/// It is an early filter only. The running app's handshake is authoritative: the runner checks the
/// routes again after each launch, against what that build declares. With `NavigationMap.empty`
/// no route is checked, and the rest still is.
public struct HeadlessRouteLint: Sendable {

	/// The map cannot be used. Never a skip: without it nothing would be checked.
	public struct MapUnavailable: Error, CustomStringConvertible {
		public let description: String
	}

	/// One scenario file's result.
	public enum Outcome: Equatable, Sendable {
		/// The file loaded; `failures` is empty when it passed the check.
		case checked(file: URL, scenario: Scenario, failures: [String])
		/// The file does not load as a scenario; `error` says where and why, in one line.
		case unreadable(file: URL, error: String)

		public var passed: Bool {
			if case .checked(_, _, let failures) = self { return failures.isEmpty }
			return false
		}

		/// The scenario's name, or the file's when it does not load.
		public var name: String {
			switch self {
			case .checked(_, let scenario, _): scenario.name
			case .unreadable(let file, _): file.lastPathComponent
			}
		}

		/// Why it failed, one message per line: the check's, or why the file does not load.
		public var failures: [String] {
			switch self {
			case .checked(_, _, let failures): failures
			case .unreadable(_, let error): [error]
			}
		}
	}

	public let map: NavigationMap

	public init(map: NavigationMap) {
		self.map = map
	}

	/// Loads the map from `mapFile`, a checked-in copy of the app's declaration. A missing,
	/// unreadable, undecodable or empty map throws `MapUnavailable` naming the file; a caller that
	/// knows how its map is regenerated can catch it and say so.
	public init(mapFile: URL) throws {
		let decoded: NavigationMap
		do {
			decoded = try HeadlessCoding.makeDecoder().decode(NavigationMap.self, from: Data(contentsOf: mapFile))
		} catch {
			throw MapUnavailable(description: "cannot read the navigation map \(mapFile.path): \(error)")
		}
		// An empty map declares no routes, and the check would then pass every scenario unchecked.
		guard decoded.isEmpty == false else {
			throw MapUnavailable(description: "the navigation map \(mapFile.path) declares no routes")
		}
		self.init(map: decoded)
	}

	/// One line per problem, each with its step: a route the map does not declare, a pointer that
	/// cannot address the response, a `${name}` no earlier step captures.
	public func failures(in scenario: Scenario) -> [String] {
		ScenarioLint.failures(in: scenario, known: map.routeNames)
	}

	/// Loads and checks each file, in order; a file that does not load is an outcome, not a throw.
	public func check(_ files: [URL]) -> [Outcome] {
		files.map { file in
			do {
				let scenario = try Scenario.load(contentsOf: file)
				return .checked(file: file, scenario: scenario, failures: failures(in: scenario))
			} catch {
				return .unreadable(file: file, error: ScenarioLint.message(for: error))
			}
		}
	}
}

#endif
