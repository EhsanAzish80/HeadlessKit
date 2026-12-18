//
//  TransportTests.swift
//  HeadlessKitTests
//

#if canImport(Network)
import Darwin
import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessKitTransport

@MainActor
final class TransportTests: XCTestCase {

	private var app: CounterApp!
	private var server: HeadlessServer!
	private var directory: URL!

	override func setUp() async throws {
		app = CounterApp()
		directory = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessKitTests-\(UUID().uuidString)")
		server = makeServer()
	}

	override func tearDown() async throws {
		server.stop()
		try? FileManager.default.removeItem(at: directory) // Best-effort cleanup of a temp directory.
		server = nil
		app = nil
	}

	private func makeServer(handshakeTimeout: Duration = HeadlessServer.defaultHandshakeTimeout) -> HeadlessServer {
		HeadlessServer(
			session: HeadlessSession(application: app, pollInterval: .milliseconds(5)),
			endpointFile: directory.appendingPathComponent("endpoint.json"),
			handshakeTimeout: handshakeTimeout
		)
	}

	// MARK: - Client and server

	func testClientDrivesTheAppOverLoopback() async throws {
		let endpoint = try await server.start()
		XCTAssertEqual(endpoint.host, "127.0.0.1")
		XCTAssertNotEqual(endpoint.port, 0)

		let client = HeadlessClient(endpoint: endpoint)
		let hello = try await client.connect()
		XCTAssertEqual(hello.protocolVersion, HeadlessProtocol.version)
		XCTAssertEqual(hello.metadata["app"], "counter")

		let increment = try await client.send(.perform(action: "increment", arguments: ["by": 2]))
		XCTAssertEqual(increment.state, ["count": 2])
		let moved = try await client.send(.goto("drawer"))
		XCTAssertEqual(moved.route, "drawer")
		let refused = try await client.send(.goto("nowhere"))
		XCTAssertEqual(refused.error?.code, .invalidArgument, "an app-level error is a response, not a thrown error")
		let unreachable = try await client.send(.goto("about"))
		XCTAssertEqual(unreachable.error?.code, .unreachable, "a declared route no action here leads to")
		let declared = await client.declaredRoutes()
		XCTAssertEqual(declared, CounterApp.declaredMap.routeNames, "the client keeps the routes from the hello")
		await client.close()
		XCTAssertEqual(app.count, 2)
	}

	func testConcurrentStartsShareOneListener() async throws {
		let server: HeadlessServer = self.server
		async let first = server.start()
		async let second = server.start()
		let (a, b) = try await (first, second)
		XCTAssertEqual(a, b)
	}

	func testConcurrentConnectsOpenOneConnection() async throws {
		let endpoint = try await server.start()
		let client = HeadlessClient(endpoint: endpoint)
		async let first = client.connect()
		async let second = client.connect()
		let (a, b) = try await (first, second)
		XCTAssertEqual(a, b)
		_ = try await client.send(.state)
		XCTAssertEqual(server.connectionCount, 1)
		await client.close()
	}

