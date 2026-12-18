//
//  HeadlessServer.swift
//  HeadlessKitTransport
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

#if canImport(Network)
import Darwin
import Foundation
import HeadlessKit
import Network

/// Serves a `HeadlessSession` as JSON Lines over TCP on the loopback interface.
///
/// Binds an ephemeral port, so parallel instances on one machine — several simulators share the
/// host's loopback — can never race for a port chosen in advance. The chosen port and a per-launch
/// token are published to `endpointFile` for the client that launched the app to read.
///
/// Callbacks are delivered on the main queue, which is what lets them enter the session's main
/// actor directly; the traffic is one small command at a time, so the main thread is not a
/// bottleneck.
@MainActor
public final class HeadlessServer {

	/// How long a connection may stay open without a valid hello, by default.
	@usableFromInline package nonisolated static let defaultHandshakeTimeout: Duration = .seconds(10)

	public let session: HeadlessSession
	public let token: String
	public let handshakeTimeout: Duration
	public private(set) var endpoint: HeadlessEndpoint?

	private let endpointFile: URL?
	private let onTermination: (@MainActor (any Error) -> Void)?
	private var listener: NWListener?
	private var starting: Task<HeadlessEndpoint, Error>?
	/// The start waiting for the listener to become ready; nil once its readiness is consumed.
	private var readiness: Readiness?
	private var connections: [ObjectIdentifier: ServerConnection] = [:]

	/// Open connections, for tests.
	var connectionCount: Int { connections.count }
	/// Tests can drive listener states without racing the system's readiness callback.
	var startListener: @MainActor (NWListener) -> Void = { $0.start(queue: .main) }
	var readinessTimeout: Duration = .seconds(10)

	/// - Parameters:
	///   - endpointFile: where to publish `{host, port, token}` once listening, readable only by
	///     the owner. Removed again by `stop()`. A process that is killed cannot remove it, so a
	///     client must treat a refused connection as "not running" whatever the file says.
	///   - onTermination: called, at most once per listener, when a listener that was ready fails
	///     or is cancelled by the system. The server has stopped by then: connections are closed and
	///     the endpoint file is removed. It is not called for `stop()`, and nothing is retried.
	public init(
		session: HeadlessSession,
		token: String = HeadlessServer.makeToken(),
		endpointFile: URL? = nil,
		handshakeTimeout: Duration = HeadlessServer.defaultHandshakeTimeout,
		onTermination: (@MainActor (any Error) -> Void)? = nil
	) {
		self.session = session
		self.token = token
		self.handshakeTimeout = handshakeTimeout
		self.endpointFile = endpointFile
		self.onTermination = onTermination
	}

	/// 256 random bits as hex, from the system's cryptographically secure generator.
	@usableFromInline package nonisolated static func makeToken() -> String {
		var generator = SystemRandomNumberGenerator()
		return (0..<4).map { _ in
			let word: UInt64 = generator.next()
			return String(word, radix: 16).leftPadded(to: 16)
		}.joined()
	}

	/// Starts listening and returns where. Concurrent and repeated calls share one listener.
	/// A listener waiting for the network has up to ten seconds from startup to become ready.
	@discardableResult
	public func start() async throws -> HeadlessEndpoint {
		if let endpoint { return endpoint }
		if let starting { return try stillServing(try await starting.value) }
		let attempt = Task { try await self.listen() }
		starting = attempt
		defer { starting = nil }
		return try stillServing(try await attempt.value)
	}

	/// `endpoint`, unless `stop()` ran between the listener's publication and this caller resuming:
	/// a start the server no longer serves throws like any other stopped start.
	private func stillServing(_ endpoint: HeadlessEndpoint) throws -> HeadlessEndpoint {
		guard self.endpoint == endpoint else { throw Self.stoppedWhileStarting }
		return endpoint
	}

