//
//  HeadlessSession.swift
//  HeadlessKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation

/// Executes commands against a `HeadlessApplication`, one at a time.
///
/// Transport-independent: a socket server, an in-process test driver and anything else feed it
/// `Request`s and send back the `Response`s it returns.
@MainActor
public final class HeadlessSession {

	/// The built-in condition every app has: `wait route route=<name>`.
	public nonisolated static let routeCondition = "route"
	/// An upper bound on any single wait, so a typo in a scenario cannot hang a run for hours.
	public nonisolated static let maximumWaitTimeout: Duration = .seconds(600)

	public let application: any HeadlessApplication
	public private(set) lazy var events = (application as? any HeadlessFeatures)?.headlessEvents ?? HeadlessEvents()
	public let defaultWaitTimeout: Duration
	public let pollInterval: Duration
	/// Whether an action may also land one move on the app's own past what it declares.
	public let appMoves: AppMoves
	/// Awaited after an action's handler returns and before the session reads where the app landed
	/// and what it shows: the place for an app whose handlers start work that finishes a moment later
	/// to let it finish — `{ await HeadlessWait.mainQueueDrained() }`, say. `nil` reads at once.
	///
	/// Not awaited when the handler throws, nor for a command that performs nothing. A
	/// `HeadlessError` it throws is the command's error; any other becomes `actionFailed`.
	///
	/// It runs inside the session's serialized queue, as part of the command that is waiting for it.
	/// So it reads the application directly and never sends this session a command, through
	/// ``handle(_:)`` or an `InProcessDriver`: that request would queue behind the command waiting
	/// for the hook, and neither would finish.
	public let settle: (@MainActor () async throws -> Void)?

	/// The last command accepted, which the next one waits for.
	///
	/// Commands are serialized because an action's handler suspends while its effect completes. Two
	/// interleaved commands would each see — and report — the other's half-finished state. The
	/// transport admits one controlling client at a time; a client that has just given up
	/// the slot may still have a command running here, and the next client's commands wait behind it.
	private var tail: Task<Void, Never>?

	/// What the running command's handler did, set by ``perform(_:as:on:arguments:)`` and taken by
	/// ``execute(_:)`` for the response it builds. One slot is enough: `schedule` runs one command
	/// at a time, so no other command can set or take it in between.
	private var pendingExecution: HeadlessExecution?

	/// The app's navigation map, read once on first use: it is a declaration for the whole
	/// connection, so every answer derives from this one value.
	private lazy var navigationMap: NavigationMap = application.navigationMap
	/// ``navigationMap``'s problems, computed once with it, then what makes it unusable for a live
	/// session though a host may still read it: action edges decoded from an rc.2 map file, which
	/// no outcome set holds, so the session could not check a landing against them.
	private lazy var mapProblems: [String] = navigationMap.problems + navigationMap.routes.compactMap { declaration in
		declaration.legacyEdges.isEmpty == false
			? "route '\(declaration.route)' carries action edges from an rc.2 map file; declare them as outcomes"
			: nil
	}

	public init(
		application: any HeadlessApplication,
		defaultWaitTimeout: Duration = .seconds(30),
		pollInterval: Duration = .milliseconds(50),
		appMoves: AppMoves = .oneHop
	) {
		self.application = application
		self.defaultWaitTimeout = defaultWaitTimeout
		self.pollInterval = pollInterval
		self.appMoves = appMoves
		self.settle = nil
	}

	/// A session that awaits `settle` after each action's handler; see ``settle``.
	public init(
		application: any HeadlessApplication,
		defaultWaitTimeout: Duration = .seconds(30),
		pollInterval: Duration = .milliseconds(50),
		appMoves: AppMoves = .oneHop,
		settle: @escaping @MainActor () async throws -> Void
	) {
		self.application = application
		self.defaultWaitTimeout = defaultWaitTimeout
		self.pollInterval = pollInterval
		self.appMoves = appMoves
		self.settle = settle
	}

