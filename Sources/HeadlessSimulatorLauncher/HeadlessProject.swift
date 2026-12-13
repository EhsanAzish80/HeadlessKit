//
//  HeadlessProject.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// What the host tooling needs to know about one app. Every requirement except `app` has a default.
public protocol HeadlessProject: Sendable {
	/// The Debug build to install: an iOS Simulator `.app` bundle.
	var app: URL { get }
	/// Default: `CFBundleIdentifier` from `app`'s Info.plist (throws a clear error when unreadable).
	var bundleIdentifier: String { get throws }
	/// Default "headless-". Every device the tool touches is named prefix + installation.
	var devicePrefix: String { get }
	/// How users run the tool, for hints such as "run `<invocation> up` first". Default "headless".
	var invocation: String { get }
	/// Default: `HeadlessScenarios` in the working directory. `test` with no files runs its *.json,
	/// sorted by name.
	var scenariosDirectory: URL { get }
	/// The checked-in navigation map for the static route check. Default nil: `test` and
	/// `test --lint` skip the route checks before the run (the runner still checks routes after each
	/// launch) and still check the schema, the pointers and the `${…}` captures.
	var navigationMap: URL? { get }
	/// Extra `up` options, each filling the same JSON launch block a scenario's `launch` holds.
	/// Default [].
	var upOptions: [HeadlessUpOption] { get }
	/// Runs before any command. Default: nothing.
	func validateWorkingDirectory() throws
	/// `headless build`, and `test` without `--no-build`. `destination` resolves (creating if needed)
	/// installation "a"'s simulator and returns its UDID; call it only after your own preflight.
	/// Default: throws `HeadlessUsageError` saying no build is configured.
	func build(destination: () async throws -> String) async throws
	/// Before every install. Default: nothing.
	func willInstall() throws
	/// A launch block (a scenario's `launch`, or what `up` options built) → the app's arguments and
	/// staging. Default: accepts only
	/// `{"arguments": [String], "environment": {name: String}, "privacy": [String]}`, all optional;
	/// any other key throws (strict, like scenarios).
	func prepareLaunch(_ options: JSONValue) throws -> HeadlessLaunchPreparation
	/// Checks the app's handshake. Throw to refuse: the tool then closes the connection, terminates
	/// the app, and rethrows. Default: nothing.
	func accept(_ hello: ServerHello, appMoves: AppMoves) throws
	/// The longest the tool waits for the app to answer one command: a scenario step, an `exec`, the
	/// reads around an opened link. `test --step-timeout` and `exec --step-timeout` replace it for
	/// one run. Default 660 s: the longest `wait` a session accepts (600 s) and a minute more, so a
	/// `wait` at the ceiling still ends in the app, with its own `timeout` response. Keep it above
	/// the longest `wait` and the slowest action the scenarios use.
	var stepTimeout: Duration { get }
}

/// What one launch passes to the app — arguments and environment — and what it puts in the app's
/// container first.
public struct HeadlessLaunchPreparation: Sendable {
	public var requiredCapabilities: [String] = []
	var resources: SimulatorResources?
	/// The app's launch arguments, after the ones that request headless mode. None may contain a
	/// NUL character.
	public var arguments: [String]
	/// The app's environment variables, added to the ones it would have anyway, on every launch,
	/// relaunches included. A name is non-empty and has no "="; neither a name nor a value contains
	/// a NUL character. Default: none.
	public var environment: [String: String] = [:]
	/// The privacy services granted to the app before every launch, relaunches included, so a
	/// headless launch meets no system permission prompt: `simctl privacy <device> grant <service>
	/// <bundle identifier>` for each, in order, after the install. The names are `simctl`'s
	/// ("location", "photos", "contacts", …) and it is `simctl` that refuses one it does not know.
	/// A name is non-empty, does not start with "-" and has no NUL character. Default: none.
	public var privacy: [String] = []
	/// Runs before every launch, relaunches included, with the app's data container (the directory
	/// `simctl get_app_container … data` reports; it exists once the app is installed). Nil: nothing
	/// to stage, and the container is not looked up.
	public var stage: (@Sendable (_ dataContainer: URL) throws -> Void)?

	public init(arguments: [String] = [], stage: (@Sendable (_ dataContainer: URL) throws -> Void)? = nil) {
		self.arguments = arguments
		self.stage = stage
	}