	/// Stops listening, drops every connection and removes the endpoint file and a status file
	/// published beside it. A start still under way
	/// throws.
	public func stop() {
		shutDown()
		// A status published beside the endpoint file describes a server that no longer exists.
		// Only here: the server's own shutdown, on a failed start or a listener that ended, comes
		// before its owner publishes why, and must not remove that. Absent is fine.
		if let endpointFile {
			try? FileManager.default.removeItem(at: HeadlessEndpoint.statusFile(beside: endpointFile))
		}
	}

	/// What `stop()` does to the server itself: the listener, the connections, the endpoint file.
	private func shutDown() {
		starting?.cancel()
		// Before the handlers go: once they are cleared, no listener state can ever resume this start.
		readiness?.resume(with: .failure(Self.stoppedWhileStarting))
		readiness = nil
		if let listener {
			listener.stateUpdateHandler = nil
			listener.newConnectionHandler = nil
			listener.cancel()
		}
		listener = nil
		for connection in connections.values {
			connection.close()
		}
		connections.removeAll()
		endpoint = nil
		// Never published (a start that failed early, or a path that cannot exist): nothing to remove.
		if let endpointFile, FileManager.default.fileExists(atPath: endpointFile.path) {
			do {
				try FileManager.default.removeItem(at: endpointFile)
			} catch CocoaError.fileNoSuchFile {
				// Removed meanwhile — nothing to remove.
			} catch {
				assertionFailure("Could not remove the headless endpoint file: \(error)")
			}
		}
	}

	private static let stoppedWhileStarting = HeadlessTransportError(.closed, "the server was stopped while starting")

	private func listen() async throws -> HeadlessEndpoint {
		// A start that `stop()` cancelled before it began listens to nothing.
		guard Task.isCancelled == false else { throw Self.stoppedWhileStarting }
		let parameters = NWParameters.tcp
		// Both, deliberately: the interface restriction keeps the listener off every network
		// interface, and the local endpoint pins the address clients are told to use.
		parameters.requiredInterfaceType = .loopback
		parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
		let listener = try NWListener(using: parameters)
		self.listener = listener
		listener.newConnectionHandler = { [weak self] connection in
			MainActor.assumeIsolated { self?.accept(connection) }
		}
		let readiness = Readiness()
		self.readiness = readiness
		let deadline = ContinuousClock.now + readinessTimeout
		let timer = Task { [readinessTimeout] in
			try await Task.sleep(until: deadline, clock: .continuous)
			readiness.resume(with: .failure(HeadlessTransportError(.timeout, "listener was not ready within \(readinessTimeout)")))
		}
		defer { timer.cancel() }
		do {
			let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
				readiness.continuation = continuation
				// Weak: the listener owns this handler, and a strong capture would keep it alive forever.
				listener.stateUpdateHandler = { [weak self, weak listener] state in
					MainActor.assumeIsolated {
						self?.listenerStateChanged(state, port: listener?.port?.rawValue)
					}
				}
				startListener(listener)
			}
			return try finishStarting(port: port)
		} catch {
			// Leave nothing behind: a listener that failed to become ready, or whose endpoint could not
			// be published, must not keep accepting connections nobody can authenticate.
			shutDown()
			throw error
		}
	}

	/// The listener's state, while a start waits for readiness and after.
	///
	/// The system can recover from `.waiting` before or after readiness. During startup it
	/// leaves the original deadline in place. After readiness, `.failed` or `.cancelled` ends
	/// the server and calls `onTermination`. An explicit `stop()` clears the handler first.
	func listenerStateChanged(_ state: NWListener.State, port: UInt16?) {
		if let readiness {
			switch state {
			case .ready:
				if let port, port != 0 {
					readiness.resume(with: .success(port))
				} else {
					readiness.resume(with: .failure(HeadlessTransportError(.connectionFailed, "listener has no port")))
				}
			case .failed(let error):
				readiness.resume(with: .failure(error))
			case .cancelled:
				readiness.resume(with: .failure(HeadlessTransportError(.closed, "listener cancelled")))
			case .setup, .waiting:
				break
			@unknown default:
				break
			}
			if readiness.continuation == nil {
				self.readiness = nil
			}
			return
		}
		switch state {
		case .failed(let error):
			terminate(error)
		case .cancelled:
			terminate(HeadlessTransportError(.closed, "the listener was cancelled"))
		case .setup, .waiting, .ready:
			break
		@unknown default:
			break
		}
	}

	/// The listener that was ready has ended: stop, and say so once. A listener the server no longer
	/// holds has already been stopped, so a second terminal state reports nothing.
	private func terminate(_ error: any Error) {
		guard listener != nil else { return }
		// `stop()` also cancels a start that is still publishing, so a listener that failed between
		// its readiness and the publication publishes nothing (`finishStarting`).
		shutDown()
		onTermination?(error)
	}

	/// The end of a start once the listener is ready: publish the endpoint, unless `stop()` cancelled
	/// the start meanwhile. Internal so tests can run it in a cancelled task.
	func finishStarting(port: UInt16) throws -> HeadlessEndpoint {
		guard Task.isCancelled == false else { throw Self.stoppedWhileStarting }
		let endpoint = HeadlessEndpoint(port: port, token: token)
		try publish(endpoint)
		self.endpoint = endpoint
		return endpoint
	}

	/// Writes the endpoint where only the owner can read it — created that way, then renamed into
	/// place, so it is never readable by others and never half-written.
	private func publish(_ endpoint: HeadlessEndpoint) throws {
		guard let endpointFile else { return }
		try HeadlessEndpoint.writeOwnerOnly(try HeadlessCoding.makeEncoder().encode(endpoint), to: endpointFile)
	}

	private func accept(_ nwConnection: NWConnection) {
		let connection = ServerConnection(connection: nwConnection, server: self)
		connections[ObjectIdentifier(connection)] = connection
		connection.start()
	}

	fileprivate func connectionClosed(_ connection: ServerConnection) {
		connections[ObjectIdentifier(connection)] = nil
	}

	/// Whether a connection other than `connection` is driving the app.
	fileprivate func hasController(besides connection: ServerConnection) -> Bool {
		connections.values.contains { $0 !== connection && $0.isController }
	}
}