	/// The handshake reply for this app.
	public var serverHello: ServerHello {
		var hello = ServerHello(metadata: application.metadata, routes: navigationMap.isEmpty ? nil : navigationMap.routeNames)
		#if os(iOS)
		let platform = "iOS"
		#elseif os(macOS)
		let platform = "macOS"
		#else
		let platform = "other"
		#endif
		#if targetEnvironment(simulator)
		let simulator = true
		#else
		let simulator = false
		#endif
		let features = (application as? any HeadlessFeatures)?.headlessCapabilities ?? [:]
		hello.capabilities = [
			"platform": .string(platform), "simulator": .bool(simulator),
			"capabilities": .object(features.mapValues(JSONValue.bool))
		]
		return hello
	}

	/// Runs `request` after every earlier request has finished, and describes the app afterwards.
	public func handle(_ request: Request) async -> Response {
		await enqueue(request).value
	}

	/// Queues `request` behind every request queued before it and returns its eventual response.
	///
	/// Synchronous, so the order of calls is the order the commands run in. A transport that queues
	/// each request as it arrives keeps a client's commands ahead of the next client's, even when the
	/// first client has already given up the controller slot.
	package func enqueue(_ request: Request) -> Task<Response, Never> {
		schedule { session in
			let response = await session.execute(request)
			let route = JSONValue.string(response.route.rawValue)
			if let execution = response.execution, execution.origin != response.route {
				session.events.emit("routeChanged", data: route)
			}
			session.events.emit("commandCompleted", data: [
				"command": .string(request.command.name), "route": route, "ok": .bool(response.ok)
			])
			return response
		}
	}

	/// ``reject(id:error:)``, taken in its turn in the queue: for a request the transport could not
	/// decode, answered in order with the requests around it.
	package func enqueueRejection(id: String, error: HeadlessError) -> Task<Response, Never> {
		schedule { session in session.reject(id: id, error: error) }
	}

	private func schedule(_ work: @escaping @MainActor (HeadlessSession) async -> Response) -> Task<Response, Never> {
		let previous = tail
		let current = Task { @MainActor in
			await previous?.value
			return await work(self)
		}
		tail = Task { _ = await current.value }
		return current
	}

	/// A failure response that still carries the current screen — for a request the transport could
	/// not even decode.
	package func reject(id: String, error: HeadlessError) -> Response {
		snapshot(id: id, result: nil, error: error, execution: nil)
	}

	// MARK: - Execution

	private func execute(_ request: Request) async -> Response {
		do {
			let result = try await run(request.command)
			return snapshot(id: request.id, result: result, error: nil, execution: takeExecution())
		} catch let error as HeadlessError {
			return snapshot(id: request.id, result: nil, error: error, execution: takeExecution())
		} catch {
			return snapshot(
				id: request.id,
				result: nil,
				error: HeadlessError(.actionFailed, Self.describe(error)),
				execution: takeExecution()
			)
		}
	}

	/// What an error that is not a `HeadlessError` says: its `LocalizedError` description when it
	/// has one, else `String(describing:)`.
	private static func describe(_ error: any Error) -> String {
		(error as? LocalizedError)?.errorDescription ?? String(describing: error)
	}

	/// The running command's ``pendingExecution``, cleared so it never reaches a later response.
	private func takeExecution() -> HeadlessExecution? {
		defer { pendingExecution = nil }
		return pendingExecution
	}

	private func run(_ command: Command) async throws -> JSONValue? {
		switch command {
		case .state:
			return nil
		case .help:
			return help()
		case .map:
			return map()
		case .perform(let name, let raw):
			let screen = application.currentScreen()
			let actions = screen.actions()
			guard let action = actions.first(where: { $0.name == name }) else {
				throw HeadlessError(
					.unknownAction,
					"'\(name)' is not available on '\(screen.route)' (available: \(Self.names(actions)))"
				)
			}
			try requireValidMap()
			let spec = try navigationMap.resolve(action, on: screen.route).get()
			let arguments = try Arguments.validated(raw, against: spec.parameters, subject: "'\(name)'")
			return try await perform(action, as: spec, on: screen.route, arguments: arguments)
		case .goto(let route):
			return try await goto(route)
		case .wait(let name, let raw, let timeout):
			try await wait(for: name, raw: raw, timeout: timeout)
			return nil
		}
	}

