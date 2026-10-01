//
//  HeadlessProjectFile.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// `headless.json` in the working directory: the whole configuration of a project that writes no
/// host code.
///
/// ```json
/// { "app": ".build/Debug-iphonesimulator/Counter.app",
///   "build": ["xcodebuild", "-scheme", "Counter", "-destination", "id={destination}", "build"] }
/// ```
///
/// Keys: "app" (required, relative to the working directory), "build" (argv array, no shell; the
/// literal "{destination}" in any element is replaced by the UDID), "bundleIdentifier",
/// "devicePrefix", "scenarios", "map". Unknown keys are an error.
public struct HeadlessProjectFile: HeadlessProject, Decodable {

	public static let fileName = "headless.json"

	public let app: URL
	public let devicePrefix: String
	public let scenariosDirectory: URL
	public let navigationMap: URL?
	private let buildCommand: [String]?
	private let bundleIdentifierOverride: String?
	/// Where relative paths resolve and the build runs.
	private let directory: URL

	/// The placeholder `build` elements may contain.
	static let destinationPlaceholder = "{destination}"

	/// Reads `headless.json` from `directory`. A missing or unusable file is a usage error naming it.
	public static func load(
		from directory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
	) throws -> HeadlessProjectFile {
		let file = directory.appendingPathComponent(fileName)
		guard FileManager.default.fileExists(atPath: file.path) else {
			throw HeadlessUsageError("no \(fileName) in \(directory.path); create one naming at least the \"app\" to install")
		}
		let decoder = JSONDecoder()
		decoder.userInfo[directoryKey] = directory
		do {
			return try decoder.decode(HeadlessProjectFile.self, from: Data(contentsOf: file))
		} catch let error as HeadlessUsageError {
			throw HeadlessUsageError("\(file.path): \(error.description)")
		} catch {
			throw HeadlessUsageError("\(file.path) is not a usable \(fileName): \(error)")
		}
	}

	private static let directoryKey = CodingUserInfoKey(rawValue: "HeadlessProjectFile.directory")!

	private struct Key: CodingKey {
		let stringValue: String
		var intValue: Int? { nil }
		init(stringValue: String) { self.stringValue = stringValue }
		init?(intValue: Int) { nil }
	}

	private static let keys: Set<String> = ["app", "build", "bundleIdentifier", "devicePrefix", "scenarios", "map"]

	/// Relative paths resolve against the directory `load` read the file from, else the working directory.
	public init(from decoder: any Decoder) throws {
		let directory = decoder.userInfo[Self.directoryKey] as? URL
			?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
		let container = try decoder.container(keyedBy: Key.self)
		let unknown = Set(container.allKeys.map(\.stringValue)).subtracting(Self.keys)
		guard unknown.isEmpty else {
			throw HeadlessUsageError("unknown key(s) \(unknown.sorted().joined(separator: ", ")); use \(Self.keys.sorted().joined(separator: ", "))")
		}
		func path(_ name: String) throws -> URL? {
			try container.decodeIfPresent(String.self, forKey: Key(stringValue: name)).map {
				URL(fileURLWithPath: $0, relativeTo: directory).standardizedFileURL
			}
		}
		guard let app = try path("app") else {
			throw HeadlessUsageError("\"app\" is required: the iOS Simulator .app bundle to install, relative to \(directory.path)")
		}
		let build = try container.decodeIfPresent([String].self, forKey: Key(stringValue: "build"))
		if let build, build.isEmpty {
			throw HeadlessUsageError("\"build\" must name a program to run")
		}
		self.app = app
		self.buildCommand = build
		self.bundleIdentifierOverride = try container.decodeIfPresent(String.self, forKey: Key(stringValue: "bundleIdentifier"))
		self.devicePrefix = try container.decodeIfPresent(String.self, forKey: Key(stringValue: "devicePrefix")) ?? "headless-"
		self.scenariosDirectory = try path("scenarios") ?? directory.appendingPathComponent("HeadlessScenarios", isDirectory: true)
		self.navigationMap = try path("map")
		self.directory = directory
	}

	public var bundleIdentifier: String {
		get throws { try bundleIdentifierOverride ?? HeadlessProjectDefaults.bundleIdentifier(of: app) }
	}

	/// Runs the "build" argv in the file's directory, its output passed through, with the tool's
	/// environment less what targets the host (`buildEnvironment(from:)`); without one, the
	/// protocol's default refusal.
	public func build(destination: () async throws -> String) async throws {
		guard let buildCommand else {
			throw HeadlessUsageError("no build is configured; add \"build\" to \(Self.fileName), or build the app yourself and run `\(invocation) test --no-build`")
		}
		let usesDestination = buildCommand.contains { $0.contains(Self.destinationPlaceholder) }
		let arguments = Self.substitute(buildCommand, destination: usesDestination ? try await destination() : "")
		let task = Process()
		// `env` finds a bare program name on PATH, as a shell would, without a shell's parsing.
		task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
		task.arguments = arguments
		task.currentDirectoryURL = directory
		task.environment = Self.buildEnvironment(from: ProcessInfo.processInfo.environment)
		try task.run()
		task.waitUntilExit()
		guard task.terminationStatus == 0 else {
			throw BuildFailed(status: task.terminationStatus)
		}
	}

	struct BuildFailed: Error, CustomStringConvertible {
		let status: Int32
		var description: String { "build failed with exit code \(status)" }
	}

	/// The variables the build must not inherit: under `swift run`, SwiftPM sets them for the macOS
	/// host, and an iOS Simulator `xcodebuild` that inherits them builds against the macOS sysroot
	/// ("using sysroot for 'macOS …' but targeting '…-ios…-simulator'").
	static let hostOnlyVariables: Set<String> = ["SDKROOT", "CPATH", "LIBRARY_PATH"]

	/// `environment` without `hostOnlyVariables`; everything else, PATH included, passes through.
	static func buildEnvironment(from environment: [String: String]) -> [String: String] {
		environment.filter { hostOnlyVariables.contains($0.key) == false }
	}

	/// `arguments` with every "{destination}" replaced by the device's UDID.
	static func substitute(_ arguments: [String], destination: String) -> [String] {
		arguments.map { $0.replacingOccurrences(of: destinationPlaceholder, with: destination) }
	}
}

#endif
#endif
