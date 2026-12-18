//
//  HeadlessSimulatorTemplateTests.swift
//  HeadlessKitTests
//

#if canImport(Network)
import Foundation
import XCTest
import HeadlessKit
@testable import HeadlessSimulatorLauncher

/// A `simctl` that keeps devices: what is created, cloned, booted, renamed and deleted.
private final class FakeSimulators: @unchecked Sendable {
	// @unchecked: every access holds `lock`.
	struct Device {
		var name: String
		var state = "Shutdown"
		let deviceType: String
		let runtime: String
	}

	private let lock = NSLock()
	private var devices: [String: Device] = [:]
	private var next = 0
	private(set) var boots: [String: Int] = [:]
	var refuseClone = false

	func add(_ name: String, udid: String, deviceType: String = "D-phone", runtime: String = "R-27") {
		lock.withLock { devices[udid] = Device(name: name, deviceType: deviceType, runtime: runtime) }
	}

	func udids(named name: String) -> [String] {
		lock.withLock { devices.filter { $0.value.name == name }.map(\.key).sorted() }
	}

	func device(_ udid: String) -> Device? { lock.withLock { devices[udid] } }

	func bootCount(_ udid: String) -> Int { lock.withLock { boots[udid] ?? 0 } }

	struct Refused: Error {}

	var processes: FakeProcesses {
		FakeProcesses { [self] arguments in try respond(arguments) }
	}

	private func respond(_ arguments: [String]) throws -> Data {
		try lock.withLock {
			switch Array(arguments.prefix(3)) {
			case ["xcodebuild", "-version", "-sdk"]:
				return Data("27.0\n".utf8)
			case ["simctl", "list", "runtimes"]:
				return Data(#"{"runtimes":[{"identifier":"R-27","version":"27.0","platform":"iOS","isAvailable":true,"supportedDeviceTypes":[{"identifier":"D-phone","productFamily":"iPhone","minRuntimeVersion":1}]}]}"#.utf8)
			case ["simctl", "list", "devices"]:
				var byRuntime: [String: [[String: Any]]] = [:]
				for (udid, device) in devices {
					byRuntime[device.runtime, default: []].append([
						"name": device.name, "udid": udid, "state": device.state, "isAvailable": true,
						"deviceTypeIdentifier": device.deviceType
					])
				}
				return try JSONSerialization.data(withJSONObject: ["devices": byRuntime])
			default:
				break
			}
			guard arguments.first == "simctl", arguments.count >= 3 else { return Data() }
			let verb = arguments[1], target = arguments[2]
			switch verb {
			case "create":
				next += 1
				let udid = "NEW-\(next)"
				devices[udid] = Device(name: target, deviceType: arguments[3], runtime: arguments[4])
				return Data("\(udid)\n".utf8)
			case "clone":
				guard refuseClone == false, let source = devices[target], source.state == "Shutdown" else { throw Refused() }
				next += 1
				let udid = "CLONE-\(next)"
				devices[udid] = Device(name: arguments[3], deviceType: source.deviceType, runtime: source.runtime)
				return Data("\(udid)\n".utf8)
			case "boot":
				guard devices[target] != nil else { throw Refused() }
				devices[target]?.state = "Booted"
				boots[target, default: 0] += 1
			case "shutdown":
				guard devices[target]?.state == "Booted" else { throw Refused() }
				devices[target]?.state = "Shutdown"
			case "delete":
				guard devices.removeValue(forKey: target) != nil else { throw Refused() }
			case "rename":
				guard devices[target] != nil else { throw Refused() }
				devices[target]?.name = arguments[3]
			default:
				break
			}
			return Data()
		}
	}
}

@MainActor
final class HeadlessSimulatorTemplateTests: XCTestCase {

	private var directory: URL!
	private let templateName = "headless-template.R-27.D-phone"