	public init(
		arguments: [String] = [],
		environment: [String: String],
		stage: (@Sendable (_ dataContainer: URL) throws -> Void)? = nil
	) {
		self.arguments = arguments
		self.environment = environment
		self.stage = stage
	}
}

/// One extra `up` option: `--<name> <value>`, which fills the launch block `up` hands to
/// `prepareLaunch`.
public struct HeadlessUpOption: Sendable {
	/// Without dashes, e.g. "flag" → `--flag`.
	public let name: String
	public let help: String
	/// Whether the option may be given more than once; `apply` then runs once per value, in order.
	public let isRepeatable: Bool
	/// Adds `value` to the launch block. Throw `HeadlessUsageError` for a value the option refuses.
	public let apply: @Sendable (_ launch: inout [String: JSONValue], _ value: String) throws -> Void

	public init(
		_ name: String,
		help: String,
		repeatable: Bool = false,
		apply: @escaping @Sendable (_ launch: inout [String: JSONValue], _ value: String) throws -> Void
	) {
		self.name = name
		self.help = help
		self.isRepeatable = repeatable
		self.apply = apply
	}
}

/// A command line or configuration the tool cannot use; exits 64.
public struct HeadlessUsageError: Error, CustomStringConvertible {
	public let description: String

	public init(_ description: String) {
		self.description = description
	}
}

extension HeadlessProject {

	public var bundleIdentifier: String {
		get throws { try HeadlessProjectDefaults.bundleIdentifier(of: app) }
	}

	public var devicePrefix: String { "headless-" }

	public var invocation: String { "headless" }

	public var scenariosDirectory: URL {
		URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("HeadlessScenarios", isDirectory: true)
	}

	public var navigationMap: URL? { nil }

	public var upOptions: [HeadlessUpOption] { [] }

	public func validateWorkingDirectory() throws {}

	public func build(destination: () async throws -> String) async throws {
		throw HeadlessUsageError("no build is configured; build the app yourself and run `\(invocation) test --no-build`")
	}

	public func willInstall() throws {}

	public func prepareLaunch(_ options: JSONValue) throws -> HeadlessLaunchPreparation {
		try HeadlessProjectDefaults.prepareLaunch(options)
	}

	public func accept(_ hello: ServerHello, appMoves: AppMoves) throws {}

	public var stepTimeout: Duration { HeadlessProjectDefaults.stepTimeout }
}

/// The protocol's defaults, also used by `HeadlessProjectFile` when a key is absent.
enum HeadlessProjectDefaults {

	struct Invalid: Error, CustomStringConvertible {
		let description: String
	}

	/// What `HeadlessClient` waits by default: a `wait` may run for the session's maximum and must
	/// still answer in the app, with a response.
	static let stepTimeout: Duration = HeadlessSession.maximumWaitTimeout + .seconds(60)

	/// The longest step timeout accepted, in seconds: a day. A number far beyond it is a typo, and
	/// one too large for a `Duration` would trap.
	static let longestStepTimeout: Double = 86_400

	/// A step timeout given in seconds, as `headless.json` and `--step-timeout` write it; nil for
	/// anything but a number above 0 and at most `longestStepTimeout`.
	static func stepTimeout(seconds: Double) -> Duration? {
		guard seconds.isFinite, seconds > 0, seconds <= longestStepTimeout else { return nil }
		return .milliseconds(Int64((seconds * 1000).rounded(.up)))
	}

	/// `duration` in seconds as a message shows it: `5 s`, `0.3 s`, `660 s`.
	static func seconds(_ duration: Duration) -> String {
		let seconds = secondsValue(duration)
		return seconds == seconds.rounded() ? "\(Int(seconds)) s" : "\(seconds) s"
	}

	static func secondsValue(_ duration: Duration) -> Double {
		Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
	}

	static func bundleIdentifier(of app: URL) throws -> String {
		let plist = app.appendingPathComponent("Info.plist")
		let info: Any
		do {
			info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
		} catch {
			throw Invalid(description: "cannot read the bundle identifier from \(plist.path): \(error)")
		}
		guard let identifier = (info as? [String: Any])?["CFBundleIdentifier"] as? String, identifier.isEmpty == false else {
			throw Invalid(description: "\(plist.path) has no CFBundleIdentifier")
		}
		return identifier
	}

