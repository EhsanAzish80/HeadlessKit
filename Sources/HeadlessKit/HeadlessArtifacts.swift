#if DEBUG || HeadlessHost
import Foundation

/// Binary data shared with a local host tool. Pass only the returned ID in commands or state.
/// For a custom endpoint file, use its parent directory as the root here too.
public struct HeadlessArtifacts: Sendable {
	public let directory: URL

	public init(directory: URL = URL.applicationSupportDirectory.appending(path: "Headless")) {
		self.directory = directory
	}

	package static func filename(_ id: String) throws -> String {
		guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id.lowercased() else {
			throw HeadlessError(.invalidArgument, "expected an artifact UUID")
		}
		return "artifact-" + uuid.uuidString.lowercased()
	}

	public func file(for id: String) throws -> URL {
		let url = directory.appendingPathComponent(try Self.filename(id))
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
		guard attributes[.type] as? FileAttributeType == .typeRegular else {
			throw HeadlessError(.invalidArgument, "expected a regular artifact file")
		}
		return url
	}

	/// Copies the file without loading it into the JSON encoder. Publish the ID only on success.
	public func store(_ source: URL) throws -> String {
		let manager = FileManager.default
		guard source.isFileURL, try manager.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeRegular else {
			throw HeadlessError(.invalidArgument, "expected a regular source file")
		}
		try manager.createDirectory(at: directory, withIntermediateDirectories: true)
		let id = UUID().uuidString.lowercased()
		let destination = directory.appendingPathComponent(try Self.filename(id))
		// copyItem inherits the source permissions. Keep the copy private until its mode is
		// final, then publish by moving it on the same volume.
		let staging = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
		try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
		defer { try? manager.removeItem(at: staging) }
		let copy = staging.appendingPathComponent("payload")
		try manager.copyItem(at: source, to: copy)
		try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
		try manager.moveItem(at: copy, to: destination)
		return id
	}

	public func remove(_ id: String) throws {
		try FileManager.default.removeItem(at: file(for: id))
	}
}
#endif
