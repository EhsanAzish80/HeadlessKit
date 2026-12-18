//
//  HeadlessProbes.swift
//  HeadlessKitProbes
//
//  What the probe modifiers do: the registry the mounted views report to, the modifiers that
//  report, and the application that serves the current screen from them. See
//  docs/proposals/VIEW-PROBES.md.
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import SwiftUI
import HeadlessKit

// MARK: - Registry

/// The latest of what one probe reports: refreshed on every body evaluation of its view, read when
/// a client asks.
@MainActor
public final class HeadlessProbeBox {
	public let token = UUID()
	var read: @MainActor () -> JSONValue = { .null }
	var write: (@MainActor (Arguments) throws -> Void)?
	var kind: ParameterSpec.Kind?
	var perform: (@MainActor () async throws -> Void)?

	public init() {}
}

/// What the mounted views report: their routes, state and actions, while they are on screen.
@MainActor
public final class HeadlessProbeRegistry {

	public static let shared = HeadlessProbeRegistry()

	enum Probe {
		case state(key: String, box: HeadlessProbeBox)
		case action(name: String, summary: String, leadsTo: [String], box: HeadlessProbeBox)
	}

	private struct RouteEntry {
		let route: String
		let sequence: Int
	}

	private struct ProbeEntry {
		let probe: Probe
		let sequence: Int
		/// The route that was current when it appeared; "" for none; nil until resolved.
		var route: String?
	}

	private var routes: [UUID: RouteEntry] = [:]
	private var probes: [UUID: ProbeEntry] = [:]
	private var sequence = 0

	public init() {}

	/// The most recently appeared route still on screen.
	public var currentRoute: String? {
		routes.values.max { $0.sequence < $1.sequence }?.route
	}

	public var isEmpty: Bool { routes.isEmpty && probes.isEmpty }

	func addRoute(_ token: UUID, _ route: String) {
		sequence += 1
		routes[token] = RouteEntry(route: route, sequence: sequence)
	}

	/// Adds a probe. Its route is resolved on the next main-actor turn, once a `headlessRoute` on
	/// the same view has appeared too, whichever order the modifiers are written in.
	func add(_ token: UUID, _ probe: Probe) {
		sequence += 1
		probes[token] = ProbeEntry(probe: probe, sequence: sequence, route: nil)
		Task { @MainActor [weak self] in self?.resolve(token) }
	}

	func remove(_ token: UUID) {
		routes[token] = nil
		probes[token] = nil
	}

	private func resolve(_ token: UUID) {
		guard var entry = probes[token], entry.route == nil else { return }
		entry.route = currentRoute ?? ""
		probes[token] = entry
	}

	/// The probes of the current screen, in the order they appeared: those of the current route,
	/// those that appeared under no route, and those not resolved yet.
	func currentProbes() -> [(token: UUID, probe: Probe)] {
		for token in probes.keys where probes[token]?.route == nil { resolve(token) }
		let route = currentRoute ?? ""
		return probes
			.filter { $0.value.route == route || $0.value.route == "" }
			.sorted { $0.value.sequence < $1.value.sequence }
			.map { ($0.key, $0.value.probe) }
	}

	func box(_ token: UUID) -> HeadlessProbeBox? {
		switch probes[token]?.probe {
		case .state(_, let box)?, .action(_, _, _, let box)?: box
		case nil: nil
		}
	}

	func write(_ token: UUID, _ arguments: Arguments) throws {
		guard let write = box(token)?.write else {
			throw HeadlessError(.invalidArgument, "that value is no longer on screen")
		}
		try write(arguments)
	}

	func perform(_ token: UUID) async throws {
		guard let perform = box(token)?.perform else {
			throw HeadlessError(.invalidArgument, "that action is no longer on screen")
		}
		try await perform()
	}
}

// MARK: - Modifiers

@MainActor
public struct HeadlessRouteProbe: ViewModifier {
	let route: String
	@State private var token = UUID()

	public init(route: String) {
		self.route = route
	}

	public func body(content: Content) -> some View {
		content
			.onAppear { [token, route] in HeadlessProbeRegistry.shared.addRoute(token, route) }
			.onDisappear { [token] in HeadlessProbeRegistry.shared.remove(token) }
	}
}

@MainActor
public struct HeadlessValueProbe: ViewModifier {
	let key: String
	let value: JSONValue
	@State private var box = HeadlessProbeBox()

	public init(key: String, value: JSONValue) {
		self.key = key
		self.value = value
	}

	/// Any `Encodable`, as `HeadlessCoding` writes it; `null` when it does not encode.
	public init(key: String, encoding encodable: some Encodable) {
		let value = (try? HeadlessCoding.makeEncoder().encode(encodable))
			.flatMap { try? HeadlessCoding.makeDecoder().decode(JSONValue.self, from: $0) }
		self.init(key: key, value: value ?? .null)
	}

	public func body(content: Content) -> some View {
		let value = value
		box.read = { value }
		return content
			.onAppear { [box, key] in HeadlessProbeRegistry.shared.add(box.token, .state(key: key, box: box)) }
			.onDisappear { [box] in HeadlessProbeRegistry.shared.remove(box.token) }
	}
}

@MainActor
public struct HeadlessBindingProbe: ViewModifier {
	let key: String
	let kind: ParameterSpec.Kind
	let read: @MainActor () -> JSONValue
	let write: @MainActor (Arguments) throws -> Void
	@State private var box = HeadlessProbeBox()

