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
	/// The whole response document.
	case json
	/// The `map` result as a Graphviz digraph (`HeadlessMapDot`).
	case dot

	struct Invalid: Error, CustomStringConvertible {
		let description: String
	}

	/// Refuses a format that cannot print `command`'s response: `dot` renders only `map`.
	func check(_ command: Command) throws {
		guard self == .dot else { return }
		guard command == .map else {
			throw Invalid(description: "--format dot renders only the map command: exec --format dot map")
		}
	}
}

#endif
#endif