/// Resumes a single start exactly once, whether the listener, deadline or stop wins.
@MainActor
private final class Readiness {
	var continuation: CheckedContinuation<UInt16, Error>?

	func resume(with result: Result<UInt16, Error>) {
		continuation?.resume(with: result)
		continuation = nil
	}
}

/// One client connection: a handshake, then requests answered in order.
///
/// At most one connection is the **controller**: the one that completed the hello and still
/// reads requests. A second controller is refused as busy. Observers receive events only
/// and cannot issue commands, including state reads.
/// A connection that has not sent its hello never holds the slot, so a stalled socket cannot lock the
/// controller out; one that stops sending (end of stream, a failure, a protocol violation) gives it up
/// at once. Requests it already sent still run first: each is queued in the session as it arrives, and
/// the session runs commands one at a time, in that order.
@MainActor
private final class ServerConnection {

	private enum Phase {
		case awaitingHello
		case authenticated
		case observing
		/// The client finished sending. Requests already accepted are answered, then the connection closes.
		case finishing
		/// A protocol violation was answered with an error; nothing else is read or answered.
		case rejecting
		case closed

		var readsInput: Bool { self == .awaitingHello || self == .authenticated || self == .observing }
		/// Only a connection that can still send requests holds the controller slot.
		var holdsController: Bool { self == .authenticated }
		var answersRequests: Bool { self == .authenticated || self == .finishing }
	}

