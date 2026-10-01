//
//  RC2Mirror.swift
//  HeadlessKitTests
//

// FROZEN COPIES OF HeadlessKit v1.0.0-rc.2. NEVER EDIT THEM.
//
// These are the wire types of v1.0.0-rc.2, copied verbatim from its sources and renamed with an
// `RC2` prefix, so `WireCompatibilityTests` can decode what this build sends exactly as an rc.2
// peer does. Editing them to make a test pass would defeat their purpose: if a test fails, the
// change being tested breaks rc.2 peers.
//
// Copied: `ParameterSpec` and `ActionSpec` (Screens.swift), `TransitionDeclaration`,
// `RouteDeclaration` and `NavigationMap` (NavigationMap.swift), `Response` (Wire.swift), and
// `ScenarioReport` and `StepReport` (HeadlessScenario's ScenarioReport.swift) —
// stored properties, initializers, `CodingKeys` and `init(from:)`. Omitted, because they do not
// affect decoding: the `some RawRepresentable<String>` convenience initializers, `NavigationMap`'s
// query helpers (`declaration(for:)`, `declares`, `targets`, `appMoves`, `ordered`, `closest`, …)
// and `Response.document`, and the reports' memberwise initializers and derived members
// (`passed`, `failures`, `location`, …). Doc comments are trimmed.
//
// `Route`, `JSONValue`, `HeadlessError` and `HeadlessExecution` are this build's: their wire shape
// is unchanged since rc.2 (`git diff v1.0.0-rc.2 -- Sources/HeadlessKit/Wire.swift
// Sources/HeadlessKit/JSONValue.swift` adds only the `invalidDeclaration` error-code constant, and
// `Route` is identical).

import Foundation
import HeadlessKit

/// v1.0.0-rc.2 `ParameterSpec`.
struct RC2ParameterSpec: Codable, Hashable, Sendable {

	public enum Kind: String, Codable, Hashable, Sendable {
		case string
		case integer
		case number
		case boolean
	}

	public let name: String
	public let kind: Kind
	public let isRequired: Bool
	public let summary: String

	public init(_ name: String, _ kind: Kind, required isRequired: Bool = true, summary: String = "") {
		self.name = name
		self.kind = kind
		self.isRequired = isRequired
		self.summary = summary
	}

	private enum CodingKeys: String, CodingKey {
		case name
		case kind = "type"
		case isRequired = "required"
		case summary
	}
}

/// v1.0.0-rc.2 `ActionSpec`.
struct RC2ActionSpec: Codable, Hashable, Sendable {

	public let name: String
	public let summary: String
	public let parameters: [RC2ParameterSpec]
	public let navigatesTo: Route?

	public init(name: String, summary: String, parameters: [RC2ParameterSpec] = [], navigatesTo: Route? = nil) {
		self.name = name
		self.summary = summary
		self.parameters = parameters
		self.navigatesTo = navigatesTo
	}
}

/// v1.0.0-rc.2 `TransitionDeclaration`.
struct RC2TransitionDeclaration: Codable, Hashable, Sendable {
	public let action: String?
	public let to: Route
	public let condition: String

	public init(action: String?, to: Route, condition: String) {
		self.action = action
		self.to = to
		self.condition = condition
	}
}

/// v1.0.0-rc.2 `RouteDeclaration`.
struct RC2RouteDeclaration: Codable, Hashable, Sendable {
	public let route: Route
	public let summary: String
	public let transitions: [RC2TransitionDeclaration]

	public init(route: Route, summary: String, transitions: [RC2TransitionDeclaration] = []) {
		self.route = route
		self.summary = summary
		self.transitions = transitions
	}
}

/// v1.0.0-rc.2 `NavigationMap`.
struct RC2NavigationMap: Codable, Hashable, Sendable {

	public let routes: [RC2RouteDeclaration]

	public static let empty = RC2NavigationMap(routes: [])

