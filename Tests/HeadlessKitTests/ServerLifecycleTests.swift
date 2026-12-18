//
//  ServerLifecycleTests.swift
//  HeadlessKitTests
//

#if canImport(Network)
import Foundation
import HeadlessKit
@testable import HeadlessKitTransport
import Network
import XCTest

/// `HeadlessServer` around its listener: a stop during startup, and a listener that ends after it
/// was ready. Every wait is bounded, so a regression fails by timeout instead of hanging the suite.
@MainActor
final class ServerLifecycleTests: XCTestCase {

	private var directory: URL!
	private var server: HeadlessServer!
	private var terminations: [String] = []

	override func setUp() async throws {
		directory = FileManager.default.temporaryDirectory.appendingPathComponent("HeadlessKitLifecycle-\(UUID().uuidString)")
		terminations = []
		server = HeadlessServer(
			session: HeadlessSession(application: CounterApp()),
			endpointFile: endpointFile,
			onTermination: { [unowned self] error in terminations.append("\(error)") }
		)
	}

	override func tearDown() async throws {
		server.stop()
		try? FileManager.default.removeItem(at: directory) // Best-effort cleanup of a temp directory.
		server = nil
	}

	private var endpointFile: URL { directory.appendingPathComponent("endpoint.json") }

	/// Starts the server in an unstructured task and reports its outcome, or nil if it never ended.
	private func startOutcome(timeout: TimeInterval = 5) async -> Result<HeadlessEndpoint, Error>? {
		let ended = expectation(description: "start() returned or threw")
		var outcome: Result<HeadlessEndpoint, Error>?
		let server: HeadlessServer = self.server
		Task { @MainActor in
			do {
				outcome = .success(try await server.start())
			} catch {
				outcome = .failure(error)
			}
			ended.fulfill()
		}
		await fulfillment(of: [ended], timeout: timeout)
		return outcome
	}

	// MARK: - Listener startup

	func testWaitingBeforeReadinessAllowsTheListenerToRecover() async throws {
		server.startListener = { [unowned self] listener in
			server.listenerStateChanged(.waiting(.posix(.ENETDOWN)), port: nil)
			XCTAssertNil(server.endpoint)
			listener.start(queue: .main)
		}

		let outcome = await startOutcome()
		let endpoint = try XCTUnwrap(outcome).get()
		let client = HeadlessClient(endpoint: endpoint)
		try await client.connect()
		await client.close()
		XCTAssertEqual(terminations, [])
	}

	func testWaitingPreservesTheSubsequentFailureOrCancellation() async throws {
		for state in [NWListener.State.failed(.posix(.EADDRINUSE)), .cancelled] {
			server.startListener = { [unowned self] _ in
				server.listenerStateChanged(.waiting(.posix(.ENETDOWN)), port: nil)
				server.listenerStateChanged(state, port: nil)
			}
			guard case .failure(let error) = await startOutcome() else {
				return XCTFail("the terminal state must fail the start")
			}
			if case .failed(let cause) = state {
				XCTAssertEqual(error as? NWError, cause)
			} else {
				XCTAssertEqual((error as? HeadlessTransportError)?.kind, .closed)
			}
			XCTAssertNil(server.endpoint)
			XCTAssertEqual(terminations, [])
		}
	}

	func testPersistentWaitingTimesOutWithoutPublishingAndAllowsANewStart() async throws {
		let start = server.startListener
		server.readinessTimeout = .milliseconds(50)
		server.startListener = { [unowned self] _ in
			server.listenerStateChanged(.waiting(.posix(.ENETDOWN)), port: nil)
		}

		guard case .failure(let error) = await startOutcome() else {
			return XCTFail("a listener that never becomes ready must time out")
		}
		XCTAssertEqual((error as? HeadlessTransportError)?.kind, .timeout)
		XCTAssertNil(server.endpoint)
		XCTAssertFalse(FileManager.default.fileExists(atPath: endpointFile.path))
		XCTAssertEqual(terminations, [])

		server.startListener = start
		server.readinessTimeout = .seconds(2)
		let outcome = await startOutcome()
		_ = try XCTUnwrap(outcome).get()
	}

	func testStopWhileAwaitingReadinessMakesStartThrow() async throws {
		server.startListener = { [unowned self] listener in
			listener.start(queue: .main)
			server.listenerStateChanged(.waiting(.posix(.ENETDOWN)), port: nil)
			server.stop()
		}

		let outcome = await startOutcome()

		guard case .failure(let error) = outcome else {
			return XCTFail("start() must throw when stopped while awaiting readiness, got \(String(describing: outcome))")
		}
		XCTAssertEqual((error as? HeadlessTransportError)?.kind, .closed, "\(error)")
		XCTAssertNil(server.endpoint)
		XCTAssertFalse(FileManager.default.fileExists(atPath: endpointFile.path), "nothing is published")
	}

