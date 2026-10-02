//
//  HeadlessExecFormat.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// How `exec` prints a response.
enum HeadlessExecFormat: String, CaseIterable, Sendable {
	/// The whole response document, on one line (`orderedJSON(_:)`).
	case json
	/// The `map` result as a Graphviz digraph (`HeadlessMapDot`).
	case dot
	/// The `map` result as the declaration it was made from (`declaration(of:)`): a map file.
	case declaration

	struct Invalid: Error, CustomStringConvertible {
		let description: String
	}

	/// `json, dot or declaration`: what `--format` accepts, as its usage error lists it.
	static var names: String {
		let names = allCases.map(\.rawValue)
		return names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
	}

	/// Refuses a format that cannot print `command`'s response: `dot` and `declaration` render only
	/// `map`.
	func check(_ command: Command) throws {
		guard self != .json else { return }
		guard command == .map else {
			throw Invalid(description: "--format \(rawValue) renders only the map command: exec --format \(rawValue) map")
		}
	}

	/// The members a reader looks for first, in the order `json` prints them.
	static let leadingKeys = ["ok", "error", "route", "state", "result", "execution", "context"]
	/// The members printed last, in this order: the longest one, `actions`, ends the line.
	static let trailingKeys = ["id", "actions"]

	/// A response document as one line of JSON, its top-level members ordered for a reader:
	/// `leadingKeys` (those present), then any other member by name, then `trailingKeys`. Every
	/// value is its `jsonString` (sorted keys), so the line parses to the same object as
	/// `document.jsonString`. Anything but an object prints as its `jsonString`. The top-level
	/// members named in `omitted` are left out (`exec --no-actions`).
	static func orderedJSON(_ document: JSONValue, omitting omitted: Set<String> = []) -> String {
		guard let members = document.objectValue?.filter({ omitted.contains($0.key) == false }) else { return document.jsonString }
		let fixed = Set(leadingKeys + trailingKeys)
		let keys = leadingKeys + members.keys.filter { fixed.contains($0) == false }.sorted() + trailingKeys
		let parts = keys.compactMap { key in
			members[key].map { "\(JSONValue.string(key).jsonString):\($0.jsonString)" }
		}
		return "{" + parts.joined(separator: ",") + "}"
	}

	/// A `map` result as the `NavigationMap` it declares, pretty-printed with sorted keys, ready for
	/// `> HeadlessMap.json`. The live fields (`current`, `open`, `available`, `undeclared`) are
	/// dropped: they describe the screen now, not the declaration. Needs nothing beyond protocol
	/// version 1, so it works against any app. An app that declares no map is refused: an empty
	/// file would check nothing.
	static func declaration(of result: JSONValue) throws -> String {
		guard let routes = result.objectValue?["routes"] else {
			throw Invalid(description: "not a map result: expected an object with 'routes'")
		}
		let map: NavigationMap
		do {
			let data = try HeadlessCoding.makeEncoder().encode(JSONValue.object(["routes": routes]))
			map = try HeadlessCoding.makeDecoder().decode(NavigationMap.self, from: data)
		} catch {
			throw Invalid(description: "not a map result: \(error)")
		}
		guard map.isEmpty == false else {
			throw Invalid(description: "the app declares no navigation map; there is nothing to write")
		}
		let encoder = HeadlessCoding.makeEncoder()
		encoder.outputFormatting.insert(.prettyPrinted)
		return String(decoding: try encoder.encode(map), as: UTF8.self)
	}
}

#endif
#endif
