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
/// "devicePrefix", "scenarios", "map", "launch", "stepTimeout". Unknown keys are an error.
///
/// "launch" is the project-wide launch block, the same shape as a scenario's: what `up` and every
/// scenario launch start from. A launch block may also "stage" fixture files into the app's
/// container; see `prepareLaunch(_:)`.
///
/// "stepTimeout" is how long the tool waits for the app to answer one command, in seconds: a number
/// above 0. Absent, it is the protocol's default, 660.
public struct HeadlessProjectFile: HeadlessProject, Decodable {

	public static let fileName = "headless.json"

	public let app: URL
	public let devicePrefix: String
	public let scenariosDirectory: URL
	public let navigationMap: URL?
	public let stepTimeout: Duration
	private let buildCommand: [String]?
	private let bundleIdentifierOverride: String?
	/// The project-wide launch block ("launch"), by field; empty when the file has none.
	private let launchDefaults: [String: JSONValue]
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

	/// Every key the file may hold. Not private: `DocsReferenceTests` holds the README to it.
	static let keys: Set<String> = ["app", "build", "bundleIdentifier", "devicePrefix", "scenarios", "map", "launch", "stepTimeout"]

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
		// Present is asked first, and the value decoded as any JSON value: `null` is then refused
		// like a string or a boolean, not taken for an absent key and the default.
		if container.contains(Key(stringValue: "stepTimeout")) {
			let given = try container.decode(JSONValue.self, forKey: Key(stringValue: "stepTimeout"))
			guard case .number(let seconds) = given, let timeout = HeadlessProjectDefaults.stepTimeout(seconds: seconds) else {
				throw HeadlessUsageError("\"stepTimeout\" must be a number of seconds above 0 and at most \(Int(HeadlessProjectDefaults.longestStepTimeout)): how long the tool waits for the app to answer one command (default \(HeadlessProjectDefaults.seconds(HeadlessProjectDefaults.stepTimeout)))")
			}
			self.stepTimeout = timeout
		} else {
			self.stepTimeout = HeadlessProjectDefaults.stepTimeout
		}
		let launch = try container.decodeIfPresent(JSONValue.self, forKey: Key(stringValue: "launch")) ?? .object([:])
		guard let launchDefaults = launch.objectValue else {
			throw HeadlessUsageError("\"launch\" must be an object: the launch block every launch starts from, got \(HeadlessProjectDefaults.kind(of: launch))")
		}
		self.launchDefaults = launchDefaults
		self.directory = directory
		// Now, not at the first launch: a default that cannot be used fails before anything is built.
		do {
			try HeadlessSimulator.refuseReservedArguments(try prepareLaunch(.object([:])).arguments)
		} catch let error as HeadlessProjectDefaults.Invalid {
			throw HeadlessUsageError("\"launch\": \(error.description)")
		}
	}

	public var bundleIdentifier: String {
		get throws { try bundleIdentifierOverride ?? HeadlessProjectDefaults.bundleIdentifier(of: app) }
	}

	/// Runs the "build" argv in the file's directory, its output passed through, with the tool's
	/// environment less what targets the host (`buildEnvironment(from:)`); without one, the
	/// protocol's default refusal.
	public func build(destination: () async throws -> String) async throws {
		try await build(destination: destination, output: nil)
	}

	/// `build(destination:)` with the command's standard output and standard error written to
	/// `output` instead of passed through, when one is given: `test` keeps a build that succeeds
	/// quiet. A file's handle, never a pipe: nothing reads it while the build runs.
	func build(destination: () async throws -> String, output: FileHandle?) async throws {
		try runBuild(try await resolvedBuildCommand(destination: destination), output: output)
	}

	/// The "build" argv with every "{destination}" replaced: `destination` is asked for only when
	/// an element names it, and once. What the build runs and what the checkout scan reads.
	func resolvedBuildCommand(destination: () async throws -> String) async throws -> [String] {
		guard let buildCommand else {
			throw HeadlessUsageError("no build is configured; add \"build\" to \(Self.fileName), or build the app yourself and run `\(invocation) test --no-build`")
		}
		let usesDestination = buildCommand.contains { $0.contains(Self.destinationPlaceholder) }
		return Self.substitute(buildCommand, destination: usesDestination ? try await destination() : "")
	}

	/// Runs `arguments`, a `resolvedBuildCommand(destination:)`, as `build(destination:output:)` does.
	func runBuild(_ arguments: [String], output: FileHandle?) throws {
		let task = Process()
		// `env` finds a bare program name on PATH, as a shell would, without a shell's parsing.
		task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
		task.arguments = arguments
		task.currentDirectoryURL = directory
		task.environment = Self.buildEnvironment(from: ProcessInfo.processInfo.environment)
		if let output {
			task.standardOutput = output
			task.standardError = output
		}
		try task.run()
		task.waitUntilExit()
		guard task.terminationStatus == 0 else {
			throw BuildFailed(status: task.terminationStatus)
		}
	}

	/// One warning per package checkout of the build's own that has modified files, before the build
	/// uses them: an app's lint or format build phase run over every source it can see (`swiftlint
	/// --fix`) rewrites the packages' checkouts too. The build then compiles what was rewritten.
	///
	/// `arguments` is the build's argv as it runs (`resolvedBuildCommand(destination:)`). Its own
	/// checkouts are `checkouts` in the directory it names with `-clonedSourcePackagesDirPath`, else
	/// in `SourcePackages` of its `-derivedDataPath`; one that names neither uses Xcode's shared
	/// DerivedData, which is not the tool's to read. A checkout is modified when `git status` lists a
	/// tracked file as changed; one without its own `.git`, or that git cannot read, is passed over.
	/// The look has `scan`'s budget (`CheckoutScan`); past it, one line says what was not looked at.
	func modifiedCheckoutWarnings(in arguments: [String], scan: CheckoutScan) -> [String] {
		guard let checkouts = Self.checkoutsDirectory(of: arguments, in: directory),
			  let entries = try? FileManager.default.contentsOfDirectory(at: checkouts, includingPropertiesForKeys: nil) else { return [] }
		// Named under `checkouts` as the build command spells it: the listing resolves symlinks.
		let names = entries.map(\.lastPathComponent).sorted()
		let findings = scan.findings(names.map { checkouts.appendingPathComponent($0, isDirectory: true) })
		var warnings: [String] = findings.compactMap { checkout, finding in
			guard case .modified(let files) = finding, files > 0 else { return nil }
			return "warning: the package checkout \(checkout.lastPathComponent) has \(files) modified file\(files == 1 ? ", which the build uses as it is" : "s, which the build uses as they are"): "
				+ "a build phase may have rewritten the checkout (a lint or format step such as `swiftlint --fix` that does not exclude \(checkouts.path)). "
				+ "`git -C \(checkout.path) status` lists the changes; `git -C \(checkout.path) checkout .` undoes them"
		}
		let looked = findings.filter { $0.finding != .overdue }.count
		if looked < names.count {
			warnings.append("warning: \(names.count - looked) of \(names.count) package checkouts in \(checkouts.path) were not looked at for modified files within \(scan.budget); the build goes ahead")
		}
		return warnings
	}

	/// Where the build command keeps its package checkouts: the `-clonedSourcePackagesDirPath`
	/// directory's `checkouts`, else `SourcePackages/checkouts` in the `-derivedDataPath`, each
	/// relative to `directory`; nil when it names neither.
	static func checkoutsDirectory(of command: [String], in directory: URL) -> URL? {
		func value(of option: String) -> String? {
			command.firstIndex(of: option).flatMap { command.index(after: $0) < command.endIndex ? command[command.index(after: $0)] : nil }
		}
		if let cloned = value(of: "-clonedSourcePackagesDirPath") {
			return URL(fileURLWithPath: cloned, relativeTo: directory).appendingPathComponent("checkouts", isDirectory: true).standardizedFileURL
		}
		if let derived = value(of: "-derivedDataPath") {
			return URL(fileURLWithPath: derived, relativeTo: directory).appendingPathComponent("SourcePackages/checkouts", isDirectory: true).standardizedFileURL
		}
		return nil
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

	// MARK: - Launch staging

	/// The protocol's launch block plus staging, Simulator resources and capability requirements.
	/// `{"arguments": [String], "environment": {name: String}, "privacy": [String],
	/// "stage": {destination: source}, "resources": {...}, "requires": [String]}`. All are optional.
	///
	/// `options` is laid over the file's own "launch" (`effectiveLaunch(_:)`): a field `options`
	/// leaves out is the project's, and a field it has replaces the project's whole.
	///
	/// Each "stage" entry copies `source` (relative to the directory of `headless.json`, and inside
	/// it once symlinks are resolved) to `destination` (relative to the app's data container, e.g.
	/// "Documents/sync-ups.json"; no "." or ".." components), creating intermediate directories.
	/// Everything checkable without a device is checked here; the container side is checked when the
	/// entries are copied, and each source is checked again just before its copy. Entries are copied in destination order, before every launch, relaunches
	/// included: a staged path is overwritten on each one, so stage nothing the app is expected to
	/// keep across a relaunch.
	///
	/// - A file source replaces an existing file; onto an existing directory it is refused.
	/// - A directory source ("Documents/fixtures": "HeadlessFixtures") replaces the destination
	///   whole: whatever is there — a directory with everything in it, a file, a link — is removed,
	///   then the directory is copied. Nothing is merged, and an empty source leaves an empty
	///   directory. Nothing inside the source may be a symlink (a copy would carry the link, not what
	///   it points to): one anywhere inside is refused, here and again when it is copied.
	public func prepareLaunch(_ options: JSONValue) throws -> HeadlessLaunchPreparation {
		guard let given = options.objectValue else {
			throw HeadlessProjectDefaults.Invalid(description: "launch options must be an object")
		}
		var members = effectiveLaunch(given)
		let resources = members.removeValue(forKey: "resources")
		let requires = members.removeValue(forKey: "requires")
		let unknown = Set(members.keys).subtracting(["arguments", "environment", "privacy", "stage"])
		guard unknown.isEmpty else {
			throw HeadlessProjectDefaults.Invalid(description: "unknown launch option(s): \(unknown.sorted().joined(separator: ", ")); use arguments, environment, privacy, stage, resources or requires")
		}
		let stage = members.removeValue(forKey: "stage")
		var preparation = try HeadlessProjectDefaults.prepareLaunch(.object(members))
		if let resources {
			preparation.resources = try SimulatorResources(resources, directory: directory)
			if let locale = preparation.resources?.locale {
				guard !preparation.arguments.contains("-AppleLocale") else {
					throw HeadlessUsageError("use only one of resources.locale and -AppleLocale")
				}
				preparation.arguments += ["-AppleLocale", locale]
			}
		}
		if let requires {
			guard let names = requires.arrayValue, names.allSatisfy({ $0.stringValue?.isEmpty == false }) else {
				throw HeadlessUsageError("requires expects an array of capability names")
			}
			preparation.requiredCapabilities = names.compactMap(\.stringValue)
		}
		if let stage {
			let entries = try Self.stagedEntries(stage, directory: directory)
			if entries.isEmpty == false {
				preparation.stage = { container in try Self.stage(entries, into: container) }
			}
		}
		return preparation
	}

	/// The block a launch uses: `options` over the project-wide "launch", field by field. A field
	/// `options` does not have is the project's; one it has replaces the project's whole, `[]` and
	/// `{}` included, which is how a scenario opts out. Nothing is merged inside a field.
	func effectiveLaunch(_ options: [String: JSONValue]) -> [String: JSONValue] {
		launchDefaults.merging(options) { _, given in given }
	}

	/// The effective block as `up` prints it: `environment` as its variables' names, sorted, never
	/// their values (the output may be logged or pasted). Nil when the block is empty.
	func printedLaunch(_ options: [String: JSONValue]) -> JSONValue? {
		var block = effectiveLaunch(options)
		guard block.isEmpty == false else { return nil }
		if let environment = block["environment"]?.objectValue {
			block["environment"] = .array(environment.keys.sorted().map(JSONValue.string))
		}
		return .object(block)
	}

	/// One "stage" entry — a file or a directory — its source already resolved and checked.
	struct StagedEntry: Sendable, Equatable {
		/// As written: relative to the data container.
		let destination: String
		/// Absolute, symlinks resolved.
		let source: String
		/// Whether `source` is a directory, copied with everything in it.
		let isDirectory: Bool
		/// The `headless.json` directory `source` was found inside: absolute, symlinks resolved.
		let root: String
	}

	/// The first symlink anywhere inside `directory`, as an absolute path; nil when there is none.
	/// The walk does not follow links, and skips nothing: a hidden entry is copied too.
	static func firstSymlink(inside directory: String) throws -> String? {
		var failure: (any Error)?
		let entries = FileManager.default.enumerator(
			at: URL(fileURLWithPath: directory, isDirectory: true),
			includingPropertiesForKeys: [.isSymbolicLinkKey],
			options: [],
			errorHandler: { _, error in
				failure = error
				return false
			}
		)
		while let entry = entries?.nextObject() as? URL {
			if try entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
				return entry.path
			}
		}
		if let failure { throw failure }
		return nil
	}

	/// The "stage" object's entries, sorted by destination, each checked as far as it can be
	/// without the container.
	static func stagedEntries(_ stage: JSONValue, directory: URL) throws -> [StagedEntry] {
		func invalid(_ reason: String) -> HeadlessProjectDefaults.Invalid {
			HeadlessProjectDefaults.Invalid(description: "launch stage: \(reason)")
		}
		guard let entries = stage.objectValue else {
			throw invalid("must be an object mapping a destination in the app's data container to a source file or directory, got \(HeadlessProjectDefaults.kind(of: stage))")
		}
		guard entries.isEmpty == false else { return [] }
		guard let root = realPath(directory.path) else {
			throw invalid("cannot resolve the \(fileName) directory \(directory.path)")
		}
		return try entries.keys.sorted().map { destination in
			func refuse(_ reason: String) -> HeadlessProjectDefaults.Invalid {
				invalid("\"\(destination)\": \(reason)")
			}
			_ = try relativeComponents(destination, refuse: { refuse("the destination \($0)") })
			guard let source = entries[destination]?.stringValue else {
				throw refuse("the source must be a string (a file or directory relative to \(directory.path)), got \(entries[destination].map(HeadlessProjectDefaults.kind(of:)) ?? "nothing")")
			}
			guard source.isEmpty == false else {
				throw refuse("the source is empty")
			}
			guard source.hasPrefix("/") == false else {
				throw refuse("the source \(source) must be relative to the \(fileName) directory \(directory.path)")
			}
			let unresolved = directory.appendingPathComponent(source).path
			guard let resolved = realPath(unresolved) else {
				throw refuse("the source \(unresolved) does not exist")
			}
			guard isWithin(resolved, root) else {
				throw refuse("the source \(source) resolves to \(resolved), outside the \(fileName) directory \(root)")
			}
			var isDirectory: ObjCBool = false
			guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory) else {
				throw refuse("the source \(unresolved) does not exist")
			}
			if isDirectory.boolValue {
				try refuseSymlinks(inside: resolved, refuse: refuse)
			}
			return StagedEntry(destination: destination, source: resolved, isDirectory: isDirectory.boolValue, root: root)
		}
	}

	/// Refuses a source directory with a symlink anywhere inside it: `copyItem` copies a link as a
	/// link, so the app would be handed a path into the host, not the fixture.
	private static func refuseSymlinks(inside source: String, refuse: (String) -> HeadlessProjectDefaults.Invalid) throws {
		let link: String?
		do {
			link = try firstSymlink(inside: source)
		} catch {
			throw refuse("cannot read the source directory \(source): \(error.localizedDescription)")
		}
		if let link {
			throw refuse("the source directory \(source) contains a symlink, \(link); a staged directory must hold only files and directories")
		}
	}

	/// Checks `entry`'s source again, as it is now: the launch block was read a while ago — a build,
	/// an erase and an install may lie in between. The path must still be what was prepared: not a
	/// symlink itself, the same kind (a file or a directory), reached through no symlink (it resolves
	/// to itself), and inside the project directory; a directory must still hold no symlink.
	///
	/// A check, then a copy: it does not stop a writer that changes the source while it is copied.
	static func recheckSource(_ entry: StagedEntry, refuse: (String) -> HeadlessProjectDefaults.Invalid) throws {
		var status = stat()
		guard lstat(entry.source, &status) == 0 else {
			throw refuse("the source \(entry.source) no longer exists")
		}
		let kind = status.st_mode & S_IFMT
		guard kind != S_IFLNK else {
			throw refuse("the source \(entry.source) has become a symlink since the launch block was read")
		}
		guard kind == (entry.isDirectory ? S_IFDIR : S_IFREG) else {
			throw refuse("the source \(entry.source) is no longer a \(entry.isDirectory ? "directory" : "file")")
		}
		guard let resolved = realPath(entry.source) else {
			throw refuse("the source \(entry.source) no longer exists")
		}
		guard resolved == entry.source, isWithin(resolved, entry.root) else {
			throw refuse("the source \(entry.source) now resolves to \(resolved); it must still be the path that was read, inside \(entry.root)")
		}
		if entry.isDirectory {
			try refuseSymlinks(inside: entry.source, refuse: refuse)
		}
	}

	/// Copies `entries` into `container`, in order. Each destination's deepest existing ancestor
	/// directory must resolve inside the resolved container, so a symlinked directory in the
	/// container cannot lead the copy outside it; the destination itself is replaced, never followed.
	/// Each source is checked again immediately before its copy (`recheckSource`); a directory then
	/// replaces the destination whole.
	static func stage(_ files: [StagedEntry], into container: URL) throws {
		guard let root = realPath(container.path) else {
			throw HeadlessProjectDefaults.Invalid(description: "launch stage: cannot resolve the app's data container \(container.path)")
		}
		let manager = FileManager.default
		for file in files {
			func refuse(_ reason: String) -> HeadlessProjectDefaults.Invalid {
				HeadlessProjectDefaults.Invalid(description: "launch stage: \"\(file.destination)\": \(reason)")
			}
			let components = try relativeComponents(file.destination, refuse: { refuse("the destination \($0)") })
			let target = components.reduce(container) { $0.appendingPathComponent($1) }
			// The copy writes into the destination's parent, so its deepest existing ancestor
			// directory is resolved, every symlink above it included, and must be inside. The
			// destination itself is never followed: an existing one, a symlink included, is removed
			// and replaced. The container itself (no components) exists: it was resolved above.
			for count in stride(from: components.count - 1, through: 0, by: -1) {
				let path = components.prefix(count).reduce(container) { $0.appendingPathComponent($1) }.path
				guard let resolved = realPath(path) else { continue }
				guard isWithin(resolved, root) else {
					throw refuse("\(path) resolves to \(resolved), outside the app's data container \(root)")
				}
				break
			}
			// Again, before anything at the destination is removed: the source may have changed since
			// the launch block was read.
			try recheckSource(file, refuse: refuse)
			do {
				// attributesOfItem does not follow a final symlink, so a dangling link is replaced too.
				if let attributes = try? manager.attributesOfItem(atPath: target.path) {
					// A directory replaces whatever is there, whole; a file replaces only a file.
					if file.isDirectory == false, attributes[.type] as? FileAttributeType == .typeDirectory {
						throw refuse("\(target.path) is a directory; only a directory source can replace it")
					}
					try manager.removeItem(at: target)
				}
				try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
				try manager.copyItem(at: URL(fileURLWithPath: file.source), to: target)
			} catch let error as HeadlessProjectDefaults.Invalid {
				throw error
			} catch {
				throw refuse("cannot copy \(file.source) to \(target.path): \(error.localizedDescription)")
			}
		}
	}

	/// `path`'s non-empty components; refuses an empty or absolute path and "." or ".." components.
	private static func relativeComponents(_ path: String, refuse: (String) -> HeadlessProjectDefaults.Invalid) throws -> [String] {
		guard path.hasPrefix("/") == false else {
			throw refuse("must be relative to the app's data container, not absolute")
		}
		let components = path.split(separator: "/").map(String.init)
		guard components.isEmpty == false else {
			throw refuse("is empty")
		}
		guard components.contains(where: { $0 == "." || $0 == ".." }) == false else {
			throw refuse("must not contain \".\" or \"..\" components")
		}
		return components
	}

	/// `path` with every symlink resolved, or nil when nothing exists there.
	static func realPath(_ path: String) -> String? {
		guard let resolved = realpath(path, nil) else { return nil }
		defer { free(resolved) }
		return String(cString: resolved)
	}

	/// Whether `path` is `root` or inside it, compared by path components (so "/repo/foobar" is not
	/// inside "/repo/foo").
	static func isWithin(_ path: String, _ root: String) -> Bool {
		let pathComponents = URL(fileURLWithPath: path).pathComponents
		let rootComponents = URL(fileURLWithPath: root).pathComponents
		return pathComponents.count >= rootComponents.count && Array(pathComponents.prefix(rootComponents.count)) == rootComponents
	}
}

#endif
#endif