	/// Takes the one action on the current screen whose effective outcomes have the single target
	/// `route`. Refuses rather than guess: on an invalid declaration, since a failed action might
	/// also lead there, and when no action, or more than one, does.
	private func goto(_ route: Route) async throws -> JSONValue? {
		try requireDeclared(route)
		try requireValidMap()
		let screen = application.currentScreen()
		let origin = screen.route
		guard origin != route else { return nil }
		var offered: [(action: HeadlessAction, spec: ActionSpec, targets: [Route])] = []
		for action in screen.actions() {
			switch navigationMap.resolve(action, on: origin) {
			case .success(let spec):
				offered.append((action, spec, Self.targets(of: spec, from: origin)))
			case .failure(let error):
				throw HeadlessError(.invalidDeclaration, "Cannot go to '\(route)': \(error.message)")
			}
		}
		let leading = offered.filter { $0.targets == [route] }
		let candidates = leading.filter { Self.needsNoArguments($0.spec) }
		if candidates.count == 1, let candidate = candidates.first {
			return try await perform(candidate.action, as: candidate.spec, on: origin, arguments: Arguments())
		}
		let reason: String
		if candidates.count > 1 {
			reason = "several actions on '\(origin)' lead there (\(Self.names(candidates.map(\.action)))); use perform"
		} else if leading.count == 1, let only = leading.first {
			reason = "'\(only.action.name)' needs arguments; use perform"
		} else if leading.count > 1 {
			reason = "several actions on '\(origin)' lead there (\(Self.names(leading.map(\.action)))); use perform"
		} else {
			let mayLead = offered.filter { $0.targets.count > 1 && $0.targets.contains(route) }
			if mayLead.isEmpty {
				reason = "no action on '\(origin)' leads there"
			} else {
				let each = mayLead.map { candidate in
					let others = candidate.targets.filter { $0 != route }.map(\.rawValue).joined(separator: ", ")
					return "'\(candidate.action.name)' may lead there but can also land on \(others)"
				}
				reason = "\(each.joined(separator: "; ")); use perform"
			}
		}
		throw HeadlessError(.unreachable, "Cannot go to '\(route)': \(reason)")
	}

	/// Runs an action and holds it to its effective outcomes (`AcceptedLandings`), snapshotted
	/// before the handler runs.
	///
	/// Landing anywhere else means the adapter and the app disagree about navigation — exactly the
	/// drift this layer exists to expose — so it fails with `undeclaredTransition` instead of reporting
	/// success. A handler that throws is not checked: its own failure is the answer.
	///
	/// Records the handler's ``HeadlessExecution`` whether it returned or threw; the time covers the
	/// handler's await only, not ``settle`` or the landing check after it.
	///
	/// ``settle`` is awaited once the handler has returned, before the landing is read here and
	/// before the response reads the screen.
	private func perform(
		_ action: HeadlessAction,
		as spec: ActionSpec,
		on origin: Route,
		arguments: Arguments
	) async throws -> JSONValue? {
		// Resolution refuses a spec without outcomes, so `?? []` is never taken.
		let landings = AcceptedLandings(outcomes: spec.outcomes ?? [], origin: origin, map: navigationMap, appMoves: appMoves)
		let clock = ContinuousClock()
		let started = clock.now
		let result: JSONValue?
		do {
			defer {
				let elapsed = clock.now - started
				pendingExecution = HeadlessExecution(
					action: action.name,
					origin: origin,
					milliseconds: Int((elapsed / .milliseconds(1)).rounded())
				)
			}
			result = try await action.handler(arguments)
		}
		if let settle {
			do {
				try await settle()
			} catch let error as HeadlessError {
				throw error
			} catch {
				throw HeadlessError(.actionFailed, "settle failed: \(Self.describe(error))")
			}
		}
		let arrived = application.currentScreen().route
		guard landings.accepted.contains(arrived) else {
			throw HeadlessError(.undeclaredTransition, Self.undeclared(
				action.name, from: origin, landedOn: arrived, landings: landings, map: navigationMap, appMoves: appMoves
			))
		}
		return result
	}