	init(key: String, kind: ParameterSpec.Kind, read: @escaping @MainActor () -> JSONValue, write: @escaping @MainActor (Arguments) throws -> Void) {
		self.key = key
		self.kind = kind
		self.read = read
		self.write = write
	}

	public init(key: String, binding: Binding<String>) {
		self.init(key: key, kind: .string, read: { .string(binding.wrappedValue) }, write: { binding.wrappedValue = try $0.string("value") })
	}

	public init(key: String, binding: Binding<Int>) {
		self.init(key: key, kind: .integer, read: { .number(Double(binding.wrappedValue)) }, write: { binding.wrappedValue = try $0.integer("value") })
	}

	public init(key: String, binding: Binding<Double>) {
		self.init(key: key, kind: .number, read: { .number(binding.wrappedValue) }, write: { binding.wrappedValue = try $0.number("value") })
	}

	public init(key: String, binding: Binding<Bool>) {
		self.init(key: key, kind: .boolean, read: { .bool(binding.wrappedValue) }, write: { binding.wrappedValue = try $0.boolean("value") })
	}

	public func body(content: Content) -> some View {
		box.read = read
		box.write = write
		box.kind = kind
		return content
			.onAppear { [box, key] in HeadlessProbeRegistry.shared.add(box.token, .state(key: key, box: box)) }
			.onDisappear { [box] in HeadlessProbeRegistry.shared.remove(box.token) }
	}
}

@MainActor
public struct HeadlessActionProbe: ViewModifier {
	let name: String
	let summary: String
	let leadsTo: [String]
	let perform: @MainActor () async throws -> Void
	@State private var box = HeadlessProbeBox()

	public init(name: String, summary: String, leadsTo: [String], perform: @escaping @MainActor () async throws -> Void) {
		self.name = name
		self.summary = summary
		self.leadsTo = leadsTo
		self.perform = perform
	}

	public func body(content: Content) -> some View {
		box.perform = perform
		return content
			.onAppear { [box, name, summary, leadsTo] in
				HeadlessProbeRegistry.shared.add(box.token, .action(name: name, summary: summary, leadsTo: leadsTo, box: box))
			}
			.onDisappear { [box] in HeadlessProbeRegistry.shared.remove(box.token) }
	}
}

// MARK: - Serving

/// Serves the current screen from the probes on screen, merged with an adapter's when one is given.
@MainActor
public final class HeadlessProbeApplication: HeadlessApplication {

	/// The route of a screen whose probes name none.
	public static let defaultRoute: Route = "app"

	let registry: HeadlessProbeRegistry
	let fallback: (any HeadlessApplication)?

	public init(registry: HeadlessProbeRegistry = .shared, fallback: (any HeadlessApplication)? = nil) {
		self.registry = registry
		self.fallback = fallback
	}

	public var metadata: [String: JSONValue] {
		var metadata = fallback?.metadata ?? [:]
		metadata["probes"] = .bool(true)
		return metadata
	}

	public var navigationMap: NavigationMap { fallback?.navigationMap ?? .empty }
	public func context() -> JSONValue { fallback?.context() ?? .object([:]) }
	public func waitConditions() -> [WaitCondition] { fallback?.waitConditions() ?? [] }

	public func currentScreen() -> any HeadlessScreen {
		let probes = registry.currentProbes()
		let probeRoute = registry.currentRoute.map { Route($0) }
		let adapterScreen = fallback?.currentScreen()
		// No probe on screen names a route or reports anything: the adapter's screen as it is.
		if probeRoute == nil, probes.isEmpty, let adapterScreen { return adapterScreen }
		let route = probeRoute ?? adapterScreen?.route ?? Self.defaultRoute

		var state: [String: JSONValue] = [:]
		var actions: [HeadlessAction] = []
		if let adapterScreen, adapterScreen.route == route {
			state = adapterScreen.state().objectValue ?? [:]
			actions = adapterScreen.actions()
		}
		for (token, probe) in probes {
			switch probe {
			case .state(let key, let box):
				state[key] = box.read()
				if let kind = box.kind, box.write != nil {
					actions.append(HeadlessAction(
						"set-\(key)", summary: "Set \(key).", parameters: [ParameterSpec("value", kind)]
					) { [registry] arguments in
						try registry.write(token, arguments)
						return nil
					})
				}
			case .action(let name, let summary, let leadsTo, _):
				let outcomes: [ActionOutcome] = leadsTo.isEmpty ? [.stays] : leadsTo.map { .route(Route($0)) }
				actions.append(HeadlessAction(name, summary: summary, outcomes: outcomes) { [registry] _ in
					try await registry.perform(token)
					return nil
				})
			}
		}
		return HeadlessProbeScreen(route: route, snapshot: .object(state), offered: Self.lastOfEachName(actions))
	}

	/// One action per name, the last one offered: a probe wins over the adapter, and a later view
	/// over an earlier one.
	static func lastOfEachName(_ actions: [HeadlessAction]) -> [HeadlessAction] {
		var seen = Set<String>()
		return Array(actions.reversed().filter { seen.insert($0.name).inserted }.reversed())
	}
}

struct HeadlessProbeScreen: HeadlessScreen {
	let route: Route
	let snapshot: JSONValue
	let offered: [HeadlessAction]

	func state() -> JSONValue { snapshot }
	func actions() -> [HeadlessAction] { offered }
}

#endif
