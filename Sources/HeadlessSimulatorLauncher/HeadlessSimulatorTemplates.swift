//
//  HeadlessSimulatorTemplates.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import CryptoKit
import Darwin
import Foundation

/// Simulator templates: one device per project, runtime and device type that has been through
/// first boot once and stays shut down, so each new or freshly reset device is a clone of it. A
/// clone starts from that data volume and boots in seconds; a created or erased device spends about
/// a minute on first boot. Each clone is a device of its own, as isolated as one created anew.
enum HeadlessSimulatorTemplates {

	/// `<prefix>template.<runtime>.<device type>`, e.g. `headless-template.iOS-27-3.iPhone-17`. It
	/// carries the project's prefix, so it is one of the tool's own devices; the dots keep it apart
	/// from every installation's (letters, digits and `-` only).
	static func name(prefix: String, runtime: String, deviceType: String) -> String {
		func last(_ identifier: String) -> String {
			String(identifier.split(separator: ".").last ?? Substring(identifier))
		}
		return "\(prefix)template.\(last(runtime)).\(last(deviceType))"
	}

	/// Whether the template `udid` was booted to the end of first boot and shut down.
	static func isReady(_ udid: String, in directory: URL) -> Bool {
		FileManager.default.fileExists(atPath: record(udid, in: directory).path)
	}

	static func markReady(_ udid: String, in directory: URL) throws {
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
		try Data().write(to: record(udid, in: directory), options: .atomic)
	}

	private static func record(_ udid: String, in directory: URL) -> URL {
		directory.appendingPathComponent("\(udid).ready")
	}

	/// One template's lock, waited for: a run that finds another preparing the template waits for
	/// it to finish instead of booting it twice or cloning it while it boots. Released when the
	/// value goes, or when the process exits, a crash included.
	final class Lock {
		private let descriptor: Int32

		init(_ name: String, directory: URL) throws {
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
			let key = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
			let file = directory.appendingPathComponent("template-\(key).lock")
			let fd = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
			guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
			guard flock(fd, LOCK_EX) == 0 else {
				let code = POSIXErrorCode(rawValue: errno) ?? .EIO
				close(fd)
				throw POSIXError(code)
			}
			descriptor = fd
		}

		deinit { close(descriptor) }
	}
}

#endif
#endif
