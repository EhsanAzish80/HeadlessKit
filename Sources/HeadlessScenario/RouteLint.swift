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
	/// The file the map was read from, to say where its problems are; `nil` for a map given as a value.
	private let mapFile: URL?

	public init(map: NavigationMap) {
		self.map = map
		self.mapFile = nil
	}

	/// Loads the map from `mapFile`, a checked-in copy of the app's declaration. A missing,
	/// unreadable, undecodable or empty map throws `MapUnavailable` naming the file; a caller that
	/// knows how its map is regenerated can catch it and say so. So does a catalog that does not
	/// read whole: an outcome set or a parameter constraint the lenient wire decoding would drop.
	public init(mapFile: URL) throws {
		let decoded: NavigationMap
		let data: Data
		do {
			data = try Data(contentsOf: mapFile)
			decoded = try HeadlessCoding.makeDecoder().decode(NavigationMap.self, from: data)
		} catch {
			throw MapUnavailable(description: "cannot read the navigation map \(mapFile.path): \(error)")
		}
		if let unreadable = Self.unreadableCatalog(in: data) {
			throw MapUnavailable(description: "cannot read the navigation map \(mapFile.path): \(unreadable)")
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

	/// One line per problem, each with its step: a route the map does not declare, a pointer that
	/// cannot address the response, a `${name}` no earlier step captures, and, when the map has a
	/// catalog, an action or arguments no entry accepts and an expectation that cannot hold. Only
	/// ``mapProblems`` when the map has any.
	public func failures(in scenario: Scenario) -> [String] {
		let problems = mapProblems
		guard problems.isEmpty else { return problems }
		return ScenarioLint.failures(in: scenario, map: map)
	}

	/// Where a catalog entry of the map file does not read whole, or `nil` when every one does.
	/// The wire decoding is lenient on purpose (an older or newer peer's field is dropped, never
	/// fatal); a map file is the declaration itself, and a dropped outcome set or constraint would
	/// silently check less.
	private static func unreadableCatalog(in data: Data) -> String? {
		func reads<T: Decodable>(_ type: T.Type, _ value: JSONValue) -> Bool {
			guard let data = try? HeadlessCoding.makeEncoder().encode(value) else { return false }
			return (try? HeadlessCoding.makeDecoder().decode(type, from: data)) != nil
		}
		let document = try? HeadlessCoding.makeDecoder().decode(JSONValue.self, from: data)
		for (routeIndex, route) in (document?.objectValue?["routes"]?.arrayValue ?? []).enumerated() {
			for (entryIndex, entry) in (route.objectValue?["actions"]?.arrayValue ?? []).enumerated() {
				let location = "routes[\(routeIndex)].actions[\(entryIndex)]"
				let members = entry.objectValue ?? [:]
				guard let outcomes = members["outcomes"], reads([ActionOutcome].self, outcomes) else {
					return "\(location): its outcomes are missing or could not be read"
				}
				for (parameterIndex, parameter) in (members["parameters"]?.arrayValue ?? []).enumerated() {
					let fields = parameter.objectValue ?? [:]
					let unreadable = [
						("allowed", fields["allowed"].map { $0 == .null || reads([String].self, $0) }),
						("minimum", fields["minimum"].map { $0 == .null || $0.numberValue != nil }),
						("maximum", fields["maximum"].map { $0 == .null || $0.numberValue != nil })
					].first { $0.1 == false }
					if let (key, _) = unreadable {
						return "\(location).parameters[\(parameterIndex)]: '\(key)' could not be read"
					}
				}
			}
		}
		return nil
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