	private let connection: NWConnection
	private weak var server: HeadlessServer?
	private var buffer = LineBuffer()
	private var phase = Phase.awaitingHello
	/// The last request accepted on this connection, so responses leave in request order.
	private var tail: Task<Void, Never>?
	/// Sends handed to the network and not yet processed. Cancelling the connection while any is
	/// outstanding discards it, so a close waits for this to reach zero.
	private var pendingSends = 0
	/// Requests accepted and not yet answered.
	private var pendingAnswers = 0
	private var handshakeDeadline: Task<Void, Never>?
	private var subscription: UUID?

	var isController: Bool { phase.holdsController }

	init(connection: NWConnection, server: HeadlessServer) {
		self.connection = connection
		self.server = server
	}

	func start() {
		connection.stateUpdateHandler = { [weak self] state in
			MainActor.assumeIsolated {
				switch state {
				case .failed, .cancelled:
					self?.close()
				default:
					break
				}
			}
		}
		connection.start(queue: .main)
		let timeout = server?.handshakeTimeout ?? HeadlessServer.defaultHandshakeTimeout
		handshakeDeadline = Task { @MainActor [weak self] in
			do {
				try await Task.sleep(for: timeout)
			} catch {
				return // Cancelled: the hello arrived, or the connection is already gone.
			}
			guard let self, self.phase == .awaitingHello else { return }
			self.reject(HeadlessError(.unauthorized, "no hello within \(timeout)"))
		}
		receive()
	}

	/// Closes at once, discarding anything not yet sent.
	func close() {
		guard phase != .closed else { return }
		phase = .closed
		if let subscription { server?.session.events.unsubscribe(subscription) }
		handshakeDeadline?.cancel()
		connection.stateUpdateHandler = nil
		connection.cancel()
		server?.connectionClosed(self)
	}

	/// Stops reading, answers what was already accepted, then closes once every answer is out.
	private func finish() {
		guard phase.readsInput else { return }
		phase = .finishing
		closeIfDrained()
	}

	/// Closes once nothing is left to say: no accepted request still waiting for its answer, and no
	/// answer still being sent. Closing any earlier discards output the client is owed.
	private func closeIfDrained() {
		guard phase == .finishing || phase == .rejecting, pendingAnswers == 0, pendingSends == 0 else { return }
		close()
	}

