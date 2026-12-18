#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit
import HeadlessKitTransport
import HeadlessScenario

enum LiveOperation: Equatable {
	case watch, mcp, capabilities
	case run(URL)
	case upload(URL)
	case download(String, URL)
	case start(Set<String>), stop(URL), cancel

	static func parse(_ verb: String, _ words: [String]) throws -> Self {
		switch (verb, words.count) {
		case ("watch", 0): return .watch
		case ("mcp", 0): return .mcp
		case ("run", 1): return .run(URL(fileURLWithPath: words[0]))
		case ("upload", 1): return .upload(URL(fileURLWithPath: words[0]))
		case ("download", 3) where words[1] == "--output":
			_ = try HeadlessArtifacts.filename(words[0])
			return .download(words[0], URL(fileURLWithPath: words[2]))
		case ("record", 1) where words[0] == "start": return .start([])
		case ("record", 1) where words[0] == "cancel": return .cancel
		case ("record", 3) where words[0] == "stop" && words[1] == "--output":
			return .stop(URL(fileURLWithPath: words[2]))
		case ("record", 3) where words[0] == "start" && words[1] == "--include":
			let keys = words[2].components(separatedBy: ",")
			guard !keys.contains("") else { throw HeadlessUsageError("expected comma-separated argument names") }
			return .start(Set(keys))
		default: throw HeadlessUsageError("invalid arguments for \(verb). See help.")
		}
	}
}

/// An existing process. Simulator automation keeps the launcher's timeout diagnostics.
struct LiveTarget: Sendable {
	enum Storage: Sendable {
		case local(URL)
		case device(DeviceFiles)
	}

	let client: HeadlessClient
	let driver: any HeadlessDriving
	let storage: Storage

	func run(_ operation: LiveOperation, write: @escaping @Sendable (String) -> Void) async throws {
		let endpoint = await client.endpoint
		let recorder = ScenarioRecorder(endpoint: endpoint)
		switch operation {
		case .watch:
			try await HeadlessClient.watch(endpoint) { write($0.jsonString); return true }
		case .mcp:
			var server = MCPServer(target: self)
			while let line = readLine() {
				if let reply = await server.reply(line) { write(reply.jsonString) }
			}
		case .run(let file):
			let report = try await scenario(Scenario.load(contentsOf: file), environment: ProcessInfo.processInfo.environment)
			write(try Self.document(report).jsonString)
			if !report.passed { throw HeadlessTool.Reported() }
		case .capabilities:
			write(try await capabilities().jsonString)
		case .start(let keys): try recorder.start(include: keys)
		case .stop(let url): try recorder.stop(to: url)
		case .cancel: try recorder.cancel()
		case .upload(let file):
			let id: String
			switch storage {
			case .local(let directory): id = try HeadlessArtifacts(directory: directory).store(file)
			case .device(let device):
				guard try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
					throw HeadlessUsageError("upload expects a regular file")
				}
				id = UUID().uuidString.lowercased()
				try device.copy("to", from: file.path, to: Self.remoteArtifact(id))
			}
			write(JSONValue.object(["id": .string(id)]).jsonString)
		case .download(let id, let file):
			switch storage {
			case .local(let directory):
				try FileManager.default.copyItem(at: HeadlessArtifacts(directory: directory).file(for: id), to: file)
			case .device(let device):
				let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
				defer { try? FileManager.default.removeItem(at: temp) }
				try device.copy("from", from: Self.remoteArtifact(id), to: temp.path)
				guard try FileManager.default.attributesOfItem(atPath: temp.path)[.type] as? FileAttributeType == .typeRegular else {
					throw HeadlessUsageError("expected a regular artifact file")
				}
				try FileManager.default.copyItem(at: temp, to: file)
			}
		}
	}

	private static func remoteArtifact(_ id: String) throws -> String {
		let parent = (HeadlessEndpoint.containerPath as NSString).deletingLastPathComponent
		return try parent + "/" + HeadlessArtifacts.filename(id)
	}

	func capabilities() async throws -> JSONValue {
		let hello = try await client.connect()
		await client.close()
		guard let info = hello.capabilities else { throw HeadlessUsageError("this app predates capability discovery") }
		return info
	}

	func send(_ parsed: Command, convertingText: Bool = false) async throws -> Response {
		do {
			let command = convertingText ? try await HeadlessCommandLine.typed(parsed, via: driver) : parsed
			let response = try await driver.send(command)
			// Retain the controller until the step is saved, so the next command cannot
			// overtake it when two attached clients run in separate processes.
			// A recorder failure must not make a caller retry a command that already executed.
			do {
				try ScenarioRecorder(endpoint: await client.endpoint).append(command, response: response)
			} catch {
				FileHandle.standardError.write(Data("Recording failed for this step: \(error)\n".utf8))
			}
			await client.close()
			return response
		} catch {
			await client.close()
			throw error
		}
	}

	func exec(_ parsed: Command, format: HeadlessExecFormat, noActions: Bool, write: (String) -> Void) async throws {
		let response = try await send(parsed, convertingText: true)
		switch (format, response.ok ? response.result : nil) {
		case (.dot, let result?): write(try HeadlessMapDot.render(result))
		case (.declaration, let result?): write(try HeadlessExecFormat.declaration(of: result))
		default: write(HeadlessExecFormat.orderedJSON(response.document, omitting: noActions ? ["actions"] : []))
		}
		if !response.ok { throw HeadlessTool.Reported() }
	}

	static func document(_ report: ScenarioReport) throws -> JSONValue {
		let data = try HeadlessCoding.makeEncoder().encode(report)
		return try HeadlessCoding.makeDecoder().decode(JSONValue.self, from: data)
	}

	func scenario(_ scenario: Scenario, environment: [String: String]) async throws -> ScenarioReport {
		// Match test's preflight without requiring a project file. The handshake supplies routes.
		let failures = ScenarioLint.failures(in: scenario, map: .empty)
		guard failures.isEmpty else { throw HeadlessUsageError(failures.joined(separator: "\n")) }
		guard scenario.installations.count == 1, scenario.installations.values.first?.launch == .object([:]),
			  (scenario.steps + scenario.teardown).allSatisfy({ !$0.relaunch && $0.openURL == nil }) else {
			throw HeadlessUsageError("attached scenarios require one installation without launch options, relaunch or openURL")
		}
		try await client.connect()
		let report = await ScenarioRunner(launcher: AttachedLauncher(driver: driver), environment: environment).run(scenario)
		await client.close()
		return report
	}
}

extension LiveTarget {
	init(file: URL, timeout: Duration) throws {
		let endpoint = try HeadlessEndpoint.read(from: file)
		guard endpoint.host == "127.0.0.1", endpoint.port > 0 else { throw HeadlessUsageError("expected a local endpoint") }
		let client = HeadlessClient(endpoint: endpoint, requestTimeout: timeout)
		self.init(client: client, driver: client, storage: .local(file.deletingLastPathComponent()))
	}
}

private struct AttachedLauncher: InstallationLauncher {
	let driver: any HeadlessDriving
	func launch(installation: String, options: JSONValue, relaunch: Bool) async throws -> any HeadlessDriving { driver }
	func terminate(installation: String) async throws {}
}

#endif
#endif