	/// `'tick' on 'meeting/record' landed on 'syncUps'; declared: stays, syncUp; accepted after the
	/// app's own moves: none; if the app may do this, add .route("syncUps") to the outcomes of 'tick'
	/// on 'meeting/record'` — the last clause names the exact declaration that would accept it, and
	/// the route itself first when the map lacks it.
	///
	/// A landing on the origin reads differently, because the action declared only moves and none
	/// happened: `…; the move did not happen: the app is still on 'commits'. Either the handler's
	/// navigation had no effect, or the handler returned before it finished (await it, or settle). If
	/// staying is a real outcome, add .stays to the outcomes of 'open-filter' on 'commits'`.
	static func undeclared(
		_ action: String,
		from origin: Route,
		landedOn arrived: Route,
		landings: AcceptedLandings,
		map: NavigationMap,
		appMoves: AppMoves
	) -> String {
		let declared = landings.declared.isEmpty ? "none" : landings.declared.joined(separator: ", ")
		let moves: String
		if map.isEmpty {
			moves = "none (no navigation map)"
		} else if appMoves == .off {
			moves = "none (app moves off)"
		} else {
			moves = landings.appMoves.isEmpty ? "none" : landings.appMoves.map(\.rawValue).joined(separator: ", ")
		}
		let landed = "'\(action)' on '\(origin)' landed on '\(arrived)'; declared: \(declared); accepted after the app's own moves: \(moves)"
		let fix: String
		if arrived == origin {
			return landed
				+ "; the move did not happen: the app is still on '\(origin)'. Either the handler's navigation had no effect,"
				+ " or the handler returned before it finished (await it, or settle)."
				+ " If staying is a real outcome, add .stays to the outcomes of '\(action)' on '\(origin)'"
		} else if map.isEmpty == false, map.routeNames.contains(arrived) == false {
			fix = "declare route '\(arrived)' in the map, then add .route(\"\(arrived)\") to the outcomes of '\(action)' on '\(origin)'"
		} else {
			fix = "add .route(\"\(arrived)\") to the outcomes of '\(action)' on '\(origin)'"
		}
		return landed + "; if the app may do this, \(fix)"
	}

	private func wait(for name: String, raw: [String: JSONValue], timeout seconds: Double?) async throws {
		let timeout = try Self.timeout(seconds, default: defaultWaitTimeout)
		let predicate: WaitCondition.Predicate
		let arguments: Arguments
		if name == Self.routeCondition {
			arguments = try Arguments.validated(raw, against: [Self.routeParameter], subject: "condition 'route'")
			let target = Route(try arguments.string("route"))
			// Rejected before polling: a misspelt route would otherwise wait out the whole timeout.
			try requireDeclared(target)
			predicate = { [application] _ in application.currentScreen().route == target }
		} else {
			let conditions = application.waitConditions()
			guard let condition = conditions.first(where: { $0.spec.name == name }) else {
				let known = ([Self.routeCondition] + conditions.map(\.spec.name)).joined(separator: ", ")
				throw HeadlessError(.unknownCondition, "Unknown condition '\(name)' (known: \(known))")
			}
			let problems = ParameterSpec.problems(of: condition.spec.parameters)
			guard problems.isEmpty else {
				throw HeadlessError(.invalidDeclaration, "condition '\(name)': \(problems.joined(separator: "; "))")
			}
			arguments = try Arguments.validated(raw, against: condition.spec.parameters, subject: "condition '\(name)'")
			predicate = condition.isSatisfied
		}
		let satisfied = try await HeadlessWait.until(timeout: timeout, pollInterval: pollInterval) {
			try predicate(arguments)
		}
		guard satisfied else {
			throw HeadlessError(.timeout, "Condition '\(name)' did not hold within \(timeout)")
		}
	}

	// MARK: - Describing the app

	private func snapshot(id: String, result: JSONValue?, error: HeadlessError?, execution: HeadlessExecution?) -> Response {
		let screen = application.currentScreen()
		return Response(
			id: id,
			route: screen.route,
			state: screen.state(),
			actions: screen.actions().map { offered($0, on: screen.route) },
			context: application.context(),
			result: result,
			error: error,
			execution: execution
		)
	}