	/// `{"arguments": [String], "environment": {name: String}, "privacy": [String]}`, all optional;
	/// anything else is refused, as the scenario format refuses an unknown key.
	static func prepareLaunch(_ options: JSONValue) throws -> HeadlessLaunchPreparation {
		guard let members = options.objectValue else {
			throw Invalid(description: "launch options must be an object")
		}
		let unknown = Set(members.keys).subtracting(["arguments", "environment", "privacy"])
		guard unknown.isEmpty else {
			throw Invalid(description: "unknown launch option(s): \(unknown.sorted().joined(separator: ", ")); only \"arguments\", \"environment\" and \"privacy\" are accepted")
		}
		var preparation = HeadlessLaunchPreparation()
		if let arguments = members["arguments"] {
			guard let entries = arguments.arrayValue else {
				throw Invalid(description: "arguments must be an array of strings, got \(kind(of: arguments))")
			}
			preparation.arguments = try entries.enumerated().map { index, entry in
				guard let text = entry.stringValue else {
					throw Invalid(description: "arguments[\(index)] must be a string, got \(kind(of: entry))")
				}
				return text
			}
			try checkArguments(preparation.arguments)
		}
		if let environment = members["environment"] {
			guard let variables = environment.objectValue else {
				throw Invalid(description: "environment must be an object mapping a variable's name to its string value, got \(kind(of: environment))")
			}
			// In name order, so the same file reports the same variable every time.
			for name in variables.keys.sorted() {
				guard let text = variables[name]?.stringValue else {
					throw Invalid(description: "environment: the value of \(displayName(name)) must be a string, got \(variables[name].map(kind(of:)) ?? "nothing")")
				}
				preparation.environment[name] = text
			}
			try checkEnvironment(preparation.environment)
		}
		if let privacy = members["privacy"] {
			guard let entries = privacy.arrayValue else {
				throw Invalid(description: "privacy must be an array of service names, such as [\"location\"], got \(kind(of: privacy))")
			}
			preparation.privacy = try entries.enumerated().map { index, entry in
				guard let service = entry.stringValue else {
					throw Invalid(description: "privacy[\(index)] must be a string, got \(kind(of: entry))")
				}
				return service
			}
			try checkPrivacy(preparation.privacy)
		}
		return preparation
	}

	/// What a JSON value is, for a message that says what was found where a type was expected. A
	/// launch block holds an environment's values, so a message never quotes what it was given.
	static func kind(of value: JSONValue) -> String {
		switch value {
		case .null: "null"
		case .bool: "a boolean"
		case .number: "a number"
		case .string: "a string"
		case .array: "an array"
		case .object: "an object"
		}
	}

	/// A variable's name as a message may show it. One with "=" is not shown: whoever wrote
	/// `"TOKEN=abc": ""` put the value in the name.
	static func displayName(_ name: String) -> String {
		name.isEmpty || name.contains("=") || name.contains("\0") ? "a variable" : name
	}

	/// Refuses a service name `simctl privacy` could not take as one: empty, read as an option
	/// (a leading "-"), or cut short by a NUL character. Whether the name is a service is `simctl`'s
	/// to say, when the grant runs: the list is its own and grows with the system.
	static func checkPrivacy(_ services: [String]) throws {
		for (index, service) in services.enumerated() {
			guard service.isEmpty == false, service.hasPrefix("-") == false, service.contains("\0") == false else {
				throw Invalid(description: "privacy[\(index)] is not a service name (empty, starting with \"-\", or holding a NUL character); use the names `xcrun simctl privacy` lists, such as \"location\"")
			}
		}
	}

	/// Refuses an argument with a NUL character: a process's argument ends at the first one, so the
	/// app would receive something other than what was written.
	static func checkArguments(_ arguments: [String]) throws {
		for (index, argument) in arguments.enumerated() where argument.contains("\0") {
			throw Invalid(description: "arguments[\(index)] must not contain a NUL character")
		}
	}

	/// Refuses a variable the app could not receive as written: a name that is empty or has "=",
	/// which ends a name, and a name or a value with a NUL character, which ends either.
	static func checkEnvironment(_ environment: [String: String]) throws {
		for name in environment.keys.sorted() {
			guard name.isEmpty == false, name.contains("=") == false, name.contains("\0") == false else {
				// The name is not quoted: with "=" in it, it holds what was meant as the value.
				throw Invalid(description: "environment: a variable's name must be non-empty and must not contain \"=\" or a NUL character")
			}
			guard environment[name]?.contains("\0") != true else {
				throw Invalid(description: "environment: the value of \(name) must not contain a NUL character")
			}
		}
	}
}

#endif
#endif
