//
//  SilentPeer.swift
//  HeadlessKitTests
//

#if canImport(Network)
import Foundation
import Network
import HeadlessKit
@testable import HeadlessKitTransport

/// A loopback listener that stands for an app whose main thread is blocked: it accepts
/// connections, as the system does for a process that is alive, and then says nothing.
///
/// `.atTheHello` never reads and never answers: the app blocked before it served. `.afterTheHello`
/// answers the hello and then never reads again: the app blocked later, and a request larger than
/// the socket's buffers cannot even be written to it.
final class SilentPeer: Sendable {

	enum Silence: Sendable {
		case atTheHello
		case afterTheHello
	}

	/// The accepted connections, kept so they stay open until `stop()`.
	private final class Accepted: @unchecked Sendable {
		// @unchecked: every access to `connections` holds `lock`.
		private let lock = NSLock()
		private var connections: [NWConnection] = []

		func keep(_ connection: NWConnection) { lock.withLock { connections.append(connection) } }

		func cancelAll() {
			lock.withLock {
				connections.forEach { $0.cancel() }
				connections = []
			}
		}
	}

	private let listener: NWListener
	private let accepted = Accepted()
	let endpoint: HeadlessEndpoint

	/// `helloDelay` is how long `.afterTheHello` takes to answer the hello: an app that is slow
	/// to greet, and then silent.
	init(_ silence: Silence, hello: ServerHello, helloDelay: Duration = .zero) async throws {
		let parameters = NWParameters.tcp
		parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
		let listener = try NWListener(using: parameters)
		let queue = DispatchQueue(label: "SilentPeer")
		let answer = try LineBuffer.line(Envelope.ServerHelloLine(hello: hello))
		listener.newConnectionHandler = { [accepted] connection in
			accepted.keep(connection)
			connection.start(queue: queue)
			guard silence == .afterTheHello else { return }
			// One read, for the hello; whatever arrives after it stays in the socket.
			connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
				let milliseconds = Int(helloDelay.components.seconds * 1000 + helloDelay.components.attoseconds / 1_000_000_000_000_000)
				queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
					connection.send(content: answer, completion: .idempotent)
				}
			}
		}
		let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
			listener.stateUpdateHandler = { state in
				switch state {
				case .ready:
					listener.stateUpdateHandler = nil
					continuation.resume(returning: listener.port?.rawValue ?? 0)
				case .failed(let error):
					listener.stateUpdateHandler = nil
					continuation.resume(throwing: error)
				default:
					break
				}
			}
			listener.start(queue: queue)
		}
		self.listener = listener
		endpoint = HeadlessEndpoint(port: port, token: "silent")
	}

	func stop() {
		listener.cancel()
		accepted.cancelAll()
	}
}
#endif
