//
//  LineFraming.swift
//  HeadlessKitTransport
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// JSON Lines framing: one JSON document per `\n`-terminated line.
struct LineBuffer {

	/// Longer than any legitimate request or response line. A peer that sends more without a
	/// newline is broken or hostile, and buffering it without bound would let it exhaust memory.
	static let maximumLineLength = 4 * 1024 * 1024

	struct LineTooLong: Error {}

	private var pending = Data()

	/// Appends received bytes and returns every complete, non-empty line without its terminator.
	mutating func append(_ bytes: Data) throws -> [Data] {
		pending.append(bytes)
		var lines: [Data] = []
		while let newline = pending.firstIndex(of: 0x0A) {
			let end = newline > pending.startIndex && pending[newline - 1] == 0x0D ? newline - 1 : newline
			guard end - pending.startIndex <= Self.maximumLineLength else { throw LineTooLong() }
			if end > pending.startIndex { lines.append(Data(pending[..<end])) }
			pending.removeSubrange(pending.startIndex...newline)
		}
		// A CR at the end of a chunk may be the first byte of a CRLF terminator.
		guard pending.count <= Self.maximumLineLength ||
				(pending.count == Self.maximumLineLength + 1 && pending.last == 0x0D) else { throw LineTooLong() }
		return lines
	}

	/// `value` encoded as one line.
	static func line<T: Encodable>(_ value: T) throws -> Data {
		var data = try HeadlessCoding.makeEncoder().encode(value)
		data.append(0x0A)
		return data
	}
}

/// The lines that surround requests and responses: `{"hello": …}` both ways, `{"error": …}` from
/// the server when a handshake fails.
enum Envelope {

	struct ClientHelloLine: Codable {
		let hello: ClientHello
	}

	struct ServerHelloLine: Codable {
		let hello: ServerHello
	}

	struct ErrorLine: Codable {
		let error: HeadlessError
	}
}

/// Where a running app listens, as it publishes it for clients.
public struct HeadlessEndpoint: Codable, Hashable, Sendable {

	public let host: String
	public let port: UInt16
	/// A shared secret for this launch. Loopback is reachable by every process on the machine —
	/// and every simulator on it — so the port alone must not be enough to drive the app.
	public let token: String

	public init(host: String = "127.0.0.1", port: UInt16, token: String) {
		self.host = host
		self.port = port
		self.token = token
	}

	/// Reads an endpoint file written by `HeadlessServer`.
	public static func read(from url: URL) throws -> HeadlessEndpoint {
		try HeadlessCoding.makeDecoder().decode(HeadlessEndpoint.self, from: Data(contentsOf: url))
	}

	/// The endpoint file inside Application Support. One literal, so the footprint check finds it
	/// in a binary (`strings` misses literals under 16 bytes) and knows it as the kit's own.
	private static let applicationSupportPath = "Headless/endpoint.json"

	/// Where an app publishes its endpoint by default: `Headless/endpoint.json` in its Application
	/// Support directory. In an iOS app, or a sandboxed macOS app, that is inside the app's own
	/// container. An unsandboxed macOS process shares the user's Application Support with every
	/// other one, so it should pass its own file, for example under its bundle identifier.
	public static var defaultFile: URL {
		URL.applicationSupportDirectory.appending(path: applicationSupportPath)
	}

	/// ``defaultFile`` relative to an iOS app's data container, for a host that reads it with
	/// `xcrun simctl get_app_container <device> <bundle id> data`.
	public static let containerPath = "Library/Application Support/" + applicationSupportPath

	/// The name of the file an app that will not serve says so in, beside its endpoint file.
	package static let statusFileName = "status.json"

	/// Where the kit's in-app products publish a final status — a refusal, or a failure to start —
	/// for the host that launched the app and is waiting for `endpointFile`: `status.json` in the
	/// same directory.
	package static func statusFile(beside endpointFile: URL) -> URL {
		endpointFile.deletingLastPathComponent().appendingPathComponent(statusFileName)
	}

	/// Writes `data` to `file` where only the owner can read it — created that way, then renamed
	/// into place, so it is never readable by others and never half-written. Creates the directory.
	package static func writeOwnerOnly(_ data: Data, to file: URL) throws {
		let directory = file.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let staging = directory.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
		guard FileManager.default.createFile(
			atPath: staging.path,
			contents: data,
			attributes: [.posixPermissions: 0o600]
		) else {
			throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: staging.path])
		}
		guard rename(staging.path, file.path) == 0 else {
			let code = POSIXErrorCode(rawValue: errno) ?? .EIO
			try? FileManager.default.removeItem(at: staging) // Best effort: the rename error is what matters.
			throw POSIXError(code)
		}
	}
}

/// What an app that will not serve publishes in ``HeadlessEndpoint/statusFile(beside:)``:
/// `{"status": "refused", "reason": "…"}`. Never the token: an app in either state has none.
package struct HeadlessPublishedStatus: Codable, Equatable, Sendable {

	package enum Kind: String, Codable, Sendable {
		/// The application factory threw a `HeadlessRefusal`.
		case refused
		/// The factory threw another error, the server could not start, or it stopped.
		case failed
	}

	package let status: Kind
	package let reason: String

	package init(status: Kind, reason: String) {
		self.status = status
		self.reason = reason
	}

	/// The status at `file`; `nil` when there is none, or it cannot be read as one.
	package static func read(from file: URL) -> HeadlessPublishedStatus? {
		guard let data = try? Data(contentsOf: file) else { return nil }
		return try? HeadlessCoding.makeDecoder().decode(HeadlessPublishedStatus.self, from: data)
	}
}

/// A failure of the connection itself, as opposed to an error response from the app.
public struct HeadlessTransportError: Error, Hashable, Sendable, CustomStringConvertible {

	public enum Kind: String, Hashable, Sendable {
		/// Nothing listens there: the app is not running, or was suspended.
		case notRunning
		case connectionFailed
		case handshakeRejected
		case malformedMessage
		case timeout
		case closed
	}

	/// What a client was waiting for when a ``Kind/timeout`` passed.
	public enum Phase: String, Hashable, Sendable {
		/// The connection was not yet established.
		case connecting
		/// The connection was open and the hello sent, or being sent; the server had not answered it.
		case handshake
		/// The request was waiting for its turn or being written.
		case sending
		/// The request was sent whole; no response had arrived.
		case response
	}

	public let kind: Kind
	public let message: String
	/// For a ``Kind/timeout`` of a `HeadlessClient`, what it was waiting for; `nil` for any other
	/// error.
	public let phase: Phase?

	public init(_ kind: Kind, _ message: String) {
		self.kind = kind
		self.message = message
		self.phase = nil
	}

	/// A timeout, with what was being waited for.
	public init(timeoutWhile phase: Phase, _ message: String) {
		self.kind = .timeout
		self.message = message
		self.phase = phase
	}

	public var description: String { "\(kind.rawValue): \(message)" }
}

#endif