	override func setUp() async throws {
		directory = FileManager.default.temporaryDirectory.appendingPathComponent("TemplateTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
	}

	override func tearDown() async throws {
		try? FileManager.default.removeItem(at: directory)
	}

	private func simulator(_ installation: String, _ simulators: FakeSimulators, _ output: OutputLines = OutputLines()) throws -> HeadlessSimulator {
		var environment = HeadlessToolEnvironment(processes: simulators.processes, isProcessRunning: { _ in true }, write: { _ in }, settlingDelay: .zero)
		environment.writeError = output.write
		environment.simulatorTemplates = true
		environment.simulatorTemplateDirectory = directory.appendingPathComponent("templates", isDirectory: true)
		return try HeadlessSimulator(installation: installation, project: ToolTestProject(app: directory), environment: environment)
	}

	func testTheTemplateIsNamedApartFromEveryInstallation() {
		XCTAssertEqual(
			HeadlessSimulatorTemplates.name(prefix: "headless-", runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-3", deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"),
			"headless-template.iOS-27-3.iPhone-17-Pro"
		)
		// An installation name is letters, digits and '-': none can be a template's.
		XCTAssertThrowsError(try HeadlessSimulator.deviceName(for: "template.iOS-27-3.iPhone-17-Pro", prefix: "headless-"))
		XCTAssertTrue(HeadlessSimulator.isToolDevice(named: "headless-template.iOS-27-3.iPhone-17-Pro", prefix: "headless-"))
	}

	func testNewDevicesAreClonedFromATemplatePreparedOnce() throws {
		let simulators = FakeSimulators()
		let output = OutputLines()
		let a = try simulator("a", simulators, output).buildDestination()

		let templates = simulators.udids(named: templateName)
		XCTAssertEqual(templates.count, 1)
		let template = try XCTUnwrap(templates.first)
		XCTAssertEqual(simulators.bootCount(template), 1, "booted once, to the end of first boot")
		XCTAssertEqual(simulators.device(template)?.state, "Shutdown")
		XCTAssertEqual(simulators.udids(named: "headless-a"), [a])
		XCTAssertTrue(a.hasPrefix("CLONE-"), a)
		XCTAssertEqual(output.lines.last, "Created headless-a (\(a)) from a template")

		// The next device reuses it: no second first boot.
		let b = try simulator("b", simulators).buildDestination()
		XCTAssertTrue(b.hasPrefix("CLONE-"), b)
		XCTAssertEqual(simulators.udids(named: templateName), [template])
		XCTAssertEqual(simulators.bootCount(template), 1)
	}

	func testATemplateNotRecordedReadyIsBootedOnceMore() throws {
		let simulators = FakeSimulators()
		simulators.add(templateName, udid: "OLD-TEMPLATE")
		_ = try simulator("a", simulators).buildDestination()
		XCTAssertEqual(simulators.bootCount("OLD-TEMPLATE"), 1)
		_ = try simulator("b", simulators).buildDestination()
		XCTAssertEqual(simulators.bootCount("OLD-TEMPLATE"), 1, "recorded ready the first time")
	}

	func testACloneThatFailsFallsBackToCreating() throws {
		let simulators = FakeSimulators()
		simulators.refuseClone = true
		let output = OutputLines()
		let a = try simulator("a", simulators, output).buildDestination()
		XCTAssertTrue(a.hasPrefix("NEW-"), a)
		XCTAssertEqual(simulators.udids(named: "headless-a"), [a])
		XCTAssertTrue(output.lines.contains { $0.hasPrefix("Simulator template unavailable") }, "\(output.lines)")
		XCTAssertEqual(output.lines.last, "Created headless-a (\(a))")
	}

	func testAFreshLaunchReplacesTheDeviceWithANewClone() throws {
		let simulators = FakeSimulators()
		simulators.add("headless-a", udid: "USED")
		simulators.add("headless-a.next", udid: "LEFTOVER")
		let replacement = try XCTUnwrap(try simulator("a", simulators).replaceWithFreshClone("USED"))
		XCTAssertEqual(simulators.udids(named: "headless-a"), [replacement])
		XCTAssertNil(simulators.device("USED"), "the used device is deleted")
		XCTAssertEqual(simulators.udids(named: "headless-a.next"), [], "no staging device is left, an old one included")
		XCTAssertEqual(simulators.device(replacement)?.deviceType, "D-phone")
	}

	func testAReplacementKeepsTheDevicesOwnTypeAndRuntime() throws {
		let simulators = FakeSimulators()
		simulators.add("headless-a", udid: "TABLET", deviceType: "D-tablet", runtime: "R-26")
		let replacement = try XCTUnwrap(try simulator("a", simulators).replaceWithFreshClone("TABLET"))
		XCTAssertEqual(simulators.device(replacement)?.deviceType, "D-tablet", "an iPad someone made under the name stays an iPad")
		XCTAssertEqual(simulators.device(replacement)?.runtime, "R-26")
		XCTAssertEqual(simulators.udids(named: "headless-template.R-26.D-tablet").count, 1)
	}

	func testDoctorListsTemplatesApartFromTheDevicesItErases() throws {
		let simulators = FakeSimulators()
		simulators.add(templateName, udid: "T")
		simulators.add("headless-a", udid: "A")
		let doctor = HeadlessDoctor(directory: directory, processes: simulators.processes, project: .success(ToolTestProject(app: directory)))
		let texts = doctor.projectFile().map(\.text)
		XCTAssertTrue(texts.contains("simulator templates, which new devices are cloned from: \(templateName)"), "\(texts)")
		XCTAssertTrue(texts.contains("existing devices under that prefix, which test and reset erase: headless-a"), "\(texts)")
	}

	func testWithoutATemplateTheDeviceIsKeptForErasing() throws {
		let simulators = FakeSimulators()
		simulators.refuseClone = true
		simulators.add("headless-a", udid: "USED")
		XCTAssertNil(try simulator("a", simulators).replaceWithFreshClone("USED"))
		XCTAssertEqual(simulators.udids(named: "headless-a"), ["USED"], "untouched: the launch erases it as before")
	}
}
#endif
