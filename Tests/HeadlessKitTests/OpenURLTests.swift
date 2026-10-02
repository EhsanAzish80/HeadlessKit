//
//  OpenURLTests.swift
//  HeadlessKitTests
//

import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessScenario

/// Launches `CounterApp`s in-process and delivers a link the way an app's own `onOpenURL` would
/// act on it: `counter://drawer` opens the drawer, a moment later when `delay` is set.
@MainActor
private final class LinkLauncher: InstallationLauncher {

	var opened: [String] = []
	var sent: [String] = []
	var failure: (any Error)?
	var delay: Duration?
	private var running: [String: CounterApp] = [:]

	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving {
		let app = CounterApp()
		running[installation] = app
		let driver = InProcessDriver(session: HeadlessSession(application: app, pollInterval: .milliseconds(5)))
		return RecordingDriver(driver: driver) { [unowned self] command in
			self.sent.append(command.name)
		}
	}

	func terminate(installation: String) async throws {
		running[installation] = nil
	}

	func openURL(_ url: URL, installation: String) async throws {
		opened.append("\(installation) \(url.absoluteString)")
		if let failure { throw failure }
		guard url.host == "drawer", let app = running[installation] else { return }
		guard let delay else {
			app.isDrawerOpen = true
			return
		}
		Task {
			try? await Task.sleep(for: delay)
			app.isDrawerOpen = true
		}
	}
}

/// A launcher written before `openURL` existed: only the two 1.0.0 requirements.
@MainActor
private final class PlainLauncher: InstallationLauncher {

	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving {
		InProcessDriver(session: HeadlessSession(application: CounterApp(), pollInterval: .milliseconds(5)))
	}

	func terminate(installation: String) async throws {}
}

/// A driver whose app answers until the link is delivered, as one that exits just then.
@MainActor
private final class DyingDriver: HeadlessDriving {
	var isAlive = true
	let driver = InProcessDriver(session: HeadlessSession(application: CounterApp(), pollInterval: .milliseconds(5)))

	func send(_ command: Command) async throws -> Response {
		guard isAlive else { throw DeadDriver.Gone() }
		return try await driver.send(command)
	}

	func declaredRoutes() async -> [Route]? { await driver.declaredRoutes() }
}

@MainActor
private final class DyingLauncher: InstallationLauncher {
	var opened = 0
	private let driver = DyingDriver()

	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving { driver }
	func terminate(installation: String) async throws {}
	func openURL(_ url: URL, installation: String) async throws {
		opened += 1
		driver.isAlive = false
	}
}

/// A driver whose app has gone away.
private final class DeadDriver: HeadlessDriving {
	struct Gone: Error, CustomStringConvertible {
		var description: String { "the connection is closed" }
	}

	func send(_ command: Command) async throws -> Response { throw Gone() }
	func declaredRoutes() async -> [Route]? { nil }
}

@MainActor
private final class DeadLauncher: InstallationLauncher {
	var opened = 0

	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving { DeadDriver() }
	func terminate(installation: String) async throws {}
	func openURL(_ url: URL, installation: String) async throws { opened += 1 }
}

private struct SimctlFailed: Error, CustomStringConvertible {
	let description: String
}

/// The scenario step `openURL`: its format, what the runner hands the launcher, what a failure
/// may print, and what the lint knows after it.
@MainActor
final class OpenURLTests: XCTestCase {

