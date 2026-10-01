//
//  HeadlessToolCommand.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// One `headless` command line, read: the subcommand and its options.
///
/// Options take `--name value` or `--name=value`; `--` ends them. An unknown option, a missing or
/// unusable value, a stray argument or a single-valued option given twice is a usage error.
enum HeadlessToolCommand: Equatable {
	case help
	case build
	/// `launch` is the block the project's `up` options built, as a scenario's `launch` holds it.
	case up(installation: String, appMoves: AppMoves, launch: [String: JSONValue])
	/// `command` is already read and checked against `format`.
	case exec(installation: String, format: HeadlessExecFormat, command: Command)
	case down(installation: String)
	case reset(installation: String)
	/// `report` is the file `--report` names, relative to the working directory. `coverage` prints
	/// the adapter action coverage after the run.
	case test(noBuild: Bool, lint: Bool, coverage: Bool, appMoves: AppMoves, report: String?, files: [String])

	static func parse(_ arguments: [String], upOptions: [HeadlessUpOption]) throws -> HeadlessToolCommand {
		try checkNames(of: upOptions)
		guard let verb = arguments.first else { return .help }
		let rest = Array(arguments.dropFirst())
		switch verb {
		case "help", "-h", "--help":
			return .help
		case "build":
			let scanned = try scan(rest, options: [], positionals: .none)
			return scanned.isHelp ? .help : .build
		case "up":
			let scanned = try scan(rest, options: [.state, .appMoves] + upOptions.map(OptionSpec.init), positionals: .none)
			if scanned.isHelp { return .help }
			var launch: [String: JSONValue] = [:]
			// In the project's order, each option's values in the order given.
			for option in upOptions {
				for value in scanned.values[option.name] ?? [] {
					try option.apply(&launch, value)
				}
			}
			return .up(installation: scanned.state, appMoves: try scanned.appMoves(), launch: launch)
		case "exec":
			let scanned = try scan(rest, options: [.state, .format], positionals: .rest)
			if scanned.isHelp { return .help }
			let format = try scanned.single(OptionSpec.format.name).map { value in
				guard let format = HeadlessExecFormat(rawValue: value) else {
					throw HeadlessUsageError("--format expects \(HeadlessExecFormat.names), got '\(value)'")
				}
				return format
			} ?? .json
			// Everything from the command on is the app's, verbatim.
			let command = try HeadlessCommandLine.parse(scanned.positionals)
			try format.check(command)
			return .exec(installation: scanned.state, format: format, command: command)
		case "down", "reset":
			let scanned = try scan(rest, options: [.state], positionals: .none)
			if scanned.isHelp { return .help }
			return verb == "down" ? .down(installation: scanned.state) : .reset(installation: scanned.state)
		case "test":
			let scanned = try scan(rest, options: [.noBuild, .lint, .coverage, .appMoves, .report], positionals: .interleaved)
			if scanned.isHelp { return .help }
			let lint = scanned.flags.contains(OptionSpec.lint.name)
			let coverage = scanned.flags.contains(OptionSpec.coverage.name)
			let report = scanned.single(OptionSpec.report.name)
			if lint, report != nil {
				throw HeadlessUsageError("--report records a run, and --lint runs nothing; use one or the other")
			}
			if lint, coverage {
				throw HeadlessUsageError("--coverage reports what a run executed, and --lint runs nothing; use one or the other")
			}
			return .test(
				noBuild: scanned.flags.contains(OptionSpec.noBuild.name),
				lint: lint,
				coverage: coverage,
				appMoves: try scanned.appMoves(),
				report: report,
				files: scanned.positionals
			)
		default:
			throw HeadlessUsageError("unknown command '\(verb)'; use build, up, exec, down, reset, test or help")
		}
	}

	/// The text `help` prints.
	static func usage(invocation: String, upOptions: [HeadlessUpOption]) -> String {
		var lines = [
			"USAGE: \(invocation) <command> [options]",
			"",
			"COMMANDS:",
			"  build   Build the app for installation a's simulator.",
			"  up      Install and launch the headless app on an installation's own simulator, keeping its data.",
			"  exec    Send one command: help, state, actions, map, goto <route>, perform <action> [k=v…], wait <condition> [k=v…] [timeout=s].",
			"          Options go before the command: everything after it is passed to the app, e.g. exec --format dot map.",
			"  down    Quit the app and shut the installation's simulator down, keeping its data.",
			"  reset   Erase the installation's simulator: the next launch is a fresh install.",
			"  test    Run scenarios (default: every *.json in the scenarios directory), each on fresh installations.",
			"  help    Show this text.",
			"",
			"OPTIONS:",
			"  up, exec, down, reset:",
			"    --state <name>        Installation name; its device is the device prefix + name. (default: a)",
			"  up, test:",
			"    --app-moves <mode>    oneHop (default) or off: off accepts only declared transitions, to audit the navigation map.",
			"  exec:",
			"    --format <format>     json (the response), dot (the map result as a Graphviz graph; map only) or",
			"                          declaration (the map as a map file, live fields dropped; map only):",
			"                          exec --format declaration map > HeadlessMap.json",
			"  test:",
			"    --no-build            Use the app already built instead of building first.",
			"    --lint                Only check the scenarios: schema, JSON pointers, ${…} captures, routes against the",
			"                          navigation map when one is configured, and actions, arguments and impossible",
			"                          expectations when the map has a catalog. No build, no simulator.",
			"    --report <file>       Also write every scenario's report to <file> as a JSON array, failures included.",
			"    --coverage            After the run, print which (route, action) pairs of the map's catalog the scenarios",
			"                          executed, and which were rejected, skipped or never reached. Needs a map with a catalog.",
			"    <file> …              Scenario files."
		]
		if upOptions.isEmpty == false {
			lines.append("  up:")
			for option in upOptions {
				let name = "--\(option.name) <value>"
				let padded = name.count < 22 ? name.padding(toLength: 22, withPad: " ", startingAt: 0) : name + " "
				lines.append("    \(padded)\(option.help)\(option.isRepeatable ? " (repeatable)" : "")")
			}
		}
		return lines.joined(separator: "\n")
	}

