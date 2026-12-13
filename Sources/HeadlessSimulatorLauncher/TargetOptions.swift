#if DEBUG || HeadlessHost
#if os(macOS)

import CryptoKit
import Darwin
import Foundation
import HeadlessKit
import HeadlessKitTransport

/// A session namespaces all installations, including the names in a test scenario.
struct TargetOptions {
	var arguments: [String]
	var session: String?
	var automatic = false
	var endpoint: URL?
	var device: (udid: String, bundle: String, port: UInt16)?

	init(_ words: [String], upOptions: [HeadlessUpOption] = []) throws {
		arguments = words
		guard let verb = words.first, let first = words.dropFirst().first else { return }
		let option = first.prefix { $0 != "=" }
		if verb == "up", upOptions.contains(where: { "--" + $0.name == option }) {
			if option == "--session" { throw Self.ambiguousSession }
			return
		}
		let usage = HeadlessUsageError("put --session <name>, --simulator-session <name>, --endpoint <file> or --device <UDID> <bundle> <forwarded-port> immediately after the command")
		switch first {
		case "--session", "--simulator-session":
			guard words.count >= 3 else { throw usage }
			let name = words[2]
			_ = try HeadlessSimulator.deviceName(for: name, prefix: "")
			if name == "auto" {
				guard verb == "up" || verb == "test" else { throw HeadlessUsageError("--session auto allocates a name with up or test") }
				session = UUID().uuidString.lowercased()
				automatic = true
			} else {
				session = name
			}
			arguments.removeSubrange(1...2)
		case "--endpoint":
			guard words.count >= 3, !words[2].isEmpty, !words[2].hasPrefix("--") else { throw usage }
			endpoint = URL(fileURLWithPath: words[2])
			arguments.removeSubrange(1...2)
		case "--device":
			guard words.count >= 5, let port = UInt16(words[4]), port > 0,
				  words[2...3].allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && !$0.contains("\0") }) else { throw usage }
			device = (words[2], words[3], port)
			arguments.removeSubrange(1...4)
		default: return
		}
	}

	static let ambiguousSession = HeadlessUsageError("this project defines --session. Select the Simulator with --simulator-session <name> first, then pass the project's --session if needed.")

	var attached: Bool { endpoint != nil || device != nil }

	func attach(environment: HeadlessToolEnvironment, timeout: Duration) throws -> LiveTarget {
		if let endpoint {
			return try LiveTarget(file: endpoint, timeout: timeout)
		}
		guard let device else { throw HeadlessUsageError("missing target") }
		let storage = DeviceFiles(udid: device.udid, bundle: device.bundle, processes: environment.processes)
		let endpoint = try storage.endpoint()
		let forwarded = HeadlessEndpoint(port: device.port, token: endpoint.token)
		let client = HeadlessClient(endpoint: forwarded, requestTimeout: timeout)
		return LiveTarget(client: client, driver: client, storage: .device(storage))
	}
}

/// Files in an already running developer app's container. The caller supplies the loopback
/// port forwarded to the app's listener. No install, erase, or launch on physical hardware.
struct DeviceFiles: Sendable {
	let udid: String
	let bundle: String
	let processes: any ProcessRunning

	func copy(_ direction: String, from source: String, to destination: String) throws {
		_ = try processes.run(executable: "/usr/bin/xcrun", arguments: [
			"devicectl", "device", "copy", direction, "--device", udid, "--domain-type", "appDataContainer",
			"--domain-identifier", bundle, "--source", source, "--destination", destination, "--timeout", "30"
		])
	}

	func endpoint() throws -> HeadlessEndpoint {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
		defer { try? FileManager.default.removeItem(at: directory) }
		let file = directory.appendingPathComponent("endpoint.json")
		try copy("from", from: HeadlessEndpoint.containerPath, to: file.path)
		let endpoint = try HeadlessEndpoint.read(from: file)
		guard endpoint.host == "127.0.0.1", endpoint.port > 0 else { throw HeadlessUsageError("invalid device endpoint") }
		return endpoint
	}
}

/// macOS releases the advisory lock when the process exits, including after a crash.
/// Keep the inode in place so two contenders always lock the same file.
final class DeviceLease {
	private let descriptor: Int32

	init(_ name: String, directory: URL = FileManager.default.temporaryDirectory) throws {
		let key = SHA256.hash(data: Data(name.precomposedStringWithCanonicalMapping.utf8)).map { String(format: "%02x", $0) }.joined()
		let file = directory.appendingPathComponent("headless-\(key).lock")
		let fd = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
		guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
		guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
			close(fd)
			throw HeadlessUsageError("\(name) is in use by another command. Choose a different --session.")
		}
		descriptor = fd
	}

	deinit { close(descriptor) }
}

#endif
#endif