	public init(routes: [RC2RouteDeclaration]) {
		self.routes = routes
	}

	public var isEmpty: Bool { routes.isEmpty }

	public var routeNames: [Route] { routes.map(\.route) }
}

/// v1.0.0-rc.2 `Response`.
struct RC2Response: Codable, Sendable, Equatable {

	public let id: String
	public let ok: Bool
	public let route: Route
	public let state: JSONValue
	public let actions: [RC2ActionSpec]
	public let context: JSONValue
	public let result: JSONValue?
	public let error: HeadlessError?
	public let execution: HeadlessExecution?

	public init(
		id: String,
		route: Route,
		state: JSONValue,
		actions: [RC2ActionSpec],
		context: JSONValue,
		result: JSONValue? = nil,
		error: HeadlessError? = nil,
		execution: HeadlessExecution? = nil
	) {
		self.id = id
		self.ok = error == nil
		self.route = route
		self.state = state
		self.actions = actions
		self.context = context
		self.result = result
		self.error = error
		self.execution = execution
	}

	private enum CodingKeys: String, CodingKey {
		case id, ok, route, state, actions, context, result, error, execution
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(String.self, forKey: .id)
		ok = try container.decode(Bool.self, forKey: .ok)
		route = try container.decode(Route.self, forKey: .route)
		state = try container.decode(JSONValue.self, forKey: .state)
		actions = try container.decode([RC2ActionSpec].self, forKey: .actions)
		context = try container.decode(JSONValue.self, forKey: .context)
		result = try container.decodeIfPresent(JSONValue.self, forKey: .result)
		error = try container.decodeIfPresent(HeadlessError.self, forKey: .error)
		// Optional and informational: a value this build cannot read is dropped, never a failed response.
		execution = (try? container.decodeIfPresent(HeadlessExecution.self, forKey: .execution)) ?? nil
		// `ok` is redundant with `error` on purpose — it is what a person scanning the JSON reads —
		// so a response where they disagree is malformed, not something to guess about.
		guard ok == (error == nil) else {
			throw DecodingError.dataCorruptedError(
				forKey: .ok,
				in: container,
				debugDescription: "'ok' is \(ok) but 'error' is \(error == nil ? "absent" : "present")"
			)
		}
	}
}

/// v1.0.0-rc.2 `ScenarioReport`.
struct RC2ScenarioReport: Codable, Sendable, Equatable {

	public let scenario: String
	public let setupFailure: String?
	public let steps: [RC2StepReport]
	public let teardown: [RC2StepReport]
	public let completedAllSteps: Bool
	public let durationSeconds: Double
}

/// v1.0.0-rc.2 `StepReport`.
struct RC2StepReport: Codable, Sendable, Equatable {

	public let phase: String
	public let index: Int
	public let name: String?
	public let installation: String?
	public let command: String
	public let route: Route?
	public let failures: [String]
	public let response: JSONValue?
	public let bestEffort: Bool
	public let skipped: Bool
	public let execution: HeadlessExecution?

	private enum CodingKeys: String, CodingKey {
		case phase, index, name, installation, command, route, failures, response, bestEffort, skipped, execution
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		phase = try container.decode(String.self, forKey: .phase)
		index = try container.decode(Int.self, forKey: .index)
		name = try container.decodeIfPresent(String.self, forKey: .name)
		installation = try container.decodeIfPresent(String.self, forKey: .installation)
		command = try container.decode(String.self, forKey: .command)
		route = try container.decodeIfPresent(Route.self, forKey: .route)
		failures = try container.decode([String].self, forKey: .failures)
		response = try container.decodeIfPresent(JSONValue.self, forKey: .response)
		bestEffort = try container.decodeIfPresent(Bool.self, forKey: .bestEffort) ?? false
		skipped = try container.decodeIfPresent(Bool.self, forKey: .skipped) ?? false
		execution = try container.decodeIfPresent(HeadlessExecution.self, forKey: .execution)
	}
}