	private func scenario(_ steps: String, validated: Bool = true) throws -> Scenario {
		let json = #"{ "schemaVersion": 1, "name": "links", "installations": { "a": {} }, "steps": \#(steps) }"#
		let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data(json.utf8))
		if validated { try scenario.validate() }
		return scenario
	}

	private func run(_ steps: String, launcher: any InstallationLauncher, environment: [String: String] = [:]) async throws -> ScenarioReport {
		await ScenarioRunner(launcher: launcher, environment: environment).run(try scenario(steps))
	}

	// MARK: - The link, read and written

	func testALinkIsAURLWithASchemeReadAsWritten() {
		XCTAssertEqual(HeadlessOpenURL.url("shell://reset-password?token=abc")?.absoluteString, "shell://reset-password?token=abc")
		XCTAssertEqual(HeadlessOpenURL.url("https://example.com/a/b#top")?.scheme, "https")
		XCTAssertNotNil(HeadlessOpenURL.url("counter:drawer"))
		for text in ["", "drawer", "/reset-password?token=abc", "://host", "shell://reset password"] {
			XCTAssertNil(HeadlessOpenURL.url(text), "'\(text)' is no link")
		}
	}

	func testALinkIsPrintedWithoutItsQueryValuesAndFragment() {
		XCTAssertEqual(HeadlessOpenURL.redacted("shell://reset-password?token=s3cret&user=ann"), "shell://reset-password?token=…&user=…")
		XCTAssertEqual(HeadlessOpenURL.redacted("shell://reset-password?token=${t}"), "shell://reset-password?token=…")
		XCTAssertEqual(HeadlessOpenURL.redacted("shell://callback#access_token=s3cret"), "shell://callback#…")
		XCTAssertEqual(HeadlessOpenURL.redacted("shell://callback?state=1#access_token=s3cret"), "shell://callback?state=…#…")
		XCTAssertEqual(HeadlessOpenURL.redacted("shell://search?flag&q=a=b"), "shell://search?flag&q=…", "a name without a value stays, and a value is everything after the first =")
		XCTAssertEqual(HeadlessOpenURL.redacted("counter://drawer"), "counter://drawer")
	}

	/// Someone else's error text is printed with the link in the caller's display form, however
	/// the text spells it, and with no part of the link the display form hides.
	func testAnErrorTextIsSanitizedInEverySpellingOfTheLink() throws {
		let url = try XCTUnwrap(URL(string: "shell://reset-password?token=s3cret%20word#frag-ment"))
		let display = HeadlessOpenURL.redacted(url.absoluteString)
		XCTAssertEqual(display, "shell://reset-password?token=…#…")
		func sanitized(_ message: String) -> String {
			HeadlessOpenURL.sanitized(message, url: url, display: display)
		}
		XCTAssertEqual(sanitized("openurl UDID shell://reset-password?token=s3cret%20word#frag-ment failed"), "openurl UDID \(display) failed", "as written")
		XCTAssertEqual(sanitized("no handler for shell://reset-password?token=s3cret word#frag-ment"), "no handler for \(display)", "percent-decoded")
		XCTAssertEqual(sanitized("could not open \(display): denied"), "could not open \(display): denied", "already in the display form")
		XCTAssertEqual(sanitized("bad token 's3cret word' (s3cret%20word), fragment frag-ment"), "bad token '…' (…), fragment …", "a part quoted alone")
		XCTAssertEqual(sanitized("host reset-password is unknown"), "host reset-password is unknown", "what the display form shows may be quoted")

		// A placeholder filled the path and the host: the display form keeps the placeholder.
		let filled = try XCTUnwrap(URL(string: "shell://tenant-acme/reset/t0ken-value?step=2"))
		let template = HeadlessOpenURL.redacted("shell://${env:TENANT}/reset/${env:TOKEN}?step=${n}")
		XCTAssertEqual(template, "shell://${env:TENANT}/reset/${env:TOKEN}?step=…")
		XCTAssertEqual(
			HeadlessOpenURL.sanitized("headless-a could not open shell://tenant-acme/reset/t0ken-value?step=…: xcrun simctl openurl UDID shell://tenant-acme/reset/t0ken-value?step=2 failed: t0ken-value expired for tenant-acme", url: filled, display: template),
			"headless-a could not open \(template): xcrun simctl openurl UDID \(template) failed: … expired for …"
		)
	}

	// MARK: - The format

	func testAStepDecodesEncodesAndIsBuiltWithItsURL() throws {
		let decoded = try scenario(#"[ { "name": "reset link", "on": "a", "openURL": "shell://reset-password?token=${t}", "capture": { "t": "/route" } } ]"#, validated: false)
		let step = try XCTUnwrap(decoded.steps.first)
		XCTAssertEqual(step.openURL, "shell://reset-password?token=${t}")
		XCTAssertEqual(step, Step(name: "reset link", on: "a", openURL: "shell://reset-password?token=${t}", capture: ["t": "/route"]))
		XCTAssertNil(Step(goto: "home").openURL, "the 1.0.0 initializer builds a step without one")
		let encoded = try HeadlessCoding.makeEncoder().encode(decoded)
		XCTAssertEqual(try HeadlessCoding.makeDecoder().decode(Scenario.self, from: encoded), decoded)
		XCTAssertFalse(String(decoding: try HeadlessCoding.makeEncoder().encode(Step(goto: "home")), as: UTF8.self).contains("openURL"), "absent when not set")
	}

	func testAStepThatAlsoDoesSomethingElseOrNamesNoURLIsRejected() throws {
		func problems(_ steps: String) throws -> [String] {
			try scenario(steps, validated: false).problems(pointerShapes: true).map(\.message)
		}
		XCTAssertEqual(try problems(#"[ { "openURL": "counter://drawer", "goto": "drawer" } ]"#),
			["a step does at most one of goto, perform, wait, relaunch, openURL"])
		XCTAssertEqual(try problems(#"[ { "openURL": "drawer?token=s3cret" } ]"#), ["openURL is not a URL with a scheme: drawer?token=…"])
		XCTAssertEqual(try problems(#"[ { "openURL": "${link}" } ]"#), [], "filled in at run time: read then")
		XCTAssertEqual(try problems(#"[ { "openURL": "counter://drawer" } ]"#), [])
		XCTAssertThrowsError(try scenario(#"[ { "openURL": 3 } ]"#))
	}

	// MARK: - The run

	/// The step hands the launcher the resolved URL, on its installation, and answers with the
	/// screen as it is; the `wait` after it is what observes the link's effect.
	func testALinkReachesTheLauncherResolvedAndTheWaitAfterItSeesTheLanding() async throws {
		let launcher = LinkLauncher()
		launcher.delay = .milliseconds(30)
		let report = try await run(#"""
		[ { "capture": { "where": "/context/drawerOpen" } },
		  { "name": "link", "openURL": "counter://${env:TARGET}?from=${where}", "expect": [ { "route": "home" } ] },
		  { "wait": { "condition": "route", "arguments": { "route": "drawer" }, "timeout": 5 }, "expect": [ { "route": "drawer" } ] } ]
		"""#, launcher: launcher, environment: ["TARGET": "drawer"])
		XCTAssertTrue(report.passed, "\(report.failures)")
		XCTAssertEqual(launcher.opened, ["a counter://drawer?from=false"])
		XCTAssertEqual(report.steps.map(\.command), ["state", "openURL", "wait"])
		XCTAssertEqual(report.steps[1].route, "home", "the screen at the hand-over, before the app acted on the link")
		XCTAssertNil(report.steps[1].execution, "no handler ran: the adapter has no action for a link")
		XCTAssertEqual(launcher.sent, ["state", "state", "state", "wait"], "one read before the link to see the app answers, one after")
	}

	func testALauncherWithoutOpenURLFailsTheStepAsUnsupported() async throws {
		let report = try await run(#"[ { "openURL": "counter://drawer?token=s3cret" } ]"#, launcher: PlainLauncher())
		XCTAssertEqual(report.failures, [
			"steps[0]: openURL counter://drawer?token=… failed: this launcher cannot open a URL in an installation: openURL is not supported"
		])
	}

	/// Whatever fails, the link is printed without its query values: the launcher's own error
	/// carries the whole command line.
	func testAFailureNeverPrintsAQueryValue() async throws {
		let launcher = LinkLauncher()
		launcher.failure = SimctlFailed(description: "/usr/bin/xcrun simctl openurl UDID shell://reset-password?token=s3cret failed: An error was encountered processing the command")
		let report = try await run(#"[ { "openURL": "shell://reset-password?token=s3cret" } ]"#, launcher: launcher)
		XCTAssertEqual(report.failures, [
			"steps[0]: openURL shell://reset-password?token=… failed: /usr/bin/xcrun simctl openurl UDID shell://reset-password?token=… failed: An error was encountered processing the command"
		])
		let text = String(decoding: try HeadlessCoding.makeEncoder().encode(report), as: UTF8.self)
		XCTAssertFalse(text.contains("s3cret"), text)

		let unresolved = try await run(#"[ { "openURL": "${env:LINK}" } ]"#, launcher: launcher, environment: ["LINK": "reset-password?token=s3cret"])
		XCTAssertEqual(unresolved.failures, ["steps[0]: openURL: ${env:LINK} is not a URL with a scheme once its ${…} are filled in"])
	}

	/// A value a placeholder supplied is never printed, wherever in the link it stands: the link
	/// is named as the scenario writes it, and the launcher's error is cleared of it, decoded too.
	func testAValueAPlaceholderSuppliedIsNeverPrintedEvenOutsideTheQuery() async throws {
		let launcher = LinkLauncher()
		launcher.failure = SimctlFailed(description: "headless-a could not open shell://reset/s3cret%20token?user=…: /usr/bin/xcrun simctl openurl UDID shell://reset/s3cret%20token?user=ann-smith failed: no application handles shell://reset/s3cret token?user=ann-smith")
		let report = try await run(#"[ { "openURL": "shell://reset/${env:TOKEN}?user=${env:USER_ID}" } ]"#, launcher: launcher, environment: ["TOKEN": "s3cret%20token", "USER_ID": "ann-smith"])
		let shown = "shell://reset/${env:TOKEN}?user=…"
		XCTAssertEqual(report.failures, [
			"steps[0]: openURL \(shown) failed: headless-a could not open \(shown): /usr/bin/xcrun simctl openurl UDID \(shown) failed: no application handles \(shown)"
		])
		XCTAssertEqual(launcher.opened, ["a shell://reset/s3cret%20token?user=ann-smith"], "the launcher is handed the real link")
		let text = String(decoding: try HeadlessCoding.makeEncoder().encode(report), as: UTF8.self)
		XCTAssertFalse(text.contains("s3cret") || text.contains("ann-smith"), text)

		let dead = try await run(#"[ { "openURL": "shell://reset/${env:TOKEN}" } ]"#, launcher: DeadLauncher(), environment: ["TOKEN": "s3cret-token"])
		XCTAssertEqual(dead.failures, ["steps[0]: openURL shell://reset/${env:TOKEN}: 'a' did not answer, and a link is opened only in a running app: the connection is closed"])
	}

	/// The check before the link and the delivery are two steps. An app that goes away between
	/// them is not caught by the check: the read after the link is, by the driver that answered
	/// before, and the step fails saying what the link may have done.
	func testAnAppThatStopsAnsweringAfterTheLinkFailsTheStep() async throws {
		let launcher = DyingLauncher()
		let report = try await run(#"[ { "openURL": "counter://drawer?token=s3cret" }, { "expect": [ { "route": "home" } ] } ]"#, launcher: launcher)
		XCTAssertEqual(report.failures, [
			"steps[0]: openURL counter://drawer?token=…: 'a' stopped answering after the link was handed over; if the app had exited, the link started it again without headless mode: the connection is closed"
		])
		XCTAssertEqual(launcher.opened, 1, "the app answered before the link, so it was delivered")
		XCTAssertEqual(report.steps.count, 1, "and the run stops there")
	}

	/// A link is for a running app: one that does not answer is not sent it, since the link would
	/// start the app without headless mode.
	func testALinkIsNotDeliveredToAnAppThatDoesNotAnswer() async throws {
		let launcher = DeadLauncher()
		let report = try await run(#"[ { "openURL": "counter://drawer" } ]"#, launcher: launcher)
		XCTAssertEqual(report.failures, [
			"steps[0]: openURL counter://drawer: 'a' did not answer, and a link is opened only in a running app: the connection is closed"
		])
		XCTAssertEqual(launcher.opened, 0)
	}

	// MARK: - The lint

	func testTheLintWantsEveryPlaceholderInAURLCaptured() throws {
		let failures = HeadlessRouteLint(map: .empty).failures(in: try scenario(#"""
		[ { "openURL": "shell://reset-password?token=${token}" },
		  { "capture": { "token": "/state/token" } },
		  { "openURL": "shell://reset-password?token=${token}&host=${env:HOST}" } ]
		"""#))
		XCTAssertEqual(failures, ["steps[0]: '${token}' is never captured before this step"])
	}

	/// After a link the app may be anywhere: what the steps before it established no longer limits
	/// the steps after it, and the step's own `expect route` cannot be judged.
	func testAfterALinkTheAppMayBeOnAnyRoute() throws {
		let map = NavigationMap(routes: [
			RouteDeclaration(route: "list", summary: "", actions: [ActionSpec("open", summary: "", outcomes: [.route("detail")])]),
			RouteDeclaration(route: "detail", summary: "", actions: [ActionSpec("back", summary: "", outcomes: [.route("list")])]),
			RouteDeclaration(route: "reset", summary: "", actions: [ActionSpec("submit", summary: "", outcomes: [.route("list")])])
		])
		func failures(_ steps: String) throws -> [String] {
			HeadlessRouteLint(map: map).failures(in: try scenario(steps))
		}
		let onList = #"{ "wait": { "condition": "route", "arguments": { "route": "list" } } }"#
		XCTAssertEqual(try failures("[ \(onList), { \"perform\": { \"action\": \"submit\" } } ]"),
			["steps[1]: 'submit' is declared on reset, but this step can only start on list"], "without the link the lint knows where the app is")
		XCTAssertEqual(try failures(#"[ \#(onList), { "openURL": "app://reset?token=x" }, { "perform": { "action": "submit" } } ]"#), [])
		XCTAssertEqual(try failures(#"[ \#(onList), { "openURL": "app://reset?token=x", "expect": [ { "route": "reset" } ] } ]"#), [],
			"the link may land before the step answers")
		XCTAssertEqual(try failures(#"""
		[ \#(onList), { "openURL": "app://reset?token=x", "expect": [ { "route": "list" } ] }, { "perform": { "action": "submit" } } ]
		"""#), [], "and the screen at the hand-over is not where the link leaves the app")
		XCTAssertEqual(try failures(#"""
		[ { "openURL": "app://reset?token=x" }, { "wait": { "condition": "route", "arguments": { "route": "reset" } } },
		  { "perform": { "action": "open" } } ]
		"""#), ["steps[2]: 'open' is declared on list, but this step can only start on reset"], "the wait after the link narrows it again")
		XCTAssertEqual(try failures(#"[ { "openURL": "app://reset", "expect": [ { "route": "nowhere" } ] } ]"#).count, 1, "an undeclared route is still one")
	}
}