	private func receive() {
		connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
			MainActor.assumeIsolated {
				self?.received(data, isComplete: isComplete, failed: error != nil)
			}
		}
	}

	private func received(_ data: Data?, isComplete: Bool, failed: Bool) {
		guard phase.readsInput else { return }
		if let data, data.isEmpty == false {
			do {
				for line in try buffer.append(data) {
					handle(line)
					// A rejected hello stops everything after it in the same chunk.
					guard phase.readsInput else { return }
				}
			} catch {
				reject(HeadlessError(.malformedRequest, "line longer than \(LineBuffer.maximumLineLength) bytes"))
				return
			}
		}
		if failed {
			close()
		} else if isComplete {
			// The client finished sending. Answer what it already asked, then close.
			finish()
		} else {
			receive()
		}
	}

	private func handle(_ line: Data) {
		guard phase != .observing else { return close() }
		guard phase == .authenticated else {
			authenticate(line)
			return
		}
		guard let server else { return close() }
		pendingAnswers += 1
		// Queued in the session now, not once the earlier answers are out: a client that sends several
		// requests and then stops sending gives up the controller slot at once, and its requests must
		// still run before the next controller's.
		let answer = Self.enqueue(line, in: server.session)
		let previous = tail
		tail = Task { @MainActor [weak self] in
			await previous?.value
			let response = await answer.value
			self?.deliver(response)
		}
	}

	/// Queues one request line in the session: the request, or the failure to read it.
	private static func enqueue(_ line: Data, in session: HeadlessSession) -> Task<Response, Never> {
		let decoder = HeadlessCoding.makeDecoder()
		do {
			return session.enqueue(try decoder.decode(Request.self, from: line))
		} catch {
			// Echo the id when there is one, so the client can still pair the failure with its request.
			let id = (try? decoder.decode(JSONValue.self, from: line))?.value(at: "/id")?.stringValue ?? ""
			let failure = (error as? HeadlessError) ?? HeadlessError(.malformedRequest, describe(error))
			return session.enqueueRejection(id: id, error: failure)
		}
	}

	private func authenticate(_ line: Data) {
		guard let server else { return close() }
		let decoder = HeadlessCoding.makeDecoder()
		guard let hello = try? decoder.decode(Envelope.ClientHelloLine.self, from: line).hello else {
			return reject(HeadlessError(.malformedRequest, "the first line must be a hello"))
		}
		guard hello.protocolVersion == HeadlessProtocol.version else {
			return reject(HeadlessError(
				.protocolMismatch,
				"server speaks protocol \(HeadlessProtocol.version), client \(hello.protocolVersion)"
			))
		}
		guard Self.constantTimeEquals(hello.token, server.token) else {
			return reject(HeadlessError(.unauthorized, "wrong token"))
		}
		// After the token: a peer without it learns nothing, not even that the app is in use.
		if hello.observe == true {
			phase = .observing
			handshakeDeadline?.cancel()
			send(JSONValue.object(["event": "subscribed"]))
			subscription = server.session.events.subscribe { [weak self] event in
				guard let self, phase == .observing else { return }
				// A stalled observer must never slow down the app or accumulate an unbounded queue.
				guard pendingSends < 64, let data = try? LineBuffer.line(event),
					  data.count - 1 <= LineBuffer.maximumLineLength else { return close() } // Exclude the LF.
				sendBytes(data)
			}
			return
		}
		guard server.hasController(besides: self) == false else {
			return reject(HeadlessError(
				.busy,
				"another client is driving this app; one controller at a time (disconnect it, or wait for it to finish)"
			))
		}
		phase = .authenticated
		handshakeDeadline?.cancel()
		send(Envelope.ServerHelloLine(hello: server.session.serverHello))
	}

	/// Sends an answer, in request order, unless the connection stopped answering meanwhile.
	private func deliver(_ response: Response) {
		defer {
			pendingAnswers -= 1
			closeIfDrained()
		}
		guard phase.answersRequests else { return }
		send(response)
	}

	private func reject(_ error: HeadlessError) {
		guard phase.readsInput else { return }
		send(Envelope.ErrorLine(error: error))
		phase = .rejecting
		closeIfDrained()
	}

	private func send<T: Encodable>(_ value: T) {
		guard phase != .closed else { return }
		let data: Data
		do {
			data = try LineBuffer.line(value)
		} catch {
			assertionFailure("Could not encode a headless message: \(error)")
			return close()
		}
		sendBytes(data)
	}

	private func sendBytes(_ data: Data) {
		pendingSends += 1
		connection.send(content: data, completion: .contentProcessed { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self else { return }
				self.pendingSends -= 1
				self.closeIfDrained()
			}
		})
	}

	/// Compares without an early exit, so response timing reveals nothing about the token.
	private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
		let left = Array(lhs.utf8)
		let right = Array(rhs.utf8)
		guard left.count == right.count else { return false }
		var difference: UInt8 = 0
		for index in left.indices {
			difference |= left[index] ^ right[index]
		}
		return difference == 0
	}

	private static func describe(_ error: Error) -> String {
		switch error {
		case DecodingError.dataCorrupted(let context):
			return context.debugDescription
		case DecodingError.keyNotFound(let key, _):
			return "missing '\(key.stringValue)'"
		case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
			let path = context.codingPath.map(\.stringValue).joined(separator: ".")
			return "wrong type at '\(path)'"
		default:
			return "not a request"
		}
	}
}

private extension String {
	func leftPadded(to length: Int) -> String {
		count >= length ? self : String(repeating: "0", count: length - count) + self
	}
}
#endif

#endif