	func testAStartCancelledAfterReadinessPublishesNothing() async throws {
		let server: HeadlessServer = self.server
		let attempt = Task { @MainActor in
			withUnsafeCurrentTask { $0?.cancel() }
			return try server.finishStarting(port: 4242)
		}

		do {
			_ = try await attempt.value
			XCTFail("a cancelled start must not publish")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .closed)
		}
		XCTAssertNil(server.endpoint)
		XCTAssertFalse(FileManager.default.fileExists(atPath: endpointFile.path))
	}

	func testAStopRightAfterStartBeginsNeverHangs() async throws {
		// Smoke test over several interleavings; the deterministic cases are above.
		for yields in 0..<6 {
			let fresh = HeadlessServer(session: HeadlessSession(application: CounterApp()), endpointFile: endpointFile)
			let ended = expectation(description: "start ended after \(yields) yields")
			Task { @MainActor in
				_ = try? await fresh.start()
				ended.fulfill()
			}
			for _ in 0..<yields { await Task.yield() }
			fresh.stop()
			await fulfillment(of: [ended], timeout: 5)
			fresh.stop()
			XCTAssertFalse(FileManager.default.fileExists(atPath: endpointFile.path), "after \(yields) yields")
		}
	}

	func testAStopAfterPublishingButBeforeStartResumesMakesStartThrow() async throws {
		// The listener is published and the inner start has finished, but the caller of `start()` has
		// not resumed yet: a `stop()` in that window must not hand it a dead endpoint. Interleavings
		// vary, so every round asserts the contract: once stopped, a start never returns success.
		for _ in 0..<20 {
			let fresh = HeadlessServer(session: HeadlessSession(application: CounterApp()), endpointFile: endpointFile)
			let ended = expectation(description: "start ended")
			var returned: HeadlessEndpoint?
			Task { @MainActor in
				returned = try? await fresh.start()
				ended.fulfill()
			}
			while fresh.endpoint == nil, returned == nil {
				await Task.yield()
			}
			let stoppedBeforeReturn = returned == nil
			fresh.stop()
			await fulfillment(of: [ended], timeout: 5)
			if stoppedBeforeReturn {
				XCTAssertNil(returned, "start() returned an endpoint the server had already stopped serving")
			}
		}
	}

	// MARK: - A listener that ends after it was ready

	func testAListenerThatFailsAfterReadinessStopsTheServerOnce() async throws {
		let endpoint = try await server.start()
		XCTAssertTrue(FileManager.default.fileExists(atPath: endpointFile.path))
		let client = HeadlessClient(endpoint: endpoint)
		try await client.connect()

		server.listenerStateChanged(.failed(.posix(.ENETDOWN)), port: nil)

		XCTAssertEqual(terminations.count, 1, "\(terminations)")
		XCTAssertNil(server.endpoint)
		XCTAssertEqual(server.connectionCount, 0, "connections are closed")
		XCTAssertFalse(FileManager.default.fileExists(atPath: endpointFile.path), "the endpoint file is removed")

		server.listenerStateChanged(.failed(.posix(.ENETDOWN)), port: nil)
		server.listenerStateChanged(.cancelled, port: nil)
		XCTAssertEqual(terminations.count, 1, "reported once")
		await client.close()
	}

	func testASystemCancellationAfterReadinessIsTerminal() async throws {
		try await server.start()

		server.listenerStateChanged(.cancelled, port: nil)

		XCTAssertEqual(terminations.count, 1)
		XCTAssertFalse(FileManager.default.fileExists(atPath: endpointFile.path))
	}

	func testWaitingAfterReadinessIsNotTerminal() async throws {
		let endpoint = try await server.start()

		server.listenerStateChanged(.waiting(.posix(.ENETDOWN)), port: nil)

		XCTAssertEqual(terminations, [])
		XCTAssertEqual(server.endpoint, endpoint)
		XCTAssertTrue(FileManager.default.fileExists(atPath: endpointFile.path))
	}

	func testStopIsNotATermination() async throws {
		try await server.start()

		server.stop()

		XCTAssertEqual(terminations, [], "onTermination is for a listener that ended on its own")
	}

	func testAnEndpointFileUnderAnOrdinaryFileFailsTheStartWithoutTrapping() async throws {
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let blocker = directory.appendingPathComponent("not-a-directory")
		XCTAssertTrue(FileManager.default.createFile(atPath: blocker.path, contents: Data()))
		server = HeadlessServer(
			session: HeadlessSession(application: CounterApp()),
			endpointFile: blocker.appendingPathComponent("endpoint.json")
		)

		let outcome = await startOutcome()

		guard case .failure = outcome else {
			return XCTFail("publishing under an ordinary file must fail, got \(String(describing: outcome))")
		}
		XCTAssertNil(server.endpoint)
	}
}
#endif
