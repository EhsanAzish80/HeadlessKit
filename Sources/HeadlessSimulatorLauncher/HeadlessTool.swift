//
//  HeadlessTool.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit
import HeadlessKitTransport
import HeadlessScenario

/// The `headless` commands: build, run and drive an app in the Simulator, for any project.
///
/// Every device it uses is named `<devicePrefix><installation>`; it never touches any other.
public enum HeadlessTool {

	/// Runs one command line (without the program name): `build`, `up`, `exec`, `down`, `reset`,
	/// `test`, or `help`/`-h`/`--help`. Prints results to stdout; never prints errors and never
	/// exits: it throws.
	///
	/// `project` is read when the command line is: a failure to read it is thrown by any command but
	/// help, which then prints without the project's `up` options, so `help` works anywhere.
	/// `isolation` is the caller's, so `project` is read there and never sent to another.
	public static func run<P: HeadlessProject>(
		_ arguments: [String], project: @autoclosure () throws -> P, isolation: isolated (any Actor)? = #isolation
	) async throws {
		try await run(arguments, project: try project(), environment: .system)
	}

	/// 64 for a `HeadlessUsageError`, 1 for anything else (a failed scenario, a non-ok exec
	/// response, a refusal).
	public static func exitCode(for error: any Error) -> Int32 {
		error is HeadlessUsageError ? 64 : 1
	}

	/// What a caller prints to stderr (as `Error: <message>`) for `error`, or nil when the command
	/// already reported the failure on stdout: exec's non-ok response, `test`'s summary.
	public static func message(for error: any Error) -> String? {
		error is Reported ? nil : "\(error)"
	}

	/// A failure the command has already printed.
	struct Reported: Error, CustomStringConvertible {
		var description: String { "the failure is reported above" }
	}

	static func run<P: HeadlessProject>(
		_ arguments: [String], project: @autoclosure () throws -> P, environment: HeadlessToolEnvironment,
		isolation: isolated (any Actor)? = #isolation
	) async throws {
		// Read once, its failure kept: help lists the project's `up` options when it loads and prints
		// without them when it does not; every other command needs it.
		let loaded = Result { try project() }
		let upOptions = (try? loaded.get())?.upOptions ?? []
		let command = try HeadlessToolCommand.parse(arguments, upOptions: upOptions)
		// Before the working directory is checked: help needs no project.
		if command == .help {
			let invocation = (try? loaded.get())?.invocation ?? "headless"
			environment.write(HeadlessToolCommand.usage(invocation: invocation, upOptions: upOptions))
			return
		}
		let project = try loaded.get()
		try project.validateWorkingDirectory()
		try await Runner(project: project, environment: environment).run(command)
	}

	private struct Runner {
		let project: any HeadlessProject
		let environment: HeadlessToolEnvironment

		private func write(_ line: String) {
			environment.write(line)
		}

		private func simulator(_ installation: String) throws -> HeadlessSimulator {
			try HeadlessSimulator(installation: installation, project: project, environment: environment)
		}

		func run(_ command: HeadlessToolCommand) async throws {
			switch command {
			case .help:
				break
			case .build:
				try await build()
			case .up(let installation, let appMoves, let launch):
				let client = try await simulator(installation).launch(options: .object(launch), fresh: false, install: true, appMoves: appMoves)
				let hello = try await client.connect()
				await client.close()
				write(JSONValue.object(hello.metadata).jsonString)
			case .exec(let installation, let format, let parsed):
				try await exec(installation: installation, format: format, parsed: parsed)
			case .down(let installation):
				let simulator = try simulator(installation)
				try simulator.terminate()
				try simulator.shutdown()
			case .reset(let installation):
				try await simulator(installation).erase()
			case .test(let noBuild, let lint, let appMoves, let files):
				try await test(noBuild: noBuild, lint: lint, appMoves: appMoves, files: files)
			}
		}

		/// The project's build, with installation `a`'s simulator as the destination, resolved only
		/// when the build asks for it.
		private func build() async throws {
			try await project.build(destination: { try simulator("a").buildDestination() })
		}

		/// `parsed` was read and checked against `format` with the command line, before anything
		/// touches a simulator.
		private func exec(installation: String, format: HeadlessExecFormat, parsed: Command) async throws {
			let client = HeadlessClient(endpoint: try simulator(installation).readEndpoint())
			let response = try await client.send(try await HeadlessCommandLine.typed(parsed, via: client))
			await client.close()
			// A failed response prints as JSON whatever the format: its error is the point.
			if format == .dot, response.ok, let result = response.result {
				write(try HeadlessMapDot.render(result))
			} else {
				write(response.document.jsonString)
			}
			if response.ok == false { throw Reported() }
		}

