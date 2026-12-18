//
//  HeadlessClient.swift
//  HeadlessKitTransport
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

#if canImport(Network)
import Foundation
import HeadlessKit
import Network

/// Talks to a `HeadlessServer`: the handshake, then one request and its response at a time.
public actor HeadlessClient: HeadlessDriving {

	public let endpoint: HeadlessEndpoint
	/// The longest a single request may take, as a last resort against a hung app. Longer than the
	/// session's own wait limit, so a legitimate long `wait` times out in the app, with a response.
	public let requestTimeout: Duration

	public private(set) var serverHello: ServerHello?

	private let queue = DispatchQueue(label: "HeadlessClient")
	private var connection: NWConnection?
	private var buffer = LineBuffer()
	private var lines: [Data] = []
	private var nextID = 0
	/// One exchange owns the connection. Each queued caller can expire independently.
	private var exchanging = false
	private var waiters: [(id: UUID, turn: CheckedContinuation<Void, Error>)] = []

	public init(endpoint: HeadlessEndpoint, requestTimeout: Duration = HeadlessSession.maximumWaitTimeout + .seconds(60)) {
		self.endpoint = endpoint
		self.requestTimeout = requestTimeout
	}

	/// Opens the connection and performs the handshake. Idempotent, and safe to call concurrently
	/// with itself and with `send`: it waits its turn like any exchange.
	@discardableResult
	public func connect() async throws -> ServerHello {
		try await serialized { try await self.establish(within: self.requestTimeout) }
	}

	/// ``connect()`` with its own limit in place of ``requestTimeout``, for a caller with a deadline
	/// of its own: a launcher waiting for an app to start. The limit bounds each wait of the
	/// handshake: for the connection, for the hello to be written, and for its answer.
	@discardableResult
	public func connect(timeout: Duration) async throws -> ServerHello {
		try Self.checkLimit(timeout, phase: .connecting)
		return try await serialized { try await self.establish(within: timeout) }
	}

	public func send(_ command: Command) async throws -> Response {
		try await serialized { try await self.exchange(command, within: self.requestTimeout) }
	}

	/// ``send(_:)`` with this command's own limit in place of ``requestTimeout``, for a caller that
	/// knows how long one answer may take: a scenario step, say. The limit bounds the wait for the
	/// response, the writing of the request and, when the command has to reconnect first, each wait
	/// of that handshake. A ``HeadlessTransportError/Kind/timeout`` means what it does for
	/// ``send(_:)``: the wait its ``HeadlessTransportError/phase`` names did not end, and the app did
	/// not close the connection.
	///
	/// A `timeout` that is not above zero could never be met: it throws that timeout at once, and
	/// nothing is sent.
	public func send(_ command: Command, timeout: Duration) async throws -> Response {
		try Self.checkLimit(timeout, phase: .sending)
		return try await serialized { try await self.exchange(command, within: timeout) }
	}

	/// ``send(_:)`` with one deadline for the whole exchange: the connection and the handshake, when
	/// the command has to reconnect first, the writing of the request and the wait for the
	/// response all end at `deadline`, whichever of them is waiting then. For a caller that has
	/// one budget for an answer, not one per wait: with ``send(_:timeout:)`` a handshake and a
	/// response that each take most of the limit together take nearly twice it.
	///
	/// If the deadline passes before the command gets its turn, it times out without sending
	/// anything or interrupting the exchange in progress.
	public func send(_ command: Command, deadline: ContinuousClock.Instant) async throws -> Response {
		try Self.checkLimit(deadline - ContinuousClock.now, phase: .sending)
		return try await serialized(until: deadline) { try await self.exchange(command, within: self.requestTimeout, until: deadline) }
	}

	/// Refuses a limit no exchange could meet, before anything is sent.
	private static func checkLimit(_ timeout: Duration, phase: HeadlessTransportError.Phase) throws {
		guard timeout > .zero else {
			throw HeadlessTransportError(timeoutWhile: phase, "a timeout of \(timeout) cannot be met; nothing was sent")
		}
	}

	/// The routes from the last handshake; `nil` before `connect()` and after `close()`.
	public func declaredRoutes() async -> [Route]? {
		serverHello?.routes
	}

	/// Watch on a dedicated, read-only connection. Each wait to connect, write the hello and
	/// receive the subscription acknowledgement gets the full `timeout` (ten seconds by default).
	/// Once subscribed, the stream can stay quiet indefinitely. Return false after an event
	/// or cancel the task to stop watching, even while waiting for the next event.
	public static func watch(
		_ endpoint: HeadlessEndpoint, timeout: Duration = .seconds(10),
		receive: @escaping @Sendable (JSONValue) -> Bool
	) async throws {
		let observer = HeadlessClient(endpoint: endpoint, requestTimeout: timeout)
		try await withTaskCancellationHandler {
			try await observer.observe(receive)
		} onCancel: {
			Task { await observer.drop() }
		}
	}

	private func observe(_ receive: @Sendable (JSONValue) -> Bool) async throws {
		guard endpoint.port != 0, let port = NWEndpoint.Port(rawValue: endpoint.port) else {
			throw HeadlessTransportError(.connectionFailed, "invalid port")
		}
		let socket = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: .tcp)
		connection = socket
		defer { drop() }
		try Task.checkCancellation()
		try await withTimeout(requestTimeout, until: nil, while: .connecting) {
			try await Self.waitUntilReady(socket, queue: self.queue)
		}
		var hello = ClientHello(token: endpoint.token)
		hello.observe = true
		let bytes = try LineBuffer.line(Envelope.ClientHelloLine(hello: hello))
		try await withTimeout(requestTimeout, until: nil, while: .handshake) {
			try await self.write(bytes, until: nil, phase: .handshake)
		}
		let line = try await withTimeout(requestTimeout, until: nil, while: .handshake) { try await self.readLine() }
		let decoder = HeadlessCoding.makeDecoder()
		var event = try decoder.decode(JSONValue.self, from: line)
		guard event.value(at: "/event") == "subscribed" else {
			throw HeadlessTransportError(.handshakeRejected, "event observation refused or unsupported")
		}
		while receive(event) {
			try Task.checkCancellation()
			event = try decoder.decode(JSONValue.self, from: await readLine())
		}
	}

	/// How long `close()` waits for the server to finish the connection before dropping it.
	nonisolated static let closeGracePeriod: Duration = .seconds(1)

	/// Ends the connection; the next call reconnects.
	///
	/// Graceful: it stops sending, then waits — at most ``closeGracePeriod`` — for the
	/// server to close its side, which it does once it has answered everything already sent. By then
	/// the server has given up this client's controller slot, so a client that connects right after
	/// this returns (`up`, then `exec`) is not refused as `busy`. A server still busy with an
	/// abandoned request keeps its side open; the wait then ends at the grace period.
	public func close() async {
		guard let connection else { return drop() }
		self.connection = nil
		drop()
		await Self.finish(connection, within: Self.closeGracePeriod)
	}

	/// Drops the connection and anything half-read from it at once; the next call reconnects.
	private func drop() {
		connection?.cancel()
		connection = nil
		serverHello = nil
		// Bytes from a dead connection must not prefix the next connection's first line.
		buffer = LineBuffer()
		lines.removeAll()
	}

	/// Runs `operation` after every earlier one has finished. Actor isolation alone is not enough:
	/// an exchange suspends while reading, and a second exchange entering then would read the
	/// first one's response.
	private func serialized<T: Sendable>(
		until deadline: ContinuousClock.Instant? = nil, _ operation: @escaping @Sendable () async throws -> T
	) async throws -> T {
		if exchanging {
			let id = UUID()
			let timer = deadline.map { deadline in
				Task {
					try await Task.sleep(until: deadline, clock: .continuous)
					// Both expiry and handoff remove the waiter on this actor. Only one can resume it.
					guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
					waiters.remove(at: index).turn.resume(throwing: HeadlessTransportError(
						timeoutWhile: .sending, "deadline passed waiting for an earlier exchange; nothing was sent"
					))
				}
			}
			defer { timer?.cancel() }
			try await withCheckedThrowingContinuation { waiters.append((id, $0)) }
		} else {
			exchanging = true
		}
		defer {
			if waiters.isEmpty {
				exchanging = false
			} else {
				waiters.removeFirst().turn.resume()
			}
		}
		// Handoff can win the race with the timer even when the deadline has passed.
		if let deadline { try Self.checkLimit(deadline - .now, phase: .sending) }
		// Keep the exchange and its socket timeouts independent of caller cancellation.
		return try await Task { try await operation() }.value
	}

	private func establish(within timeout: Duration, until deadline: ContinuousClock.Instant? = nil) async throws -> ServerHello {
		if let serverHello { return serverHello }
		guard endpoint.port != 0, let port = NWEndpoint.Port(rawValue: endpoint.port) else {
			throw HeadlessTransportError(.connectionFailed, "invalid port \(endpoint.port)")
		}
		drop()
		let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: .tcp)
		self.connection = connection
		do {
			try await withTimeout(timeout, until: deadline, while: .connecting) { try await Self.waitUntilReady(connection, queue: self.queue) }
			let hello = try LineBuffer.line(Envelope.ClientHelloLine(hello: ClientHello(token: endpoint.token)))
			try await withTimeout(timeout, until: deadline, while: .handshake) { try await self.write(hello, until: deadline, phase: .handshake) }
			let line = try await withTimeout(timeout, until: deadline, while: .handshake) { try await self.readLine() }
			let decoder = HeadlessCoding.makeDecoder()
			if let hello = try? decoder.decode(Envelope.ServerHelloLine.self, from: line).hello {
				serverHello = hello
				return hello
			}
			if let rejection = try? decoder.decode(Envelope.ErrorLine.self, from: line).error {
				throw HeadlessTransportError(.handshakeRejected, rejection.description)
			}
			throw HeadlessTransportError(.malformedMessage, "the server did not answer the hello")
		} catch {
			drop()
			throw error
		}
	}

	// MARK: - Exchange

	private func exchange(_ command: Command, within timeout: Duration, until deadline: ContinuousClock.Instant? = nil) async throws -> Response {
		_ = try await establish(within: timeout, until: deadline)
		nextID += 1
		let id = String(nextID)
		// The write is bounded too: a peer that stops reading stalls it once the socket's buffers
		// are full, and that must not outlast the limit any more than a missing response.
		let request = try LineBuffer.line(Request(id: id, command: command))
		try await withTimeout(timeout, until: deadline, while: .sending) { try await self.write(request, until: deadline, phase: .sending) }
		let line = try await withTimeout(timeout, until: deadline, while: .response) { try await self.readLine() }
		let response: Response
		do {
			response = try HeadlessCoding.makeDecoder().decode(Response.self, from: line)
		} catch {
			drop()
			throw HeadlessTransportError(.malformedMessage, "unreadable response: \(error)")
		}
		guard response.id == id else {
			drop()
			throw HeadlessTransportError(.malformedMessage, "response \(response.id) does not answer request \(id)")
		}
		return response
	}

	private func write(_ data: Data, until deadline: ContinuousClock.Instant?, phase: HeadlessTransportError.Phase) async throws {
		// The write task itself may have waited to get back onto this actor.
		if let deadline { try Self.checkLimit(deadline - .now, phase: phase) }
		guard let connection else { throw HeadlessTransportError(.closed, "not connected") }
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			connection.send(content: data, completion: .contentProcessed { error in
				if let error {
					continuation.resume(throwing: HeadlessTransportError(.connectionFailed, "\(error)"))
				} else {
					continuation.resume()
				}
			})
		}
	}

	private func readLine() async throws -> Data {
		while lines.isEmpty {
			guard let connection else { throw HeadlessTransportError(.closed, "not connected") }
			let received = try await Self.receive(on: connection)
			// Closed or replaced while this read waited: the bytes belong to a connection that is gone,
			// and must not reach the buffer the next connection reads from.
			guard self.connection === connection else {
				throw HeadlessTransportError(.closed, "the connection was closed")
			}
			guard let chunk = received else {
				drop()
				throw HeadlessTransportError(.closed, "the server closed the connection")
			}
			do {
				lines.append(contentsOf: try buffer.append(chunk))
			} catch {
				drop()
				throw HeadlessTransportError(.malformedMessage, "line longer than \(LineBuffer.maximumLineLength) bytes")
			}
		}
		return lines.removeFirst()
	}

	/// Runs `operation`, cancelling the connection if it outlives `timeout` — which is also what
	/// unblocks a read or a write still waiting on the socket. `phase` is what the timeout's error
	/// says was being waited for.
	private func withTimeout<T: Sendable>(
		_ limit: Duration, until deadline: ContinuousClock.Instant?, while phase: HeadlessTransportError.Phase,
		_ operation: @escaping @Sendable () async throws -> T
	) async throws -> T {
		let timeout = deadline.map { $0 - .now } ?? limit
		if timeout <= .zero {
			// A request already written leaves an unread response on this connection.
			if phase == .response {
				drop()
				throw HeadlessTransportError(timeoutWhile: phase, "deadline passed waiting for the response")
			}
			try Self.checkLimit(timeout, phase: phase)
		}
		let expiry = Expiry()
		do {
			return try await withThrowingTaskGroup(of: T.self) { group in
				group.addTask { try await operation() }
				group.addTask {
					if let deadline {
						try await Task.sleep(until: deadline, clock: .continuous)
					} else {
						try await Task.sleep(for: timeout)
					}
					// The operation may have won while this slept; it cancelled us, so stop here.
					try Task.checkCancellation()
					expiry.mark()
					await self.drop()
					throw HeadlessTransportError(timeoutWhile: phase, "no answer within \(timeout)")
				}
				defer { group.cancelAll() }
				guard let first = try await group.next() else {
					throw HeadlessTransportError(.closed, "no result")
				}
				return first
			}
		} catch {
			// Closing the connection completes the pending read with "closed", which can reach the
			// group before the timeout's own error does. The caller must still learn it timed out.
			if expiry.hasExpired {
				throw HeadlessTransportError(timeoutWhile: phase, "no answer within \(timeout)")
			}
			throw error
		}
	}

	// MARK: - Network.framework bridges

	private static func waitUntilReady(_ connection: NWConnection, queue: DispatchQueue) async throws {
		let once = ResumeOnce()
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			once.install(continuation)
			connection.stateUpdateHandler = { state in
				switch state {
				case .ready:
					once.resume(with: .success(()))
				case .waiting(let error):
					// TCP "waiting" is almost always a refused connection. Retrying it would turn
					// "the app is not running" into a hang, so it fails at once.
					connection.cancel()
					once.resume(with: .failure(HeadlessTransportError(.notRunning, "nothing is listening (\(error))")))
				case .failed(let error):
					once.resume(with: .failure(HeadlessTransportError(.connectionFailed, "\(error)")))
				case .cancelled:
					once.resume(with: .failure(HeadlessTransportError(.closed, "connection cancelled")))
				case .setup, .preparing:
					break
				@unknown default:
					break
				}
			}
			connection.start(queue: queue)
		}
	}

	/// Sends end-of-stream, then reads until the peer finishes too, fails, or `grace` runs out.
	private static func finish(_ connection: NWConnection, within grace: Duration) async {
		connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
		await withTaskGroup(of: Void.self) { group in
			group.addTask {
				// Anything still arriving answers requests nobody waits for any more.
				while true {
					// `nil` both when the server has finished and when the connection failed.
					guard (try? await receive(on: connection)) != nil else { return }
				}
			}
			group.addTask {
				try? await Task.sleep(for: grace)
			}
			await group.next()
			group.cancelAll()
			// Unblocks a read still waiting on the socket, so the group can end.
			connection.cancel()
		}
	}

	/// The next chunk of bytes, or `nil` when the peer has finished.
	private static func receive(on connection: NWConnection) async throws -> Data? {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
			connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
				if let data, data.isEmpty == false {
					continuation.resume(returning: data)
				} else if let error {
					continuation.resume(throwing: HeadlessTransportError(.connectionFailed, "\(error)"))
				} else if isComplete {
					continuation.resume(returning: nil)
				} else {
					continuation.resume(returning: Data())
				}
			}
		}
	}
}

/// Whether a request's timeout fired, readable from any task.
private final class Expiry: @unchecked Sendable {
	// @unchecked: every access to `expired` is under `lock`.
	private let lock = NSLock()
	private var expired = false

	func mark() {
		lock.withLock { expired = true }
	}

	var hasExpired: Bool {
		lock.withLock { expired }
	}
}

/// Resumes a continuation at most once from callbacks on an arbitrary queue.
private final class ResumeOnce: @unchecked Sendable {
	// @unchecked: every access to `continuation` is under `lock`.
	private let lock = NSLock()
	private var continuation: CheckedContinuation<Void, Error>?

	func install(_ continuation: CheckedContinuation<Void, Error>) {
		lock.withLock { self.continuation = continuation }
	}

	func resume(with result: Result<Void, Error>) {
		let pending = lock.withLock { () -> CheckedContinuation<Void, Error>? in
			defer { continuation = nil }
			return continuation
		}
		pending?.resume(with: result)
	}
}
#endif

#endif