	private func help() -> JSONValue {
		let encoder = HeadlessCoding.makeEncoder()
		let decoder = HeadlessCoding.makeDecoder()
		let conditions = [WaitConditionSpec(
			name: Self.routeCondition,
			summary: "The app shows the given route.",
			parameters: [Self.routeParameter]
		)] + application.waitConditions().map(\.spec)
		let conditionsValue = (try? encoder.encode(conditions)).flatMap { try? decoder.decode(JSONValue.self, from: $0) }
		return [
			"protocolVersion": .number(Double(HeadlessProtocol.version)),
			"commands": [
				"help",
				"state",
				"actions",
				"map",
				"perform <action> [name=value …]",
				"goto <route>",
				"wait <condition> [name=value …] [timeout=<seconds>]"
			],
			"conditions": conditionsValue ?? .array([])
		]
	}

	/// What a response lists for a live action: its effective spec, or, when it fails to resolve,
	/// whatever spec it has — inline, or its catalog entry — with the reason as `problem`, so the
	/// failure is visible before anyone performs it. An action with no spec at all is sent with
	/// every field an older peer requires.
	private func offered(_ action: HeadlessAction, on route: Route) -> ActionSpec {
		switch navigationMap.resolve(action, on: route) {
		case .success(let spec):
			return spec
		case .failure(let error):
			if case .inline(let spec) = action.declaration {
				return spec.withProblem(error.message)
			}
			if let entry = navigationMap.catalogEntry(action.name, on: route) {
				return entry.withProblem(error.message)
			}
			return ActionSpec(name: action.name, summary: "", parameters: [], outcomes: [], problem: error.message)
		}
	}

	/// The declared routes and transitions, marked against the current screen.
	///
	/// A declared transition is possible under its condition; only `open` (`goto` would take it now:
	/// see ``gotoWouldTake(_:to:from:among:)``) and `available` (offered now and can land there, but
	/// `goto` would not take it) describe the present. A transition to the current route itself is
	/// never `open`: `goto` to the route the app is on runs nothing. Both assume valid declarations: `goto` refuses
	/// everything while `problems` is not empty. `undeclared` lists the current screen's outcomes to routes the map does not declare —
	/// drift in the declaration; an app that declares no map has none to drift from. `problems` lists
	/// the map's own, then each live action here that fails to resolve.
	private func map() -> JSONValue {
		let map = navigationMap
		let screen = application.currentScreen()
		let origin = screen.route
		let live = screen.actions().map { action in (action: action, resolution: map.resolve(action, on: origin)) }
		// What `goto` chooses among. It also refuses outright while any declaration here is invalid;
		// `problems` says so, and the marks describe the screen as it would be once that is fixed.
		let choices: [(spec: ActionSpec, targets: [Route])] = live.compactMap { offered in
			guard case .success(let spec) = offered.resolution else { return nil }
			return (spec, Self.targets(of: spec, from: origin))
		}
		let encoder = HeadlessCoding.makeEncoder()
		let decoder = HeadlessCoding.makeDecoder()
		let routes: [JSONValue] = map.routes.map { declaration in
			let isCurrent = declaration.route == origin
			let transitions: [JSONValue] = declaration.transitions.map { transition in
				var entry: [String: JSONValue] = [
					"to": .string(transition.to.rawValue),
					"condition": .string(transition.condition)
				]
				if let action = transition.action {
					entry["action"] = .string(action)
					if isCurrent,
					   let offered = live.first(where: { $0.action.name == action }),
					   case .success(let spec) = offered.resolution {
						let targets = Self.targets(of: spec, from: origin)
						if Self.gotoWouldTake(spec, to: transition.to, from: origin, among: choices) {
							entry["open"] = true
						} else if targets.contains(transition.to) {
							entry["available"] = true
						}
					}
				}
				return .object(entry)
			}
			var object: [String: JSONValue] = [
				"route": .string(declaration.route.rawValue),
				"summary": .string(declaration.summary),
				"current": .bool(isCurrent),
				"transitions": .array(transitions)
			]
			if map.hasCatalog, let actions = declaration.actions {
				object["actions"] = (try? encoder.encode(actions)).flatMap { try? decoder.decode(JSONValue.self, from: $0) }
					?? .array([])
			}
			return .object(object)
		}
		// An inline spec that failed to resolve still says where it leads: that is the drift to show.
		let undeclared: [JSONValue] = map.isEmpty ? [] : live.flatMap { offered -> [JSONValue] in
			let spec: ActionSpec
			switch (offered.resolution, offered.action.declaration) {
			case (.success(let effective), _): spec = effective
			case (.failure, .inline(let inline)): spec = inline
			case (.failure, .reference): return []
			}
			var seen: Set<Route> = []
			return (spec.outcomes ?? []).compactMap(\.route).filter { route in
				map.routeNames.contains(route) == false && seen.insert(route).inserted
			}.map { ["action": .string(spec.name), "to": .string($0.rawValue)] }
		}
		let failures: [String] = live.compactMap { offered in
			guard case .failure(let error) = offered.resolution else { return nil }
			return error.message
		}
		return [
			"guarantee": "possible",
			"note": "A declared transition can happen when its condition holds; only 'open' (goto would take it now) and 'available' (offered now, but goto would not take it: use perform) describe what the current screen offers.",
			"current": .string(origin.rawValue),
			"routes": .array(routes),
			"undeclared": .array(undeclared),
			"problems": .array((mapProblems + failures).map(JSONValue.string))
		]
	}

