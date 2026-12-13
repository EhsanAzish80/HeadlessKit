import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessKitTransport
import HeadlessScenario
@testable import HeadlessSimulatorLauncher

@MainActor
private final class FeatureApp: HeadlessFeatures {
	let counter = CounterApp()
	let headlessEvents: HeadlessEvents? = HeadlessEvents()
	let headlessCapabilities = ["photos": true, "camera": false]
	func currentScreen() -> any HeadlessScreen { counter.currentScreen() }
	var navigationMap: NavigationMap { counter.navigationMap }
}

@MainActor
final class AutomationTests: XCTestCase {

	func testAutomaticCleanupChecksBothNameAndOriginalDeviceIdentifier() throws {
		let session = UUID().uuidString.lowercased()
		let name = "headless-session.\(session).a"
		func simulator(_ current: String?, automatic: Bool) throws -> HeadlessSimulator {
			let fake = FakeProcesses { commands in
				switch Array(commands.prefix(3)) {
				case ["simctl", "list", "devices"]:
					let devices = current.map { #"{"name":"\#(name)","udid":"\#($0)","state":"Shutdown"}"# } ?? ""
					return Data(#"{"devices":{"runtime":[\#(devices)]}}"#.utf8)
				case ["simctl", "list", "runtimes"]:
					return Data(#"{"runtimes":[{"identifier":"r","version":"27","isAvailable":true,"supportedDeviceTypes":[{"identifier":"d","productFamily":"iPhone"}]}]}"#.utf8)
				case ["xcodebuild", "-version", "-sdk"]: return Data("27".utf8)
				case ["simctl", "create", name]: return Data("original".utf8)
				default: return Data()
				}
			}
			let env = HeadlessToolEnvironment(session: session, automaticSession: automatic, processes: fake,
				isProcessRunning: { _ in true }, write: { _ in }, writeError: { _ in })
			return try HeadlessSimulator(installation: "a", project: ToolTestProject(app: directory), environment: env)
		}
		XCTAssertEqual(try simulator(nil, automatic: true).buildDestination(), "original")
		let replacement = try simulator("replacement", automatic: false)
		try replacement.shutdown()
		let other = try XCTUnwrap(replacement.environment.processes as? FakeProcesses)
		XCTAssertFalse(other.simctl.contains { $0.first == "delete" })
		let original = try simulator("original", automatic: false)
		try original.shutdown()
		try original.shutdown()
		let own = try XCTUnwrap(original.environment.processes as? FakeProcesses)
		XCTAssertEqual(own.simctl.filter { $0.first == "delete" }, [["delete", "original"]])
	}

	func testResetCannotInterruptAnActiveSession() async throws {
		let session = UUID().uuidString.lowercased()
		let processes = FakeProcesses()
		let env = HeadlessToolEnvironment(processes: processes, isProcessRunning: { _ in true }, write: { _ in })
		let lock = try DeviceLease("headless-session.\(session).a")
		defer { withExtendedLifetime(lock) {} }
		do {
			try await HeadlessTool.run(["reset", "--session", session], project: ToolTestProject(app: directory), environment: env)
			XCTFail("reset against an active command")
		} catch let error as HeadlessUsageError {
			XCTAssertTrue(error.description.contains("in use"))
		}
		XCTAssertTrue(processes.calls.isEmpty)
	}

	func testAttachedScenarioRefusesLifecycleChangesBeforeAnyStepsRun() async throws {
		try await server.start()
		let target = try LiveTarget(file: file, timeout: .seconds(2))
		let scenario = Scenario(name: "unsafe", installations: ["a": Installation()],
			steps: [Step(perform: Perform(action: "increment")), Step(relaunch: true)])
		do {
			_ = try await target.scenario(scenario, environment: [:])
			XCTFail("a partial run would change the app")
		} catch is HeadlessUsageError {}
		XCTAssertEqual(app.counter.count, 0)
	}

	func testCancellingWatchReleasesOnlyTheObserver() async throws {
		let endpoint = try await server.start()
		let events = OutputLines()
		let watch = Task {
			try await HeadlessClient.watch(endpoint) { event in events.write(event.jsonString); return true }
		}
		let ready = try await HeadlessWait.until(timeout: .seconds(2)) { !events.lines.isEmpty }
		XCTAssertTrue(ready)
		let client = HeadlessClient(endpoint: endpoint)
		try await client.connect()
		watch.cancel()
		_ = await watch.result
		let closed = try await HeadlessWait.until(timeout: .seconds(2)) { self.server.connectionCount == 1 }
		XCTAssertTrue(closed)
		let state = try await client.send(.state)
		XCTAssertTrue(state.ok)
		await client.close()
	}

	private var directory: URL!
	private var server: HeadlessServer!
	private var app: FeatureApp!
	private var file: URL { directory.appendingPathComponent("endpoint.json") }

	override func setUp() async throws {
		directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		app = FeatureApp()
		server = HeadlessServer(session: HeadlessSession(application: app), endpointFile: file)
	}

	override func tearDown() async throws {
		server.stop()
		try FileManager.default.removeItem(at: directory)
	}

	private func attached(_ arguments: [String]) async throws -> [String] {
		let output = OutputLines()
		let processes = FakeProcesses { _ in throw HeadlessUsageError("unexpected external process") }
		let environment = HeadlessToolEnvironment(processes: processes, isProcessRunning: { _ in true }, write: output.write)
		let args = [arguments[0], "--endpoint", file.path] + arguments.dropFirst()
		try await HeadlessTool.run(Array(args), project: try HeadlessProjectFile.load(from: directory), environment: environment)
		XCTAssertTrue(processes.calls.isEmpty)
		return output.lines
	}

	func testRecordingTypedCommandsAndReplayingAgainstRunningApp() async throws {
		let endpoint = try await server.start()
		let output = directory.appendingPathComponent("recording.json")
		let recorder = ScenarioRecorder(endpoint: endpoint)
		defer { try? recorder.cancel() }
		_ = try await attached(["record", "start", "--include", "by"])
		_ = try await attached(["exec", "perform", "increment", "by=3"])
		_ = try await attached(["exec", "goto", "drawer"])
		_ = try await attached(["exec", "goto", "home"])
		_ = try await attached(["record", "stop", "--output", output.path])
		let recorded = try Scenario.load(contentsOf: output)
		XCTAssertEqual(recorded.steps.first?.perform?.arguments["by"], 3)
		XCTAssertEqual(recorded.steps.count, 3)
		XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.file.path))
		XCTAssertEqual(app.counter.count, 3)
		_ = try await attached(["run", output.path])
		XCTAssertEqual(app.counter.count, 6)
	}

	func testRecordingExcludesValuesAndFailedActionsByDefault() async throws {
		let endpoint = try await server.start()
		let recorder = ScenarioRecorder(endpoint: endpoint)
		defer { try? recorder.cancel() }
		try recorder.start(include: [])
		XCTAssertThrowsError(try recorder.start(include: []))
		_ = try await attached(["exec", "perform", "rename", "name=private-example"])
		do {
			_ = try await attached(["exec", "perform", "reject"])
			XCTFail("expected refusal")
		} catch is HeadlessTool.Reported {}
		let output = directory.appendingPathComponent("private.json")
		try recorder.stop(to: output)
		let text = try String(contentsOf: output, encoding: .utf8)
		XCTAssertFalse(text.contains("private-example"))
		XCTAssertTrue(text.contains("${env:HEADLESS_STEP_0_ARG_0}"))
		XCTAssertEqual(try Scenario.load(contentsOf: output).steps.count, 1)
	}

	func testArtifactsRoundTripWithoutJSONOrOverwriting() async throws {
		try await server.start()
		let input = directory.appendingPathComponent("input.bin")
		let output = directory.appendingPathComponent("output.bin")
		let bytes = Data(repeating: 0xff, count: 5 * 1024 * 1024)
		try bytes.write(to: input)
		let uploaded = try await attached(["upload", input.path])
		let id = try XCTUnwrap(try JSONDecoder().decode(JSONValue.self, from: Data(uploaded.joined().utf8)).value(at: "/id")?.stringValue)
		let store = HeadlessArtifacts(directory: directory)
		XCTAssertEqual(try Data(contentsOf: store.file(for: id)), bytes)
		_ = try await attached(["download", id, "--output", output.path])
		XCTAssertEqual(try Data(contentsOf: output), bytes)
		do {
			_ = try await attached(["download", id, "--output", input.path])
			XCTFail("overwrote a file")
		} catch {}
		try store.remove(id)
		XCTAssertThrowsError(try store.file(for: id))
		XCTAssertThrowsError(try store.file(for: "../endpoint.json"))
		XCTAssertThrowsError(try store.store(directory))
	}

	func testMCPLifecycleToolValidationAndTypedCalls() async throws {
		try await server.start()
		var mcp = MCPServer(target: try LiveTarget(file: file, timeout: .seconds(2)))
		let premature = await mcp.reply(#"{"jsonrpc":"2.0","id":0,"method":"tools/list"}"#)
		XCTAssertNotNil(premature?.value(at: "/error"))
		let hello = await mcp.reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#)
		XCTAssertEqual(hello?.value(at: "/result/protocolVersion"), "2025-11-25")
		let notification = await mcp.reply(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
		XCTAssertNil(notification)
		let list = await mcp.reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
		XCTAssertEqual(list?.value(at: "/result/tools")?.arrayValue?.count, 7)
		let invalid = await mcp.reply(#"{"jsonrpc":"2.0","id":"bad","method":"tools/call","params":{"name":"headless_perform_action","arguments":{"action":"increment","typo":1}}}"#)
		XCTAssertEqual(invalid?.value(at: "/error/code"), -32602)
		let action = await mcp.reply(#"{"jsonrpc":"2.0","id":"ok","method":"tools/call","params":{"name":"headless_perform_action","arguments":{"action":"increment","arguments":{"by":4}}}}"#)
		XCTAssertEqual(action?.value(at: "/result/structuredContent/state/count"), 4)
		let scenario = await mcp.reply(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"headless_run_scenario","arguments":{"scenario":{"name":"check","schemaVersion":1,"installations":{"a":{}},"steps":[{"expect":[{"route":"home"}]}]}}}}"#)
		XCTAssertEqual(scenario?.value(at: "/result/isError"), false)
		let failed = await mcp.reply(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"headless_navigate","arguments":{"route":"missing"}}}"#)
		XCTAssertEqual(failed?.value(at: "/result/isError"), true)
	}

	func testSessionNamesAndExclusiveLeases() throws {
		let options = try TargetOptions(["up", "--session", "auto"])
		XCTAssertEqual(options.arguments, ["up"])
		let name = try XCTUnwrap(options.session)
		let env = HeadlessToolEnvironment(session: name, processes: FakeProcesses(), isProcessRunning: { _ in true }, write: { _ in })
		let device = try HeadlessSimulator(installation: "a", project: ToolTestProject(app: directory), environment: env)
		XCTAssertEqual(device.deviceName, "headless-session.\(name).a")
		XCTAssertThrowsError(try TargetOptions(["reset", "--session", "auto"]))
		XCTAssertThrowsError(try TargetOptions(["up", "--session", "../bad"]))
		do {
			let lease = try DeviceLease(device.deviceName, directory: directory)
			defer { withExtendedLifetime(lease) {} }
			XCTAssertThrowsError(try DeviceLease(device.deviceName, directory: directory))
			XCTAssertNoThrow(try DeviceLease("another", directory: directory))
		}
		XCTAssertNoThrow(try DeviceLease(device.deviceName, directory: directory))
	}

	func testDeviceDiscoveryUsesTheNamedContainerAndForwardedPort() async throws {
		let endpoint = try await server.start()
		let published = HeadlessEndpoint(port: 10, token: endpoint.token)
		let fake = FakeProcesses { args in
			let index = try XCTUnwrap(args.firstIndex(of: "--destination"))
			try JSONEncoder().encode(published).write(to: URL(fileURLWithPath: args[index + 1]))
			return Data()
		}
		let output = OutputLines()
		let env = HeadlessToolEnvironment(processes: fake, isProcessRunning: { _ in true }, write: output.write)
		try await HeadlessTool.run(["exec", "--device", "phone", "example.app", String(endpoint.port), "capabilities"],
			project: ToolTestProject(app: directory), environment: env)
		try await HeadlessTool.run(["device-port", "phone", "example.app"], project: ToolTestProject(app: directory), environment: env)
		XCTAssertEqual(output.lines.last, "10")
		XCTAssertEqual(fake.calls.count, 2)
		XCTAssertTrue(fake.calls[0].contains("appDataContainer"))
		XCTAssertTrue(fake.calls[0].contains("example.app"))
		XCTAssertTrue(output.lines.first?.contains("photos") == true)
		XCTAssertFalse(output.lines.joined().contains(endpoint.token))
	}

	func testCustomProjectCanApplySimulatorOptionsWithoutLosingItsOwnLaunchPlan() throws {
		let directory = FileManager.default.temporaryDirectory
		var plan = HeadlessLaunchPreparation(arguments: ["-appFlag", "yes"], environment: ["TEST": "1"])
		XCTAssertThrowsError(try plan.applySimulatorOptions(resources: ["locale": "de_DE"], requires: [""], relativeTo: directory))
		XCTAssertNil(plan.resources)
		try plan.applySimulatorOptions(resources: ["locale": "de_DE"], requires: ["stagedImages"], relativeTo: directory)
		XCTAssertEqual(plan.arguments, ["-appFlag", "yes", "-AppleLocale", "de_DE"])
		XCTAssertEqual(plan.environment, ["TEST": "1"])
		XCTAssertEqual(plan.requiredCapabilities, ["stagedImages"])
		XCTAssertThrowsError(try plan.applySimulatorOptions(resources: ["appearance": "dark"], requires: nil, relativeTo: directory))
	}

	func testSimulatorInputsAndRequiredCapabilities() throws {
		try Data([1]).write(to: directory.appendingPathComponent("cat.jpg"))
		let config = directory.appendingPathComponent("headless.json")
		try Data(#"{"app":"App.app","launch":{"requires":["photos"],"resources":{"appearance":"dark","locale":"de_DE","photos":["cat.jpg"],"location":{"latitude":52.5,"longitude":13.4}}}}"#.utf8).write(to: config)
		let project = try HeadlessProjectFile.load(from: directory)
		let launch = try project.prepareLaunch([:])
		var calls: [[String]] = []
		try XCTUnwrap(launch.resources).prepare("A") { calls.append($0) }
		XCTAssertEqual(calls.map { $0[0] }, ["ui", "location", "addmedia"])
		XCTAssertEqual(calls[1].last, "52.5,13.4")
		XCTAssertEqual(launch.arguments, ["-AppleLocale", "de_DE"])
		try launch.checkCapabilities(server.session.serverHello)
		let missing = try project.prepareLaunch(["requires": ["camera"]])
		XCTAssertThrowsError(try missing.checkCapabilities(server.session.serverHello))
		XCTAssertThrowsError(try launch.checkCapabilities(ServerHello(metadata: [:])))
		for invalid: JSONValue in [["location": ["latitude": 93, "longitude": 0]], ["appearance": "black"],
			["photos": ["../"]], ["locale": false], ["photo": []]] {
			XCTAssertThrowsError(try project.prepareLaunch(["resources": invalid]))
		}
	}

	func testObserverReceivesLiveEventsAlongsideController() async throws {
		let endpoint = try await server.start()
		let client = HeadlessClient(endpoint: endpoint)
		let hello = try await client.connect()
		XCTAssertEqual(hello.capabilities?.value(at: "/capabilities/photos"), true)
		XCTAssertEqual(hello.capabilities?.value(at: "/capabilities/camera"), false)
		let events = OutputLines()
		let watch = Task {
			try await HeadlessClient.watch(endpoint) { event in
				events.write(event.value(at: "/event")?.stringValue ?? "?")
				return events.lines.count < 4
			}
		}
		defer { watch.cancel() }
		let ready = try await HeadlessWait.until(timeout: .seconds(2)) { events.lines == ["subscribed"] }
		XCTAssertTrue(ready)
		app.headlessEvents?.emit("progress", data: 0.5)
		_ = try await client.send(.goto("drawer"))
		let done = try await HeadlessWait.until(timeout: .seconds(2)) { events.lines.count == 4 }
		XCTAssertTrue(done)
		if done { try await watch.value }
		XCTAssertEqual(events.lines, ["subscribed", "progress", "routeChanged", "commandCompleted"])
		await client.close()
	}

	func testObserverNeedsAValidHello() async throws {
		let endpoint = try await server.start()
		do {
			try await HeadlessClient.watch(HeadlessEndpoint(port: endpoint.port, token: "wrong")) { _ in false }
			XCTFail("unexpected subscription")
		} catch let error as HeadlessTransportError {
			XCTAssertEqual(error.kind, .handshakeRejected)
		}
	}
}