	func testATimedOutClientReportsATimeoutAndRecovers() async throws {
		let endpoint = try await server.start()
		let client = HeadlessClient(endpoint: endpoint, requestTimeout: .milliseconds(200))
		do {
			_ = try await client.send(.wait(condition: "count-at-least", arguments: ["value": 1], timeout: 0.5))
			XCTFail("the request outlived the client's timeout")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .timeout, "\(error)")
		}
		// The timed-out client closed its connection, which gave up the controller slot at once:
		// the app is still finishing the abandoned wait, and the next request queues
		// behind it and may itself time out once. Each timeout closes again, so it is never `busy`.
		var recovered: Response?
		for _ in 0..<20 where recovered == nil {
			do {
				recovered = try await client.send(.state)
			} catch let error as HeadlessTransportError {
				XCTAssertEqual(error.kind, .timeout, "only a timeout is expected while the app catches up: \(error)")
			}
		}
		XCTAssertEqual(recovered?.route, "home")
		await client.close()
	}

	/// One command's own limit replaces the client's for that command only, and bounds the
	/// handshake of the reconnect it may need.
	func testACommandsOwnTimeoutReplacesTheClientsForThatCommand() async throws {
		let endpoint = try await server.start()
		let client = HeadlessClient(endpoint: endpoint, requestTimeout: .seconds(30))
		let clock = ContinuousClock()
		let started = clock.now
		do {
			_ = try await client.send(.wait(condition: "count-at-least", arguments: ["value": 1], timeout: 1), timeout: .milliseconds(200))
			XCTFail("the request outlived its own timeout")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .timeout, "\(error)")
			XCTAssertEqual(error.message, "no answer within 0.2 seconds")
		}
		XCTAssertLessThan(clock.now - started, .seconds(10), "its own limit, not the client's 30 s")
		// The next command reconnects, and waits as long as the client says: the abandoned wait
		// ends in the app first.
		let recovered = try await client.send(.state)
		XCTAssertEqual(recovered.route, "home")
		let answered = try await client.send(.state, timeout: .seconds(5))
		XCTAssertEqual(answered.route, "home", "a command answered within its limit is as any other")
		await client.close()
	}

	// MARK: - A peer that goes silent

	/// The limit covers the write as well: a peer that stopped reading takes what fits its
	/// buffers and no more, and a request larger than that would otherwise wait for ever.
	func testARequestAPeerDoesNotReadTimesOutWhileSending() async throws {
		let peer = try await SilentPeer(.afterTheHello, hello: HeadlessSession(application: app).serverHello)
		defer { peer.stop() }
		let client = HeadlessClient(endpoint: peer.endpoint, requestTimeout: .seconds(30))
		try await client.connect()
		let clock = ContinuousClock()
		let started = clock.now
		do {
			// Far more than a loopback socket buffers for a peer that reads nothing.
			_ = try await client.send(.perform(action: "rename", arguments: ["name": .string(String(repeating: "x", count: 64 * 1024 * 1024))]), timeout: .milliseconds(300))
			XCTFail("a request nobody read was answered")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .timeout, "\(error)")
			XCTAssertEqual(error.phase, .sending, "the write itself was what did not end: \(error)")
		}
		XCTAssertLessThan(clock.now - started, .seconds(10), "its own limit, not the client's 30 s")
		// A small request is written whole, and it is the response that does not come.
		do {
			_ = try await client.send(.state, timeout: .milliseconds(300))
			XCTFail("a silent peer answered")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.phase, .response, "\(error)")
		}
		await client.close()
	}

	func testAQueuedCommandExpiresWithoutRunningOrInterruptingThePreviousCommand() async throws {
		let app = try XCTUnwrap(app)
		// Hold the first increment in settle until the queued command returns.
		server = HeadlessServer(session: HeadlessSession(application: app) {
			_ = try await HeadlessWait.until(timeout: .seconds(3)) { app.count >= 2 }
		})
		let client = HeadlessClient(endpoint: try await server.start())
		let first = Task { try await client.send(.perform(action: "increment", arguments: [:])) }
		let started = try await HeadlessWait.until(timeout: .seconds(2)) { app.count == 1 }
		XCTAssertTrue(started)
		do {
			_ = try await client.send(.perform(action: "increment", arguments: ["by": 10]), deadline: .now + .milliseconds(100))
			XCTFail("sent an expired command")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .timeout)
			XCTAssertEqual(error.phase, .sending)
			XCTAssertTrue(error.message.contains("nothing was sent"), "\(error)")
		}
		app.count += 1
		let previous = try await first.value
		XCTAssertEqual(previous.state, ["count": 2], "the queued request timed out before the first finished")
		let next = try await client.send(.state, deadline: .now + .seconds(2))
		XCTAssertEqual(next.state, ["count": 2], "the expired increment never ran")
		await client.close()
	}

	/// `send(_:deadline:)` has one budget for the whole exchange. With `send(_:timeout:)` each wait
	/// has the limit anew: a hello that takes most of it and a response that never comes take
	/// nearly twice it.
	func testADeadlineBoundsTheHandshakeAndTheResponseTogether() async throws {
		let peer = try await SilentPeer(.afterTheHello, hello: HeadlessSession(application: app).serverHello, helloDelay: .milliseconds(600))
		defer { peer.stop() }
		let client = HeadlessClient(endpoint: peer.endpoint, requestTimeout: .seconds(30))
		let clock = ContinuousClock()
		var started = clock.now
		do {
			_ = try await client.send(.state, deadline: clock.now + .milliseconds(1000))
			XCTFail("a silent peer answered")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .timeout, "\(error)")
			XCTAssertEqual(error.phase, .response, "the hello came in time; the answer did not: \(error)")
		}
		XCTAssertLessThan(clock.now - started, .milliseconds(1400), "one second in all, the 0.6 s of the handshake included")
		// The same with a limit per wait: the response has its own second after the hello's 0.6 s.
		started = clock.now
		do {
			_ = try await client.send(.state, timeout: .milliseconds(1000))
			XCTFail("a silent peer answered")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.phase, .response, "\(error)")
		}
		XCTAssertGreaterThan(clock.now - started, .milliseconds(1500))
		// A deadline that has passed sends nothing, and one that passes during the hello says so.
		do {
			_ = try await client.send(.state, deadline: clock.now - .seconds(1))
			XCTFail("sent after its deadline")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .timeout, "\(error)")
		}
		do {
			_ = try await client.send(.state, deadline: clock.now + .milliseconds(200))
			XCTFail("a silent peer answered")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.phase, .handshake, "\(error)")
		}
		await client.close()
	}

	/// A peer that accepts and never answers the hello: `connect(timeout:)` and a command's own
	/// limit both end the handshake, and say that is where it stopped.
	func testAHelloNobodyAnswersTimesOutInTheHandshake() async throws {
		let peer = try await SilentPeer(.atTheHello, hello: HeadlessSession(application: app).serverHello)
		defer { peer.stop() }
		let client = HeadlessClient(endpoint: peer.endpoint, requestTimeout: .seconds(30))
		let clock = ContinuousClock()
		let started = clock.now
		for attempt in ["connect", "send"] {
			do {
				if attempt == "connect" {
					try await client.connect(timeout: .milliseconds(300))
				} else {
					_ = try await client.send(.state, timeout: .milliseconds(300))
				}
				XCTFail("\(attempt): a hello nobody answered was answered")
			} catch let error as HeadlessTransportError {
				XCTAssertEqual(error.kind, .timeout, "\(attempt): \(error)")
				XCTAssertEqual(error.phase, .handshake, "\(attempt): \(error)")
			}
		}
		XCTAssertLessThan(clock.now - started, .seconds(10), "the limits given, not the client's 30 s")
		await client.close()
	}

	/// A limit that is not above zero is refused before anything is sent, and other errors name
	/// no phase.
	func testALimitThatCannotBeMetSendsNothing() async throws {
		let endpoint = try await server.start()
		let client = HeadlessClient(endpoint: endpoint)
		for limit in [Duration.zero, .seconds(-1)] {
			do {
				_ = try await client.send(.state, timeout: limit)
				XCTFail("\(limit) was met")
			} catch let error as HeadlessTransportError {
				XCTAssertEqual(error.kind, .timeout)
				XCTAssertTrue(error.message.contains("cannot be met; nothing was sent"), "\(error)")
			}
			do {
				try await client.connect(timeout: limit)
				XCTFail("\(limit) was met")
			} catch let error as HeadlessTransportError {
				XCTAssertEqual(error.kind, .timeout)
			}
		}
		XCTAssertEqual(server.connectionCount, 0, "nothing connected")
		XCTAssertNil(HeadlessTransportError(.closed, "gone").phase)
		let answered = try await client.send(.state, timeout: .seconds(5))
		XCTAssertEqual(answered.route, "home")
		await client.close()
	}

	/// Strict wire types: text for a typed parameter is refused on the wire, before the
	/// handler runs; converting `k=v` is the command line's job.
	func testAStringForATypedParameterIsRejectedOnTheWire() async throws {
		let endpoint = try await server.start()
		let lines = try await RawSocket.exchange(port: endpoint.port, send: [
			#"{"hello":{"protocolVersion":1,"token":"\#(endpoint.token)"}}"#,
			#"{"id":"1","command":"perform","action":"increment","arguments":{"by":"2"}}"#,
			#"{"id":"2","command":"perform","action":"rename","arguments":{"name":"n","loud":"true"}}"#,
			#"{"id":"3","command":"perform","action":"increment","arguments":{"by":2}}"#
		], expectLines: 4)
		let decoder = HeadlessCoding.makeDecoder()
		let integer = try decoder.decode(Response.self, from: Data(lines[1].utf8))
		XCTAssertEqual(integer.error?.code, .invalidArgument, lines[1])
		let boolean = try decoder.decode(Response.self, from: Data(lines[2].utf8))
		XCTAssertEqual(boolean.error?.code, .invalidArgument, lines[2])
		let native = try decoder.decode(Response.self, from: Data(lines[3].utf8))
		XCTAssertTrue(native.ok, lines[3])
		XCTAssertEqual(app.count, 2, "only the natively typed request ran")
	}

	// MARK: - One controller

	func testASecondHelloIsBusyWhileAClientIsConnected() async throws {
		let endpoint = try await server.start()
		let first = HeadlessClient(endpoint: endpoint)
		try await first.connect()
		let second = HeadlessClient(endpoint: endpoint)
		do {
			try await second.connect()
			XCTFail("a second client connected while the first drives the app")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .handshakeRejected, "\(error)")
			XCTAssertTrue(error.message.hasPrefix("busy:"), error.message)
		}
		let answer = try await first.send(.perform(action: "increment", arguments: [:]))
		XCTAssertTrue(answer.ok, "the controller keeps working")
		XCTAssertEqual(app.count, 1)
		try await Self.eventually { self.server.connectionCount == 1 }
		await first.close()
	}

	func testTheBusyErrorLineIsOnTheWireAndTheConnectionCloses() async throws {
		let endpoint = try await server.start()
		let first = HeadlessClient(endpoint: endpoint)
		try await first.connect()
		let lines = try await RawSocket.exchange(port: endpoint.port, send: [
			#"{"hello":{"protocolVersion":1,"token":"\#(endpoint.token)"}}"#,
			#"{"id":"1","command":"perform","action":"increment"}"#
		], expectLines: 1, readUntilClosed: true)
		XCTAssertEqual(lines.count, 1, "nothing after the refused hello is answered: \(lines)")
		let error = try HeadlessCoding.makeDecoder().decode(JSONValue.self, from: Data(lines[0].utf8))
		XCTAssertEqual(error.value(at: "/error/code"), "busy")
		XCTAssertEqual(app.count, 0)
		await first.close()
	}

	func testAWrongTokenIsUnauthorizedEvenWhileBusy() async throws {
		let endpoint = try await server.start()
		let first = HeadlessClient(endpoint: endpoint)
		try await first.connect()
		let intruder = HeadlessClient(endpoint: HeadlessEndpoint(port: endpoint.port, token: "wrong"))
		do {
			try await intruder.connect()
			XCTFail("connected with a wrong token")
		} catch let error as HeadlessTransportError {
			XCTAssertTrue(error.message.hasPrefix("unauthorized:"), "a peer without the token learns nothing: \(error.message)")
		}
		await first.close()
	}

	func testAConnectionWithoutAHelloDoesNotHoldTheSlot() async throws {
		let endpoint = try await server.start()
		let silent = try RawSocket.open(port: endpoint.port)
		defer { Darwin.close(silent) }
		try await Self.eventually { self.server.connectionCount == 1 }
		let client = HeadlessClient(endpoint: endpoint)
		try await client.connect()
		let answer = try await client.send(.state)
		XCTAssertTrue(answer.ok)
		await client.close()
	}

	func testClosingTheControllerFreesTheSlotAtOnce() async throws {
		let endpoint = try await server.start()
		// Closed and replaced with no delay, repeatedly: the worst case of `up` followed by `exec`.
		for round in 0..<20 {
			let client = HeadlessClient(endpoint: endpoint)
			do {
				try await client.connect()
			} catch {
				XCTFail("round \(round): the previous controller's close did not free the slot: \(error)")
			}
			await client.close()
		}
	}

	func testAControllerMidWaitHoldsTheSlotUntilItDisconnects() async throws {
		let endpoint = try await server.start()
		let waiter = HeadlessClient(endpoint: endpoint, requestTimeout: .seconds(5))
		try await waiter.connect()
		let wait = Task { try await waiter.send(.wait(condition: "count-at-least", arguments: ["value": 1], timeout: 0.3)) }
		let other = HeadlessClient(endpoint: endpoint)
		do {
			try await other.connect()
			XCTFail("connected while another client's wait is running on an open connection")
		} catch let error as HeadlessTransportError {
			XCTAssertTrue(error.message.hasPrefix("busy:"), error.message)
		}
		let answered = try await wait.value
		XCTAssertEqual(answered.error?.code, .timeout, "the wait itself answers on the open connection")
		do {
			try await other.connect()
			XCTFail("an open, idle controller still holds the slot")
		} catch let error as HeadlessTransportError {
			XCTAssertTrue(error.message.hasPrefix("busy:"), error.message)
		}
		await waiter.close()
		try await other.connect()
		await other.close()
	}

	func testAClientThatTimedOutAndDisconnectedFreesTheSlotPromptly() async throws {
		let endpoint = try await server.start()
		let impatient = HeadlessClient(endpoint: endpoint, requestTimeout: .milliseconds(100))
		let started = ContinuousClock.now
		do {
			_ = try await impatient.send(.wait(condition: "count-at-least", arguments: ["value": 1], timeout: 1))
			XCTFail("the request outlived the client's timeout")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .timeout, "\(error)")
		}
		// The timeout dropped the connection while the abandoned wait still runs in the app. The slot
		// is free as soon as the server sees the close, long before that wait ends: a drop sends no
		// goodbye to wait for, so the next hello may arrive a moment before the close is processed.
		let next = HeadlessClient(endpoint: endpoint, requestTimeout: .seconds(5))
		var connected = false
		while connected == false, ContinuousClock.now - started < .milliseconds(500) {
			do {
				try await next.connect()
				connected = true
			} catch let error as HeadlessTransportError where error.message.hasPrefix("busy:") {
				try await Task.sleep(for: .milliseconds(10))
			}
		}
		XCTAssertTrue(connected, "the slot was still held half-way through the abandoned wait")
		let answer = try await next.send(.state)
		XCTAssertTrue(answer.ok, "answered once the abandoned wait ends")
		await next.close()
	}

	/// Requests a client sent before it stopped sending run before the next controller's, even though
	/// its end of stream freed the slot while they were still queued.
	func testAPipelinedClientsRequestsRunBeforeTheNextControllers() async throws {
		let endpoint = try await server.start()
		let pipelined = Task.detached {
			try await RawSocket.exchange(port: endpoint.port, send: [
				#"{"hello":{"protocolVersion":1,"token":"\#(endpoint.token)"}}"#,
				#"{"id":"1","command":"wait","condition":"count-at-least","arguments":{"value":1},"timeout":0.3}"#,
				#"{"id":"2","command":"perform","action":"increment"}"#
			], expectLines: 3, halfClose: true)
		}
		// Admitted once the first client's end of stream arrived, which is after both its requests.
		let next = HeadlessClient(endpoint: endpoint, requestTimeout: .seconds(5))
		var connected = false
		for _ in 0..<200 where connected == false {
			do {
				try await next.connect()
				connected = true
			} catch let error as HeadlessTransportError where error.message.hasPrefix("busy:") {
				try await Task.sleep(for: .milliseconds(5))
			}
		}
		XCTAssertTrue(connected)
		let state = try await next.send(.state)
		XCTAssertEqual(state.state, ["count": 1], "the first client's increment ran before this request")
		let lines = try await pipelined.value
		XCTAssertTrue(lines[2].contains(#""ok":true"#), lines[2])
		await next.close()
	}

	/// Polls `condition` on the main actor for up to two seconds.
	private static func eventually(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
		for _ in 0..<200 {
			if condition() { return }
			try await Task.sleep(for: .milliseconds(10))
		}
		XCTFail("condition never held", file: file, line: line)
	}

	func testTheEndpointFileIsPublishedPrivatelyAndRemovedOnStop() async throws {
		let file = directory.appendingPathComponent("endpoint.json")
		let endpoint = try await server.start()
		XCTAssertEqual(try HeadlessEndpoint.read(from: file), endpoint)
		let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
		XCTAssertEqual(permissions?.intValue, 0o600)
		let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
		XCTAssertEqual(leftovers, ["endpoint.json"], "no staging file is left behind")
		server.stop()
		XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
	}

	func testAWrongTokenIsRejected() async throws {
		let endpoint = try await server.start()
		let client = HeadlessClient(endpoint: HeadlessEndpoint(port: endpoint.port, token: "wrong"))
		do {
			try await client.connect()
			XCTFail("connected with a wrong token")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .handshakeRejected)
			XCTAssertTrue(error.message.contains("unauthorized"), error.message)
		}
		XCTAssertEqual(app.count, 0)
	}

	func testConnectingToNothingSaysNotRunning() async throws {
		let endpoint = try await server.start()
		server.stop()
		let client = HeadlessClient(endpoint: endpoint)
		do {
			try await client.connect()
			XCTFail("connected to a stopped server")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .notRunning, "\(error)")
		}
	}

	// MARK: - The wire, independently of the client

	func testRawProtocol() async throws {
		let endpoint = try await server.start()
		let lines = try await RawSocket.exchange(port: endpoint.port, send: [
			#"{"hello":{"protocolVersion":1,"token":"\#(endpoint.token)"}}"#,
			#"{"id":"7","command":"teleport"}"#,
			#"{"id":"8","command":"state"}"#,
			#"{"#
		], expectLines: 4)
		let decoder = HeadlessCoding.makeDecoder()
		XCTAssertNotNil(try decoder.decode(JSONValue.self, from: Data(lines[0].utf8)).value(at: "/hello/metadata"))
		let unknown = try decoder.decode(Response.self, from: Data(lines[1].utf8))
		XCTAssertEqual(unknown.id, "7", "the id is echoed")
		XCTAssertEqual(unknown.error?.code, .unknownCommand)
		let state = try decoder.decode(Response.self, from: Data(lines[2].utf8))
		XCTAssertEqual(state.id, "8")
		XCTAssertTrue(state.ok)
		let malformed = try decoder.decode(Response.self, from: Data(lines[3].utf8))
		XCTAssertEqual(malformed.error?.code, .malformedRequest)
	}

	func testAClientThatStopsSendingStillGetsItsAnswers() async throws {
		let endpoint = try await server.start()
		// `printf 'hello\nrequest\n' | nc` shape: everything, then end-of-stream at once.
		let lines = try await RawSocket.exchange(port: endpoint.port, send: [
			#"{"hello":{"protocolVersion":1,"token":"\#(endpoint.token)"}}"#,
			#"{"id":"1","command":"perform","action":"increment-slowly"}"#,
			#"{"id":"2","command":"state"}"#
		], expectLines: 3, halfClose: true)
		let last = try HeadlessCoding.makeDecoder().decode(Response.self, from: Data(lines[2].utf8))
		XCTAssertEqual(last.id, "2")
		XCTAssertEqual(last.state, ["count": 1])
	}

	func testTheFirstLineMustBeAHelloWithTheRightVersion() async throws {
		let endpoint = try await server.start()
		let noHello = try await RawSocket.exchange(port: endpoint.port, send: [#"{"id":"1","command":"state"}"#], expectLines: 1)
		XCTAssertTrue(noHello[0].contains("malformedRequest"), noHello[0])
		let oldVersion = try await RawSocket.exchange(
			port: endpoint.port,
			send: [#"{"hello":{"protocolVersion":0,"token":"\#(endpoint.token)"}}"#],
			expectLines: 1
		)
		XCTAssertTrue(oldVersion[0].contains("protocolMismatch"), oldVersion[0])
	}

	func testNothingAfterARejectedHelloIsAnswered() async throws {
		let endpoint = try await server.start()
		let lines = try await RawSocket.exchange(port: endpoint.port, send: [
			#"{"hello":{"protocolVersion":1,"token":"wrong"}}"#,
			#"{"id":"1","command":"perform","action":"increment"}"#,
			#"{"id":"2","command":"state"}"#
		], expectLines: 1, readUntilClosed: true)
		XCTAssertEqual(lines.count, 1, "\(lines)")
		XCTAssertTrue(lines[0].contains("unauthorized"), lines[0])
		XCTAssertEqual(app.count, 0)
	}

	func testASilentConnectionIsClosedAfterTheHandshakeTimeout() async throws {
		server.stop()
		server = makeServer(handshakeTimeout: .milliseconds(100))
		let endpoint = try await server.start()
		let lines = try await RawSocket.exchange(port: endpoint.port, send: [], expectLines: 1, readUntilClosed: true)
		XCTAssertEqual(lines.count, 1, "\(lines)")
		XCTAssertTrue(lines[0].contains("unauthorized"), lines[0])
		XCTAssertEqual(server.connectionCount, 0)
	}

	// MARK: - Framing

	func testLineBufferSplitsAcrossChunksAndStripsCarriageReturns() throws {
		var buffer = LineBuffer()
		XCTAssertEqual(try buffer.append(Data("{\"a\"".utf8)), [])
		XCTAssertEqual(try buffer.append(Data(":1}\r\n\n{\"b\":2}\n{".utf8)), [Data("{\"a\":1}".utf8), Data("{\"b\":2}".utf8)])
	}

	func testLineBufferRefusesAnEndlessLine() {
		var buffer = LineBuffer()
		XCTAssertThrowsError(try buffer.append(Data(count: LineBuffer.maximumLineLength + 1)))
	}

	func testLineLimitIsIndependentOfChunkAndTerminatorBoundaries() throws {
		let payload = Data(repeating: 65, count: LineBuffer.maximumLineLength)
		for terminator in [Data([10]), Data([13, 10])] {
			var buffer = LineBuffer()
			XCTAssertEqual(try buffer.append(payload + terminator.dropLast()), [])
			XCTAssertEqual(try buffer.append(Data([10])), [payload])
			XCTAssertEqual(try buffer.append(payload), [])
			XCTAssertThrowsError(try buffer.append(Data([65]) + terminator))
		}
		var buffer = LineBuffer()
		XCTAssertThrowsError(try buffer.append(Data("ok\n".utf8) + payload + Data([65, 10])))
	}
}

/// A blocking BSD-socket client, independent of the code under test, for asserting the wire format.
private enum RawSocket {

	struct Failure: Error, CustomStringConvertible {
		let description: String
	}

	/// Opens a connection and returns its descriptor without sending anything; the caller closes it.
	static func open(port: UInt16) throws -> Int32 {
		let descriptor = socket(AF_INET, SOCK_STREAM, 0)
		guard descriptor >= 0 else { throw Failure(description: "socket failed") }
		var address = sockaddr_in()
		address.sin_family = sa_family_t(AF_INET)
		address.sin_port = port.bigEndian
		address.sin_addr.s_addr = inet_addr("127.0.0.1")
		let connected = withUnsafePointer(to: &address) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
			}
		}
		guard connected == 0 else {
			Darwin.close(descriptor)
			throw Failure(description: "connect failed")
		}
		return descriptor
	}

	/// Sends `lines`, then reads until `expectLines` lines arrived — or, with `readUntilClosed`,
	/// until the server closes the connection.
	static func exchange(
		port: UInt16,
		send lines: [String],
		expectLines count: Int,
		halfClose: Bool = false,
		readUntilClosed: Bool = false
	) async throws -> [String] {
		try await Task.detached {
			let descriptor = socket(AF_INET, SOCK_STREAM, 0)
			guard descriptor >= 0 else { throw Failure(description: "socket failed") }
			defer { close(descriptor) }
			var timeout = timeval(tv_sec: 5, tv_usec: 0)
			setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
			var address = sockaddr_in()
			address.sin_family = sa_family_t(AF_INET)
			address.sin_port = port.bigEndian
			address.sin_addr.s_addr = inet_addr("127.0.0.1")
			let connected = withUnsafePointer(to: &address) {
				$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
					connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
				}
			}
			guard connected == 0 else { throw Failure(description: "connect failed") }
			if lines.isEmpty == false {
				let payload = Array((lines.joined(separator: "\n") + "\n").utf8)
				guard write(descriptor, payload, payload.count) == payload.count else { throw Failure(description: "write failed") }
			}
			if halfClose {
				shutdown(descriptor, SHUT_WR)
			}
			var received = Data()
			var chunk = [UInt8](repeating: 0, count: 4096)
			while readUntilClosed || received.filter({ $0 == 0x0A }).count < count {
				let read = recv(descriptor, &chunk, chunk.count, 0)
				guard read > 0 else { break }
				received.append(contentsOf: chunk[0..<read])
			}
			let text = String(bytes: received, encoding: .utf8) ?? ""
			let result = text.split(separator: "\n").map(String.init)
			guard result.count >= count else { throw Failure(description: "expected \(count) lines, got: \(text)") }
			return result
		}.value
	}
}
#endif
