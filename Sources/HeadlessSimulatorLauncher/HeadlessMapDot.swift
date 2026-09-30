//
//  HeadlessMapDot.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// Renders a `map` result as a Graphviz digraph: one node per declared route and one edge per
/// declared transition, in declaration order, so the same map always renders the same text.
///
/// - The current route is filled.
/// - An edge is labelled with its action; one the app takes on its own is dashed and italic.
/// - Open edges (offered now, leading there) are green and bold; available ones (offered now, the
///   destination decided when the action runs) are blue.
/// - Undeclared live transitions are red, dashed and labelled undeclared.
///
/// Every edge's tooltip is its condition: the graph shows what is **possible**, not guaranteed.
enum HeadlessMapDot {

	struct Invalid: Error, CustomStringConvertible {
		let description: String
	}

	static func render(_ result: JSONValue) throws -> String {
		guard let members = result.objectValue, let routes = members["routes"]?.arrayValue else {
			throw Invalid(description: "not a map result: expected an object with 'routes'")
		}
		let current = members["current"]?.stringValue
		var lines = [
			"digraph \"navigation map\" {",
			"\tlabel=\(quote("Possible transitions, not guaranteed" + (current.map { "; current: \($0)" } ?? "")));",
			"\tlabelloc=t;",
			"\trankdir=LR;",
			"\tnode [shape=box, style=rounded, fontname=\"Helvetica\"];",
			"\tedge [fontname=\"Helvetica\", fontsize=10];"
		]
		var declared: Set<String> = []
		var edges: [String] = []
		for (index, entry) in routes.enumerated() {
			guard let route = entry.objectValue, let name = route["route"]?.stringValue else {
				throw Invalid(description: "not a map result: routes[\(index)] has no 'route'")
			}
			declared.insert(name)
			var node: [(String, String)] = [("tooltip", route["summary"]?.stringValue ?? "")]
			if name == current {
				node += [("style", "rounded,filled,bold"), ("fillcolor", "gold")]
			}
			lines.append("\t\(quote(name)) \(attributes(node));")
			for (position, transitionValue) in (route["transitions"]?.arrayValue ?? []).enumerated() {
				guard let transition = transitionValue.objectValue, let target = transition["to"]?.stringValue else {
					throw Invalid(description: "not a map result: routes[\(index)].transitions[\(position)] has no 'to'")
				}
				var edge: [(String, String)]
				if let action = transition["action"]?.stringValue {
					if transition["open"]?.boolValue == true {
						edge = [("label", "\(action) (open)"), ("color", "forestgreen"), ("fontcolor", "forestgreen"), ("penwidth", "2.5")]
					} else if transition["available"]?.boolValue == true {
						edge = [("label", "\(action) (available)"), ("color", "royalblue"), ("fontcolor", "royalblue"), ("penwidth", "2")]
					} else {
						edge = [("label", action)]
					}
				} else {
					edge = [("label", "on its own"), ("style", "dashed"), ("fontname", "Helvetica-Oblique")]
				}
				edge.append(("tooltip", transition["condition"]?.stringValue ?? ""))
				edges.append("\t\(quote(name)) -> \(quote(target)) \(attributes(edge));")
			}
		}
		for (index, entry) in (members["undeclared"]?.arrayValue ?? []).enumerated() {
			guard let transition = entry.objectValue,
				  let action = transition["action"]?.stringValue,
				  let target = transition["to"]?.stringValue,
				  let current else {
				throw Invalid(description: "not a map result: undeclared[\(index)] needs 'action', 'to' and a current route")
			}
			// A live target the map does not declare at all: drawn red rather than as a plain node.
			if declared.insert(target).inserted {
				lines.append("\t\(quote(target)) \(attributes([("color", "red"), ("fontcolor", "red"), ("tooltip", "not a declared route")]));")
			}
			edges.append("\t\(quote(current)) -> \(quote(target)) \(attributes([("label", "\(action) (undeclared)"), ("color", "red"), ("fontcolor", "red"), ("style", "dashed")]));")
		}
		return (lines + edges + ["}"]).joined(separator: "\n")
	}

	/// `[label="close", color="red"]`, in the given order.
	private static func attributes(_ pairs: [(String, String)]) -> String {
		"[" + pairs.map { "\($0.0)=\(quote($0.1))" }.joined(separator: ", ") + "]"
	}

	/// A DOT quoted string: backslashes and quotes escaped, line breaks as `\n`.
	static func quote(_ text: String) -> String {
		var quoted = "\""
		for character in text {
			switch character {
			case "\\": quoted += "\\\\"
			case "\"": quoted += "\\\""
			case "\n", "\r", "\r\n": quoted += "\\n"
			default: quoted.append(character)
			}
		}
		return quoted + "\""
	}
}

#endif
#endif