	// MARK: - Scanning

	/// The names `up` and help already use. A project option with one of them would take the same
	/// value as the built-in, or never be reached.
	static let reservedOptionNames: Set<String> = ["state", "app-moves", "help", "h"]

	/// Refuses project options a command line could not tell apart: reserved, repeated, or not a
	/// plain `--lowercase-name`.
	static func checkNames(of upOptions: [HeadlessUpOption]) throws {
		var seen: Set<String> = []
		let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
		for option in upOptions {
			guard option.name.isEmpty == false, option.name.first != "-", option.name.allSatisfy(allowed.contains) else {
				throw HeadlessUsageError("the project's up option '\(option.name)' must be lowercase letters, digits and '-', without leading dashes")
			}
			guard reservedOptionNames.contains(option.name) == false else {
				throw HeadlessUsageError("the project's up option --\(option.name) is one of the tool's own")
			}
			guard seen.insert(option.name).inserted else {
				throw HeadlessUsageError("the project declares the up option --\(option.name) twice")
			}
		}
	}

	private struct OptionSpec {
		let name: String
		let takesValue: Bool
		let isRepeatable: Bool

		static let state = OptionSpec(name: "state", takesValue: true, isRepeatable: false)
		static let appMoves = OptionSpec(name: "app-moves", takesValue: true, isRepeatable: false)
		static let format = OptionSpec(name: "format", takesValue: true, isRepeatable: false)
		static let noBuild = OptionSpec(name: "no-build", takesValue: false, isRepeatable: false)
		static let lint = OptionSpec(name: "lint", takesValue: false, isRepeatable: false)
		static let coverage = OptionSpec(name: "coverage", takesValue: false, isRepeatable: false)
		static let report = OptionSpec(name: "report", takesValue: true, isRepeatable: false)

		init(name: String, takesValue: Bool, isRepeatable: Bool) {
			self.name = name
			self.takesValue = takesValue
			self.isRepeatable = isRepeatable
		}

		init(_ option: HeadlessUpOption) {
			self.init(name: option.name, takesValue: true, isRepeatable: option.isRepeatable)
		}
	}

	private enum Positionals {
		/// None accepted.
		case none
		/// Anywhere among the options.
		case interleaved
		/// The first one ends the options; it and everything after are kept verbatim.
		case rest
	}

	private struct Scanned {
		var values: [String: [String]] = [:]
		var flags: Set<String> = []
		var positionals: [String] = []
		var isHelp = false

		func single(_ name: String) -> String? {
			values[name]?.first
		}

		var state: String {
			values[OptionSpec.state.name]?.first ?? "a"
		}

		func appMoves() throws -> AppMoves {
			guard let value = values[OptionSpec.appMoves.name]?.first else { return .oneHop }
			guard let appMoves = AppMoves(rawValue: value) else {
				throw HeadlessUsageError("--app-moves expects \(AppMoves.allCases.map(\.rawValue).joined(separator: " or ")), got '\(value)'")
			}
			return appMoves
		}
	}

	private static func scan(_ words: [String], options: [OptionSpec], positionals mode: Positionals) throws -> Scanned {
		var scanned = Scanned()
		var index = 0
		func takePositionals(from start: Int) throws {
			let remaining = Array(words[start...])
			guard mode != .none || remaining.isEmpty else {
				throw HeadlessUsageError("unexpected argument '\(remaining[0])'")
			}
			scanned.positionals += remaining
		}
		while index < words.count {
			let word = words[index]
			if word == "--" {
				try takePositionals(from: index + 1)
				return scanned
			}
			if word == "-h" || word == "--help" {
				scanned.isHelp = true
				return scanned
			}
			guard word.hasPrefix("-"), word != "-" else {
				switch mode {
				case .none:
					throw HeadlessUsageError("unexpected argument '\(word)'")
				case .interleaved:
					scanned.positionals.append(word)
					index += 1
					continue
				case .rest:
					try takePositionals(from: index)
					return scanned
				}
			}
			let body = word.hasPrefix("--") ? word.dropFirst(2) : word.dropFirst()
			let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
			let name = String(parts[0])
			guard word.hasPrefix("--"), let option = options.first(where: { $0.name == name }) else {
				throw HeadlessUsageError("unknown option '\(word.prefix { $0 != "=" })'")
			}
			index += 1
			guard option.takesValue else {
				guard parts.count == 1 else {
					throw HeadlessUsageError("--\(name) takes no value")
				}
				guard scanned.flags.insert(name).inserted else {
					throw HeadlessUsageError("--\(name) given more than once")
				}
				continue
			}
			let value: String
			if parts.count > 1 {
				value = String(parts[1])
			} else {
				guard index < words.count, words[index].hasPrefix("--") == false else {
					throw HeadlessUsageError("--\(name) expects a value")
				}
				value = words[index]
				index += 1
			}
			if option.isRepeatable == false, scanned.values[name] != nil {
				throw HeadlessUsageError("--\(name) given more than once")
			}
			scanned.values[name, default: []].append(value)
		}
		return scanned
	}
}

#endif
#endif