		private func test(noBuild: Bool, lint: Bool, appMoves: AppMoves, files: [String]) async throws {
			let routeLint = try project.navigationMap.map { try HeadlessRouteLint(mapFile: $0) }
			if lint, routeLint == nil {
				throw HeadlessUsageError("--lint checks routes against the navigation map, and no map is configured")
			}
			let paths = files.isEmpty ? try defaultScenarios() : files.map { URL(fileURLWithPath: $0) }
			guard paths.isEmpty == false else {
				throw HeadlessUsageError("no scenarios found")
			}
			// Without a map there is no static check: every file that loads runs.
			let outcomes = routeLint?.check(paths) ?? paths.map(Self.load)
			let failing = outcomes.filter { $0.passed == false }
			if lint {
				outcomes.forEach(printLint)
				guard failing.isEmpty else {
					write("\(failing.count) of \(paths.count) scenario(s) failed the route check.")
					throw Reported()
				}
				write("All \(paths.count) scenario(s) name only declared routes.")
				return
			}
			// One file that does not load or names an undeclared route must not stop the others: it is
			// reported and counted as failed, and the rest run.
			let plan = HeadlessTestPlan(outcomes)
			let check = routeLint == nil ? "failed to load" : "failed the route check"
			var failed: [String] = []
			for outcome in plan.rejected {
				failed.append(outcome.name)
				write("❌ \(outcome.name)")
				HeadlessReportText.indented(outcome.failures, by: "   ").forEach(write)
			}
			guard plan.runnable.isEmpty == false else {
				write("\(failed.count) of \(paths.count) scenario(s) \(check); nothing was built or launched.")
				throw Reported()
			}
			if routeLint != nil, failed.isEmpty {
				write("Route check: all \(paths.count) scenario(s) name only declared routes.")
			} else if failed.isEmpty == false {
				let prefix = routeLint == nil ? "" : "Route check: "
				let reason = routeLint == nil ? "failed to load" : "failed"
				write("\(prefix)\(failed.count) of \(paths.count) scenario(s) \(reason) and will not run; running the other \(plan.runnable.count).")
			}
			if appMoves == .off {
				write("⚠︎ --app-moves off: every launch accepts only declared transitions. A map audit, not the gate: the suite's gate is the default run.")
			}
			if noBuild == false {
				try await build()
			}
			let launcher = environment.scenarioLauncher ?? SimulatorLauncher(project: project, environment: environment, appMoves: appMoves)
			var installations: Set<String> = []
			for scenario in plan.runnable {
				installations.formUnion(scenario.installations.keys)
				write("▶︎ \(scenario.name)")
				let report = await ScenarioRunner(launcher: launcher).run(scenario)
				for step in report.steps + report.teardown {
					let skipped = step.skipped ? " (\(StepReport.skippedNote))" : ""
					write("  \(HeadlessReportText.mark(for: step)) \(step.location)\(skipped)\(step.route.map { " → \($0)" } ?? "")")
				}
				// Never silent: a best-effort cleanup that did not run is printed on a green run too.
				report.warnings.forEach { write("   warning: \($0)") }
				if report.passed {
					write("✅ \(scenario.name) (\(String(format: "%.1f", report.durationSeconds)) s)")
				} else {
					failed.append(scenario.name)
					write("❌ \(scenario.name)")
					// Every line: a setup failure such as the route check's lists one step per line.
					HeadlessReportText.indented(report.failures, by: "   ").forEach(write)
				}
			}
			for installation in installations {
				try? simulator(installation).shutdown() // Best effort: frees the Simulator after the run.
			}
			let mode = appMoves == .off ? " with --app-moves off" : ""
			if failed.isEmpty == false {
				write("\(failed.count) of \(paths.count) scenario(s) failed\(mode): \(failed.joined(separator: ", "))")
				throw Reported()
			}
			write("All \(paths.count) scenario(s) passed\(mode).")
		}

		/// Loads one file as an outcome without a route check.
		private static func load(_ file: URL) -> HeadlessRouteLint.Outcome {
			do {
				return .checked(file: file, scenario: try Scenario.load(contentsOf: file), failures: [])
			} catch {
				return .unreadable(file: file, error: "\(error)")
			}
		}

		/// The project's scenarios directory's *.json, sorted by name; none when it does not exist.
		private func defaultScenarios() throws -> [URL] {
			let directory = project.scenariosDirectory
			guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
			return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
				.filter { $0.pathExtension == "json" }
				.sorted { $0.lastPathComponent < $1.lastPathComponent }
		}

		/// `✓ <scenario>`, or `✗ <scenario>` and each failure on its own indented line.
		private func printLint(_ outcome: HeadlessRouteLint.Outcome) {
			write("\(outcome.passed ? "✓" : "✗") \(outcome.name)")
			HeadlessReportText.indented(outcome.failures, by: "   ").forEach(write)
		}
	}
}

#endif
#endif
