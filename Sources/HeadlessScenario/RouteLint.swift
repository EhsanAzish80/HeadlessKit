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
/// the response document's keys; every `${name}`, against the captures of the steps before it; and,
/// when the map has a catalog, every action, its arguments and the routes it can land on.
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
		/// The file decoded; `failures` is empty when it passed the check.
		case checked(file: URL, scenario: Scenario, failures: [String])
		/// The file does not decode as a scenario; `error` says where and why, in one line.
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
	/// The file the map was read from, to say where its problems are; `nil` for a map given as a value.
	private let mapFile: URL?

	public init(map: NavigationMap) {
		self.map = map
		self.mapFile = nil
	}

	/// Loads the map from `mapFile`, a checked-in copy of the app's declaration. A missing,
	/// unreadable, undecodable or empty map throws `MapUnavailable` naming the file; a caller that
	/// knows how its map is regenerated can catch it and say so. So does a catalog that does not
	/// read whole: the map's decoding refuses an outcome set or a parameter constraint the lenient
	/// wire decoding would drop.
	public init(mapFile: URL) throws {
		let decoded: NavigationMap
		let data: Data
		do {
			data = try Data(contentsOf: mapFile)
			decoded = try HeadlessCoding.makeDecoder().decode(NavigationMap.self, from: data)
		} catch {
			throw MapUnavailable(description: "cannot read the navigation map \(mapFile.path): \(ScenarioLint.message(for: error))")
		}
		// An empty map declares no routes, and the check would then pass every scenario unchecked.
		guard decoded.isEmpty == false else {
			throw MapUnavailable(description: "the navigation map \(mapFile.path) declares no routes")
		}
		self.map = decoded
		self.mapFile = mapFile
	}

	/// The map's own problems (``NavigationMap/problems``), one line each, prefixed with its file.
	/// A map with problems checks no scenario: the app refuses every `perform` and `goto` until
	/// its declaration is fixed.
	public var mapProblems: [String] {
		map.problems.map { "\(mapFile?.path ?? "the navigation map"): \($0)" }
	}

	/// One line per problem, each with its step: what `Scenario.validate()` rejects, a route the map
	/// does not declare, a pointer that
	/// cannot address the response, a `${name}` no earlier step captures, and, when the map has a
	/// catalog, an action or arguments no entry accepts and an expectation that cannot hold. Only
	/// ``mapProblems`` when the map has any.
	public func failures(in scenario: Scenario) -> [String] {
		let problems = mapProblems
		guard problems.isEmpty else { return problems }
		return ScenarioLint.failures(in: scenario, map: map)
	}

	/// Reads and checks each file, in order; a file that does not decode is an outcome, not a throw.
	///
	/// A file that decodes is `checked` whatever is wrong with it, and `failures` then holds every
	/// finding at once, what `Scenario.validate()` rejects included: `Scenario.load` would stop at
	/// the first of those and hide the rest. Only a scenario without failures is fit to run.
	public func check(_ files: [URL]) -> [Outcome] {
		files.map { file in
			do {
				let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(contentsOf: file))
				return .checked(file: file, scenario: scenario, failures: failures(in: scenario))
			} catch {
				return .unreadable(file: file, error: ScenarioLint.message(for: error))
			}
		}
	}
}

#endif