	// MARK: - Helpers

	/// Rejects a route the app's navigation map does not declare. An app that declares no map
	/// accepts any route, as before maps existed.
	private func requireDeclared(_ route: Route) throws {
		let map = navigationMap
		guard map.isEmpty == false, map.routeNames.contains(route) == false else { return }
		throw HeadlessError(.invalidArgument, map.unknownRouteMessage(route.rawValue))
	}

	/// Refuses every `perform` and `goto` while the map itself is invalid: no declaration read from
	/// it can be trusted until the adapter is fixed.
	private func requireValidMap() throws {
		guard let first = mapProblems.first else { return }
		let more = mapProblems.count - 1
		throw HeadlessError(.invalidDeclaration, "the navigation map is invalid: \(first)\(more > 0 ? "; \(more) more" : "")")
	}

	/// Where `spec`'s outcomes land from `origin`, in outcome order, each once.
	private static func targets(of spec: ActionSpec, from origin: Route) -> [Route] {
		var seen: Set<Route> = []
		return (spec.outcomes ?? []).map { $0.target(from: origin) }.filter { seen.insert($0).inserted }
	}

	/// Whether `goto` can run `spec` as it stands: with no arguments.
	private static func needsNoArguments(_ spec: ActionSpec) -> Bool {
		spec.parameters.allSatisfy { $0.isRequired == false }
	}

	/// ``goto(_:)``'s rule, for the map to mark `open` by: `route` is not `origin`, the route the
	/// app is on (`goto` there returns without running anything), `spec` has the single target
	/// `route`, needs no arguments, and is the only such action among `choices`, the screen's
	/// resolved actions.
	private static func gotoWouldTake(
		_ spec: ActionSpec,
		to route: Route,
		from origin: Route,
		among choices: [(spec: ActionSpec, targets: [Route])]
	) -> Bool {
		guard route != origin else { return false }
		let candidates = choices.filter { $0.targets == [route] && needsNoArguments($0.spec) }
		return candidates.count == 1 && candidates.first?.spec.name == spec.name
	}

	private static let routeParameter = ParameterSpec("route", .string, summary: "The route to wait for.")

	private static func names(_ actions: [HeadlessAction]) -> String {
		let names = actions.map(\.name)
		return names.isEmpty ? "none" : names.joined(separator: ", ")
	}

	private static func timeout(_ seconds: Double?, default fallback: Duration) throws -> Duration {
		guard let seconds else { return fallback }
		guard seconds.isFinite, seconds > 0 else {
			throw HeadlessError(.invalidArgument, "timeout must be a positive number of seconds")
		}
		// Compared in seconds, before any integer conversion: `Int64(1e30 * 1000)` traps, and a
		// client must not be able to crash the app by sending a large number.
		guard seconds <= Double(maximumWaitTimeout.components.seconds) else {
			throw HeadlessError(.invalidArgument, "timeout must not exceed \(maximumWaitTimeout)")
		}
		return .milliseconds(Int64((seconds * 1000).rounded(.up)))
	}
}

#endif
