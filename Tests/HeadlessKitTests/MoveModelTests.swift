//
//  MoveModelTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
@testable import HeadlessKit

/// The move model's parts (docs/moves.md): outcomes and specs on the wire, the map's projection and
/// problems, resolution, refinement, target identity and parameter constraints.
@MainActor
final class MoveModelTests: XCTestCase {

	private func encode<T: Encodable>(_ value: T) throws -> String {
		try XCTUnwrap(String(bytes: HeadlessCoding.makeEncoder().encode(value), encoding: .utf8))
	}

	private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
		try HeadlessCoding.makeDecoder().decode(type, from: Data(json.utf8))
	}

	private func noop() -> HeadlessAction.Handler {
		{ _ in nil }
	}

	// MARK: - ActionOutcome on the wire

	func testOutcomesEncodeAsTargetOrStaysWithAConditionOnlyWhenSet() throws {
		XCTAssertEqual(try encode(ActionOutcome.stays), #"{"stays":true}"#)
		XCTAssertEqual(try encode(ActionOutcome.stays(when: "not last")), #"{"condition":"not last","stays":true}"#)
		XCTAssertEqual(try encode(ActionOutcome.route("home")), #"{"to":"home"}"#)
		XCTAssertEqual(try encode(ActionOutcome.route("home", when: "done")), #"{"condition":"done","to":"home"}"#)
		for outcome in [ActionOutcome.stays, .stays(when: "x"), .route("home"), .route("home", when: "y")] {
			XCTAssertEqual(try decode(ActionOutcome.self, try encode(outcome)), outcome)
		}
		XCTAssertEqual(ActionOutcome.stays.description, "stays")
		XCTAssertEqual(ActionOutcome.route("home").description, "home")
		XCTAssertEqual(ActionOutcome.stays.target(from: "drawer"), "drawer")
		XCTAssertEqual(ActionOutcome.route("home").target(from: "drawer"), "home")
	}

	func testAnOutcomeNeedsExactlyOneOfToAndStays() {
		for json in [#"{}"#, #"{"stays":false}"#, #"{"to":"home","stays":true}"#, #"{"condition":"x"}"#] {
			XCTAssertThrowsError(try decode(ActionOutcome.self, json), json)
		}
		XCTAssertNoThrow(try decode(ActionOutcome.self, #"{"to":"home","stays":false}"#))
	}

	// MARK: - ActionSpec on the wire

	func testASpecSendsNavigatesToOnlyForAnHonestSingleton() throws {
		let single = ActionSpec("open", summary: "Open.", outcomes: [.route("drawer")])
		XCTAssertEqual(
			try encode(single),
			#"{"name":"open","navigatesTo":"drawer","outcomes":[{"to":"drawer"}],"parameters":[],"summary":"Open."}"#
		)
		let several = ActionSpec("start", summary: "", outcomes: [.route("record"), .route("denied")])
		XCTAssertNil(several.navigatesTo)
		XCTAssertFalse(try encode(several).contains("navigatesTo"))
		let stays = ActionSpec("refresh", summary: "")
		XCTAssertEqual(stays.outcomes, [.stays])
		XCTAssertNil(stays.navigatesTo, ".stays is no destination")
		XCTAssertFalse(try encode(stays).contains("navigatesTo"))
		XCTAssertFalse(try encode(stays).contains("problem"))
		let marked = stays.withProblem("broken")
		XCTAssertEqual(try decode(ActionSpec.self, try encode(marked)), marked)
		XCTAssertEqual(marked.problem, "broken")
	}

	func testAnOlderPeersSpecDecodesWithoutInventingOutcomes() throws {
		let withTarget = try decode(ActionSpec.self, #"{"name":"open","summary":"","parameters":[],"navigatesTo":"drawer"}"#)
		XCTAssertEqual(withTarget.outcomes, [.route("drawer")])
		let without = try decode(ActionSpec.self, #"{"name":"refresh","summary":"","parameters":[]}"#)
		XCTAssertNil(without.outcomes, "unknown, never .stays")
		let unreadable = try decode(ActionSpec.self, #"{"name":"x","summary":"","parameters":[],"outcomes":7,"navigatesTo":"home","problem":3}"#)
		XCTAssertEqual(unreadable.outcomes, [.route("home")], "falls back to navigatesTo")
		XCTAssertNil(unreadable.problem, "an unreadable problem is dropped")
		let neither = try decode(ActionSpec.self, #"{"name":"x","summary":"","parameters":[],"outcomes":[{"stays":false}]}"#)
		XCTAssertNil(neither.outcomes)
	}

	// MARK: - ParameterSpec on the wire

	func testConstraintsAreOmittedWhenAbsentAndDroppedWhenUnreadable() throws {
		XCTAssertEqual(try encode(ParameterSpec("n", .integer)), #"{"name":"n","required":true,"summary":"","type":"integer"}"#)
		let constrained = ParameterSpec("minutes", .integer, minimum: 5, maximum: 30)
		XCTAssertEqual(
			try encode(constrained),
			#"{"maximum":30,"minimum":5,"name":"minutes","required":true,"summary":"","type":"integer"}"#
		)
		XCTAssertEqual(try decode(ParameterSpec.self, try encode(constrained)), constrained)
		let theme = ParameterSpec("theme", .string, allowed: ["a", "b"])
		XCTAssertEqual(try decode(ParameterSpec.self, try encode(theme)), theme)
		XCTAssertTrue(try encode(theme).contains(#""allowed":["a","b"]"#))
		let garbled = try decode(ParameterSpec.self, #"{"name":"n","type":"number","required":true,"summary":"","minimum":"low","allowed":5}"#)
		XCTAssertNil(garbled.minimum)
		XCTAssertNil(garbled.allowed)
	}

	func testMinLengthIsOmittedWhenAbsentAndDroppedWhenUnreadable() throws {
		let name = ParameterSpec("name", .string, minLength: 1)
		XCTAssertEqual(name.minLength, 1)
		XCTAssertEqual(try encode(name), #"{"minLength":1,"name":"name","required":true,"summary":"","type":"string"}"#)
		XCTAssertEqual(try decode(ParameterSpec.self, try encode(name)), name)
		XCTAssertNil(ParameterSpec("name", .string).minLength)
		XCTAssertNotEqual(name, ParameterSpec("name", .string), "the constraint is part of the declaration")
		for unreadable in [#""one""#, "1.5", "[1]"] {
			let garbled = try decode(ParameterSpec.self, #"{"name":"n","type":"string","required":true,"summary":"","minLength":\#(unreadable)}"#)
			XCTAssertEqual(garbled, ParameterSpec("n", .string), "still offered, unconstrained: \(unreadable)")
		}
		let both = ParameterSpec("code", .string, required: false, summary: "A code.", allowed: ["ab", "abc"], minLength: 2)
		XCTAssertEqual(both.optional, both, "already optional")
		XCTAssertEqual(name.optional.minLength, 1)
		XCTAssertFalse(name.optional.isRequired)
	}

	func testANonFiniteBoundIsOmittedSoTheResponseStillEncodes() throws {
		let spec = ParameterSpec("n", .number, minimum: -.infinity, maximum: 3)
		XCTAssertEqual(try encode(spec), #"{"maximum":3,"name":"n","required":true,"summary":"","type":"number"}"#)
		XCTAssertEqual(spec.problems, ["minimum is not finite"])
	}

	// MARK: - RouteDeclaration on the wire

	func testTransitionsProjectRouteOutcomesThenAppMoves() throws {
		let declaration = RouteDeclaration(route: "record", summary: "", actions: [
			ActionSpec("next", summary: "", outcomes: [.stays(when: "not last"), .route("end", when: "last")]),
			ActionSpec("restart", summary: "", outcomes: [.route("record", when: "again")]),
			ActionSpec("tick", summary: "")
		], appMoves: [.route("alert", when: "on its own")])
		XCTAssertEqual(declaration.transitions, [
			TransitionDeclaration(action: "next", to: "end", condition: "last"),
			TransitionDeclaration(action: "restart", to: "record", condition: "again"),
			TransitionDeclaration(action: nil, to: "alert", condition: "on its own")
		])
		let json = try encode(declaration)
		XCTAssertTrue(json.contains(#""actions":["#), json)
		XCTAssertEqual(try decode(RouteDeclaration.self, json), declaration)
	}

	func testAbsentAndEmptyActionsDiffer() throws {
		let none = RouteDeclaration(route: "a", summary: "")
		XCTAssertEqual(try encode(none), #"{"route":"a","summary":"","transitions":[]}"#)
		XCTAssertNil(try decode(RouteDeclaration.self, try encode(none)).actions)
		let empty = RouteDeclaration(route: "a", summary: "", actions: [])
		XCTAssertEqual(try encode(empty), #"{"actions":[],"route":"a","summary":"","transitions":[]}"#)
		XCTAssertEqual(try decode(RouteDeclaration.self, try encode(empty)).actions, [])
	}

	func testALegacyMapKeepsItsActionEdgesAndACatalogRecomputesThem() throws {
		let legacy = try decode(RouteDeclaration.self, #"""
			{"route":"home","summary":"","transitions":[
				{"action":"open","to":"drawer","condition":"Always."},
				{"to":"paywall","condition":"Ran out."}
			]}
			"""#)
		XCTAssertNil(legacy.actions)
		XCTAssertEqual(legacy.appMoves, [.route("paywall", when: "Ran out.")])
		XCTAssertEqual(legacy.transitions, [
			TransitionDeclaration(action: "open", to: "drawer", condition: "Always."),
			TransitionDeclaration(action: nil, to: "paywall", condition: "Ran out.")
		])
		XCTAssertEqual(try decode(RouteDeclaration.self, try encode(legacy)), legacy, "round-trips")

		let catalog = try decode(RouteDeclaration.self, #"""
			{"route":"home","summary":"","actions":[{"name":"open","summary":"","parameters":[],"outcomes":[{"to":"settings"}]}],
			 "transitions":[{"action":"open","to":"drawer","condition":"Stale."},{"to":"paywall","condition":"Ran out."}]}
			"""#)
		XCTAssertEqual(catalog.transitions, [
			TransitionDeclaration(action: "open", to: "settings", condition: ""),
			TransitionDeclaration(action: nil, to: "paywall", condition: "Ran out.")
		], "the file's action edges are ignored")
		XCTAssertEqual(catalog.legacyEdges, [])
	}

	func testAMapFileMustDecodeWhole() {
		XCTAssertThrowsError(try decode(RouteDeclaration.self, #"{"route":"a","summary":"","actions":[{"name":"x"}],"transitions":[]}"#))
		XCTAssertThrowsError(try decode(RouteDeclaration.self, #"{"route":"a","summary":"","actions":[]}"#), "transitions is required")
	}

	/// A response's spec is read leniently (`testAnOlderPeersSpecDecodesWithoutInventingOutcomes`,
	/// `testConstraintsAreOmittedWhenAbsentAndDroppedWhenUnreadable`); the same entry in a map is
	/// the declaration itself, so what the lenient decoding would drop or invent fails the map.
	func testACatalogDecodesStrictly() throws {
		func map(_ entry: String) -> String {
			#"{"routes":[{"route":"home","summary":"","transitions":[],"actions":[\#(entry)]}]}"#
		}
		func failure(_ entry: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
			do {
				_ = try decode(NavigationMap.self, map(entry))
				XCTFail("decoded", file: file, line: line)
				return nil
			} catch let DecodingError.dataCorrupted(context) {
				let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
				return "\(path): \(context.debugDescription)"
			} catch {
				XCTFail("\(error)", file: file, line: line)
				return nil
			}
		}
		XCTAssertEqual(failure(#"{"name":"a","summary":"","parameters":[],"outcomes":5,"navigatesTo":"home"}"#),
			".routes[0].actions[0]: its outcomes are missing or could not be read", "no navigatesTo fallback")
		XCTAssertEqual(failure(#"{"name":"a","summary":"","parameters":[],"navigatesTo":"home"}"#),
			".routes[0].actions[0]: its outcomes are missing or could not be read")
		let parameter = #"{"name":"p","type":"integer","required":true,"summary":"","minimum":"five"}"#
		XCTAssertEqual(failure(#"{"name":"a","summary":"","parameters":[\#(parameter)],"outcomes":[{"stays":true}]}"#),
			".routes[0].actions[0].parameters[0]: 'minimum' could not be read")

		let valid = NavigationMap(routes: [RouteDeclaration(route: "home", summary: "", actions: [
			ActionSpec("a", summary: "", parameters: [
				ParameterSpec("p", .integer, minimum: 5, maximum: 30),
				ParameterSpec("t", .string, required: false, allowed: ["x", "y"])
			], outcomes: [.stays, .route("home/detail", when: "picked")])
		]), RouteDeclaration(route: "home/detail", summary: "", actions: [])])
		XCTAssertEqual(try decode(NavigationMap.self, try encode(valid)), valid, "a valid catalog round-trips")
		let nullBound = parameter.replacingOccurrences(of: #""minimum":"five""#, with: #""minimum":null"#)
		XCTAssertEqual(try decode(NavigationMap.self, map(#"{"name":"a","summary":"","parameters":[\#(nullBound)],"outcomes":[{"stays":true}]}"#))
			.routes[0].actions?[0].parameters[0].minimum, nil, "null is no constraint, as on the wire")
	}

	// MARK: - The map's problems

	func testEveryProblemOfAMapIsListedOnceInOrder() {
		let map = NavigationMap(routes: [
			RouteDeclaration(route: "a", summary: "", actions: [
				ActionSpec("x", summary: "", outcomes: []),
				ActionSpec("x", summary: ""),
				ActionSpec("y", summary: "", outcomes: [.stays, .route("a")]),
				ActionSpec("z", summary: "", outcomes: [.route("b", when: "1"), .route("b", when: "2")]),
				ActionSpec("w", summary: "", outcomes: [.route("nowhere")]),
				ActionSpec("p", summary: "", parameters: [
					ParameterSpec("q", .integer),
					ParameterSpec("q", .integer),
					ParameterSpec("n", .number, minimum: 5, maximum: 3)
				])
			], appMoves: [.stays, .route("gone")]),
			RouteDeclaration(route: "b", summary: ""),
			RouteDeclaration(route: "a", summary: "", actions: [])
		])
		XCTAssertTrue(map.hasCatalog)
		XCTAssertEqual(map.problems, [
			"route 'a' is declared twice",
			"the catalog is map-wide, but these routes declare no actions: 'b' (declare actions: [] on a route that offers none)",
			"'x' is declared twice on 'a'",
			"'x' on 'a': declares no outcomes",
			"'y' on 'a': two outcomes stay on 'a' (.stays and .route(\"a\") are the same target)",
			"'z' on 'a': two outcomes land on 'b'",
			"'w' on 'a': an outcome leads to 'nowhere', which the map does not declare",
			"'p' on 'a': parameter 'q' is declared twice",
			"'p' on 'a': parameter 'n': minimum 5 is greater than maximum 3",
			"'a' lists .stays among its app moves; an app move goes somewhere else",
			"an app move of 'a' leads to 'gone', which the map does not declare"
		])
	}

	/// The map's decoding refuses such an entry (`testACatalogDecodesStrictly`); one built in code
	/// with unknown outcomes is still a problem, never read as `.stays`.
	func testAnEntryWithUnknownOutcomesIsAProblem() {
		let map = NavigationMap(routes: [RouteDeclaration(route: "a", summary: "", actions: [
			ActionSpec(name: "n", summary: "", parameters: [], outcomes: nil, problem: nil)
		])])
		XCTAssertEqual(map.problems, ["'n' on 'a': its outcomes are missing or could not be read"])
	}

	func testAValidMapHasNoProblems() {
		XCTAssertEqual(NavigationMap.empty.problems, [])
		XCTAssertFalse(NavigationMap.empty.hasCatalog)
		XCTAssertEqual(NavigationMap(routes: [RouteDeclaration(route: "a", summary: "", appMoves: [.route("a")])]).problems, [])
	}

	func testParameterDeclarationProblems() {
		XCTAssertEqual(ParameterSpec("t", .integer, allowed: ["a"]).problems, ["allowed applies only to a string parameter, not integer"])
		XCTAssertEqual(ParameterSpec("s", .string, allowed: []).problems, ["allowed is empty, so no value is accepted"])
		XCTAssertEqual(ParameterSpec("s", .string, minimum: 1).problems,
			["minimum and maximum apply only to integer and number parameters, not string"])
		XCTAssertEqual(ParameterSpec("b", .boolean, maximum: 1).problems,
			["minimum and maximum apply only to integer and number parameters, not boolean"])
		XCTAssertEqual(ParameterSpec("n", .number, maximum: .nan).problems, ["maximum is not finite"])
		XCTAssertEqual(ParameterSpec("n", .number, minimum: 5, maximum: 3).problems, ["minimum 5 is greater than maximum 3"])
		XCTAssertEqual(ParameterSpec("i", .integer, minimum: 1.5).problems, ["minimum 1.5 is not an integer"])
		XCTAssertEqual(ParameterSpec("n", .number, minimum: 1.5, maximum: 2.5).problems, [])
		XCTAssertEqual(ParameterSpec("s", .string, allowed: ["a"]).problems, [])
		XCTAssertEqual(ParameterSpec("n", .integer, minLength: 1).problems, ["minLength applies only to a string parameter, not integer"])
		XCTAssertEqual(ParameterSpec("s", .string, minLength: -1).problems, ["minLength -1 is negative"])
		XCTAssertEqual(ParameterSpec("s", .string, minLength: 0).problems, [])
		XCTAssertEqual(ParameterSpec("s", .string, minLength: 3).problems, [])
	}

	// MARK: - Resolution

	private static let catalogMap = NavigationMap(routes: [
		RouteDeclaration(route: "record", summary: "", actions: [
			ActionSpec("end", summary: "", outcomes: [.route("end")]),
			ActionSpec("start", summary: "", outcomes: [.stays, .route("end", when: "first"), .route("alert")])
		]),
		RouteDeclaration(route: "end", summary: "", actions: []),
		RouteDeclaration(route: "alert", summary: "", actions: [])
	])

	private static let plainMap = NavigationMap(routes: [
		RouteDeclaration(route: "record", summary: ""),
		RouteDeclaration(route: "end", summary: "")
	])

	private func resolve(_ action: HeadlessAction, in map: NavigationMap, on route: Route = "record") -> Result<ActionSpec, HeadlessError> {
		map.resolve(action, on: route)
	}

	private func message(_ result: Result<ActionSpec, HeadlessError>, file: StaticString = #filePath, line: UInt = #line) -> String? {
		guard case .failure(let error) = result else {
			XCTFail("resolved: \(result)", file: file, line: line)
			return nil
		}
		XCTAssertEqual(error.code, .invalidDeclaration, file: file, line: line)
		return error.message
	}

	func testNoCatalogInlineIsItsOwnSpec() throws {
		let action = HeadlessAction("go", summary: "Go.", outcomes: [.route("end")], handler: noop())
		XCTAssertEqual(try resolve(action, in: Self.plainMap).get(), ActionSpec("go", summary: "Go.", outcomes: [.route("end")]))
		XCTAssertEqual(try resolve(action, in: .empty).get().outcomes, [.route("end")])
	}

	func testNoCatalogReferenceIsRefused() {
		XCTAssertEqual(
			message(resolve(HeadlessAction("next", handler: noop()), in: Self.plainMap)),
			"'next' on 'record' references the catalog, but the app declares none"
		)
		XCTAssertNotNil(message(resolve(HeadlessAction("next", handler: noop()), in: .empty)))
	}

	func testCatalogReferenceIsItsEntry() throws {
		XCTAssertEqual(
			try resolve(HeadlessAction("end", handler: noop()), in: Self.catalogMap).get(),
			ActionSpec("end", summary: "", outcomes: [.route("end")])
		)
	}

	func testCatalogReferenceWithoutAnEntryNamesTheCatalog() {
		XCTAssertEqual(
			message(resolve(HeadlessAction("next", handler: noop()), in: Self.catalogMap)),
			"'next' on 'record' has no catalog entry (catalog: end, start)"
		)
		XCTAssertEqual(
			message(resolve(HeadlessAction("next", handler: noop()), in: Self.catalogMap, on: "end")),
			"'next' on 'end' has no catalog entry (catalog: none)"
		)
	}

	func testCatalogInlineIsRefused() {
		XCTAssertEqual(
			message(resolve(HeadlessAction("end", summary: "", outcomes: [.route("end")], handler: noop()), in: Self.catalogMap)),
			"'end' on 'record' declares its spec inline, but the app has a catalog: reference its entry"
		)
	}

	func testAnInlineSpecIsCheckedLikeACatalogEntry() {
		XCTAssertEqual(
			message(resolve(HeadlessAction("go", summary: "", outcomes: [.route("nowhere")], handler: noop()), in: Self.plainMap)),
			"'go' on 'record': an outcome leads to 'nowhere', which the map does not declare"
		)
		XCTAssertNoThrow(try resolve(HeadlessAction("go", summary: "", outcomes: [.route("nowhere")], handler: noop()), in: .empty).get(),
			"no map, no routes to check against")
		XCTAssertEqual(
			message(resolve(HeadlessAction("go", summary: "", outcomes: [], handler: noop()), in: .empty)),
			"'go' on 'record': declares no outcomes"
		)
		XCTAssertEqual(
			message(resolve(HeadlessAction("go", summary: "", outcomes: [.stays, .route("record", when: "again")], handler: noop()), in: .empty)),
			"'go' on 'record': two outcomes stay on 'record' (.stays and .route(\"record\") are the same target)"
		)
		XCTAssertEqual(
			message(resolve(HeadlessAction("go", summary: "", parameters: [ParameterSpec("n", .integer, minimum: 0.5)], handler: noop()), in: .empty)),
			"'go' on 'record': parameter 'n': minimum 0.5 is not an integer"
		)
	}

	// MARK: - Refinement

	func testARefinementNarrowsTheEntryForThisCall() throws {
		let narrowed = try resolve(HeadlessAction("start", narrowedTo: [.route("alert", when: "denied")], handler: noop()), in: Self.catalogMap).get()
		XCTAssertEqual(narrowed.outcomes, [.route("alert", when: "denied")], "conditions may be restated")
		XCTAssertEqual(narrowed.name, "start")
		// `.stays` and `.route(origin)` are one target.
		let staying = try resolve(HeadlessAction("start", narrowedTo: [.route("record")], handler: noop()), in: Self.catalogMap).get()
		XCTAssertEqual(staying.outcomes, [.route("record")])
	}

	func testARefinementNeverWidensAndIsNeverEmpty() {
		XCTAssertEqual(
			message(resolve(HeadlessAction("end", narrowedTo: [.route("end"), .route("alert")], handler: noop()), in: Self.catalogMap)),
			"'end' on 'record' narrows to 'alert', which the entry does not declare"
		)
		XCTAssertEqual(
			message(resolve(HeadlessAction("end", narrowedTo: [.stays], handler: noop()), in: Self.catalogMap)),
			"'end' on 'record' narrows to 'record', which the entry does not declare"
		)
		XCTAssertEqual(
			message(resolve(HeadlessAction("end", narrowedTo: [], handler: noop()), in: Self.catalogMap)),
			"'end' on 'record' narrows to no outcomes"
		)
		XCTAssertEqual(
			message(resolve(HeadlessAction("start", narrowedTo: [.stays, .route("record")], handler: noop()), in: Self.catalogMap)),
			"'start' on 'record': two outcomes stay on 'record' (.stays and .route(\"record\") are the same target)"
		)
	}

	// MARK: - Accepted landings

	func testTheOriginIsAcceptedOnlyWhenDeclared() {
		let map = NavigationMap(routes: [
			RouteDeclaration(route: "city", summary: "", appMoves: [.route("prompt")]),
			RouteDeclaration(route: "prompt", summary: "", appMoves: [.route("city")])
		])
		let declared = AcceptedLandings(outcomes: [.route("city")], origin: "city", map: map, appMoves: .oneHop)
		XCTAssertEqual(declared.accepted, ["city", "prompt"])
		XCTAssertEqual(declared.declared, ["city"])
		let moving = AcceptedLandings(outcomes: [.route("prompt")], origin: "city", map: map, appMoves: .oneHop)
		XCTAssertEqual(moving.accepted, ["prompt"], "an app move back to the origin does not make it a declared stay")
		let staying = AcceptedLandings(outcomes: [.stays, .route("prompt")], origin: "city", map: map, appMoves: .off)
		XCTAssertEqual(staying.accepted, ["city", "prompt"])
		XCTAssertEqual(staying.declared, ["stays", "prompt"])
		XCTAssertEqual(staying.appMoves, [])
	}

	// MARK: - Constraints on values

	func testAllowedAndBoundsAreCheckedAfterTheType() {
		let theme = ParameterSpec("theme", .string, allowed: ["a", "b", "c"])
		XCTAssertEqual(Arguments.problem(with: "pink", for: theme), "'theme' must be one of: a, b, c")
		XCTAssertNil(Arguments.problem(with: "b", for: theme))
		XCTAssertEqual(Arguments.problem(with: 3, for: theme), "'theme' must be string, got 3", "the type first")

		let minutes = ParameterSpec("minutes", .integer, minimum: 5, maximum: 30)
		XCTAssertEqual(Arguments.problem(with: 31, for: minutes), "'minutes' must be 5 to 30, got 31")
		XCTAssertEqual(Arguments.problem(with: 4, for: minutes), "'minutes' must be 5 to 30, got 4")
		XCTAssertNil(Arguments.problem(with: 5, for: minutes))
		XCTAssertNil(Arguments.problem(with: 30, for: minutes), "inclusive")
		XCTAssertEqual(Arguments.problem(with: 5.5, for: minutes), "'minutes' must be integer, got 5.5")

		XCTAssertEqual(Arguments.problem(with: 0, for: ParameterSpec("n", .integer, minimum: 1)), "'n' must be at least 1, got 0")
		XCTAssertEqual(Arguments.problem(with: 10, for: ParameterSpec("n", .integer, maximum: 9)), "'n' must be at most 9, got 10")
		XCTAssertEqual(Arguments.problem(with: 0.25, for: ParameterSpec("x", .number, minimum: 0.5)), "'x' must be at least 0.5, got 0.25")
	}

	/// Swift `Character`s, nothing trimmed: an emoji with a modifier is one, and a space counts.
	func testMinLengthCountsCharactersWithoutTrimming() throws {
		let name = ParameterSpec("name", .string, minLength: 1)
		XCTAssertEqual(Arguments.problem(with: "", for: name), "'name' must be at least 1 character long, got 0")
		XCTAssertNil(Arguments.problem(with: " ", for: name), "a space is a character: blank is the app's rule")
		XCTAssertNil(Arguments.problem(with: "a", for: name))
		XCTAssertEqual(Arguments.problem(with: 3, for: name), "'name' must be string, got 3", "the type first")

		let code = ParameterSpec("code", .string, minLength: 3)
		XCTAssertEqual(Arguments.problem(with: "ab", for: code), "'code' must be at least 3 characters long, got 2")
		XCTAssertNil(Arguments.problem(with: "abc", for: code))
		XCTAssertEqual(Arguments.problem(with: "👍🏽é", for: code), "'code' must be at least 3 characters long, got 2", "characters, not scalars or bytes")
		XCTAssertNil(Arguments.problem(with: "👍🏽éx", for: code))

		let listed = ParameterSpec("code", .string, allowed: ["ab", "abc"], minLength: 3)
		XCTAssertEqual(Arguments.problem(with: "zz", for: listed), "'code' must be one of: ab, abc", "allowed first")
		XCTAssertEqual(Arguments.problem(with: "ab", for: listed), "'code' must be at least 3 characters long, got 2")

		XCTAssertThrowsError(try Arguments.validated(["name": ""], against: [name], subject: "'add'")) { error in
			XCTAssertEqual(error as? HeadlessError, HeadlessError(.invalidArgument, "'add': 'name' must be at least 1 character long, got 0"))
		}
		XCTAssertEqual(try Arguments.validated(["name": "x"], against: [name], subject: "'add'").string("name"), "x")
	}

	func testRejectedStringArgumentsAreNeverQuoted() {
		for value: JSONValue in ["marker", ["marker"], ["key": "marker"]] {
			let reason = Arguments.problem(with: value, for: ParameterSpec("value", .integer))
			XCTAssertNotNil(reason)
			XCTAssertFalse(reason?.contains("marker") == true)
		}
	}

	func testTheArgumentSetValidatorUsesThePerValueCheck() throws {
		let parameters = [ParameterSpec("minutes", .integer, required: false, minimum: 5, maximum: 30)]
		XCTAssertThrowsError(try Arguments.validated(["minutes": 31], against: parameters, subject: "'set'")) { error in
			XCTAssertEqual(error as? HeadlessError, HeadlessError(.invalidArgument, "'set': 'minutes' must be 5 to 30, got 31"))
		}
		XCTAssertThrowsError(try Arguments.validated(["minute": 5], against: parameters, subject: "'set'")) { error in
			XCTAssertEqual(error as? HeadlessError, HeadlessError(.invalidArgument, "'set' does not take minute (parameters: minutes)"))
		}
		XCTAssertEqual(try Arguments.validated(["minutes": 10], against: parameters, subject: "'set'"), Arguments(["minutes": 10]))
		XCTAssertEqual(try Arguments.validated([:], against: parameters, subject: "'set'"), Arguments())
	}

	// MARK: - The session

	func testWaitingOnAConditionWithInvalidParametersIsADeclarationError() async {
		let app = MoveApp(route: "home", map: .empty)
		app.conditions = [WaitCondition("loaded", summary: "", parameters: [ParameterSpec("n", .boolean, minimum: 1)]) { _ in true }]
		let response = await app.send(.wait(condition: "loaded", arguments: [:], timeout: 1))
		XCTAssertEqual(response.error, HeadlessError(
			.invalidDeclaration,
			"condition 'loaded': parameter 'n': minimum and maximum apply only to integer and number parameters, not boolean"
		))
	}

	func testTheSessionReadsTheMapOnce() async {
		let app = MoveApp(route: "home", map: NavigationMap(routes: [RouteDeclaration(route: "home", summary: "")]))
		app.screens["home"] = [HeadlessAction("stay", summary: "", handler: app.handler("stay"))]
		_ = await app.send(.state)
		app.map = NavigationMap(routes: [RouteDeclaration(route: "home", summary: ""), RouteDeclaration(route: "home", summary: "")])
		let response = await app.send(.perform(action: "stay", arguments: [:]))
		XCTAssertTrue(response.ok, "the problem added after the first read is never seen: \(String(describing: response.error))")
	}

	func testAMapProblemMessageCountsTheRest() async {
		let app = MoveApp(route: "a", map: NavigationMap(routes: [
			RouteDeclaration(route: "a", summary: "", appMoves: [.route("x"), .route("y")])
		]))
		app.screens["a"] = [HeadlessAction("stay", summary: "", handler: app.handler("stay"))]
		let response = await app.send(.perform(action: "stay", arguments: [:]))
		XCTAssertEqual(response.error, HeadlessError(
			.invalidDeclaration,
			"the navigation map is invalid: an app move of 'a' leads to 'x', which the map does not declare; 1 more"
		))
		XCTAssertEqual(app.ran, [])
	}

	func testGotoNamesAnActionThatNeedsArgumentsAndOneOfSeveral() async {
		let app = MoveApp(route: "a", map: .empty)
		app.screens["a"] = [
			HeadlessAction("open", summary: "", parameters: [ParameterSpec("id", .string)], outcomes: [.route("b")], handler: app.handler("open"))
		]
		let needs = await app.send(.goto("b"))
		XCTAssertEqual(needs.error, HeadlessError(.unreachable, "Cannot go to 'b': 'open' needs arguments; use perform"))
		let none = await app.send(.goto("c"))
		XCTAssertEqual(none.error, HeadlessError(.unreachable, "Cannot go to 'c': no action on 'a' leads there"))
	}
}
