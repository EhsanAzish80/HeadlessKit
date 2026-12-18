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
	private(set) var boots: [String: Int] = [:]
	var refuseClone = false
	/// What `clone` prints in place of the new device's UDID, the device still made.
	var cloneOutput: String?
	private(set) var clones: Set<String> = []
	func wasCloned(_ udid: String) -> Bool { lock.withLock { clones.contains(udid) } }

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
				let udid = UUID().uuidString
				devices[udid] = Device(name: target, deviceType: arguments[3], runtime: arguments[4])
				return Data("\(udid)\n".utf8)
			case "clone":
				guard refuseClone == false, let source = devices[target], source.state == "Shutdown" else { throw Refused() }
				let udid = UUID().uuidString
				devices[udid] = Device(name: arguments[3], deviceType: source.deviceType, runtime: source.runtime)
				clones.insert(udid)
				return Data("\(cloneOutput ?? udid)\n".utf8)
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

	private var records: HeadlessSimulatorTemplates.Records {
		HeadlessSimulatorTemplates.Records(directory: directory.appendingPathComponent("templates", isDirectory: true))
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

	func testRecordsHoldANameAndOnlyForAUDID() throws {
		let udid = UUID().uuidString
		try records.mark(.template, udid, name: "headless-template.R-27.D-phone")
		XCTAssertTrue(records.has(.template, udid, name: "headless-template.R-27.D-phone"))
		XCTAssertFalse(records.has(.template, udid, name: "headless-other"), "a record counts only under its name")
		XCTAssertFalse(records.has(.ready, udid, name: "headless-template.R-27.D-phone"))
		XCTAssertThrowsError(try records.mark(.template, "../escape", name: "x"))
		records.forget(udid)
		XCTAssertFalse(records.has(.template, udid, name: "headless-template.R-27.D-phone"))
	}

	func testNewDevicesAreClonedFromATemplatePreparedOnce() throws {
		let simulators = FakeSimulators()
		let output = OutputLines()
		let a = try simulator("a", simulators, output).buildDestination()

		let templates = simulators.udids(named: templateName)
		XCTAssertEqual(templates.count, 1)
		let template = try XCTUnwrap(templates.first)
		XCTAssertTrue(records.has(.template, template, name: templateName))
		XCTAssertTrue(records.has(.ready, template, name: templateName))
		XCTAssertEqual(simulators.bootCount(template), 1, "booted once, to the end of first boot")
		XCTAssertEqual(simulators.device(template)?.state, "Shutdown")
		XCTAssertEqual(simulators.udids(named: "headless-a"), [a])
		XCTAssertTrue(simulators.wasCloned(a))
		XCTAssertEqual(output.lines.last, "Created headless-a (\(a)) from a template")

		// The next device reuses it: no second first boot.
		let b = try simulator("b", simulators).buildDestination()
		XCTAssertTrue(simulators.wasCloned(b))
		XCTAssertEqual(simulators.udids(named: templateName), [template])
		XCTAssertEqual(simulators.bootCount(template), 1)
	}

	func testATemplateMadeButNotReadyFinishesItsFirstBoot() throws {
		let simulators = FakeSimulators()
		let template = UUID().uuidString
		simulators.add(templateName, udid: template)
		try records.mark(.template, template, name: templateName)
		_ = try simulator("a", simulators).buildDestination()
		XCTAssertEqual(simulators.bootCount(template), 1)
		XCTAssertTrue(records.has(.ready, template, name: templateName))
		_ = try simulator("b", simulators).buildDestination()
		XCTAssertEqual(simulators.bootCount(template), 1, "recorded ready the first time")
	}

	/// Review: a device that only carries the template's name (another runtime and type) was used.
	func testADeviceUnderTheTemplatesNameThatTheToolDidNotMakeIsLeftAlone() throws {
		let simulators = FakeSimulators()
		simulators.add(templateName, udid: "FOREIGN", deviceType: "D-tablet", runtime: "R-26")
		let output = OutputLines()
		let a = try simulator("a", simulators, output).buildDestination()
		XCTAssertFalse(simulators.wasCloned(a), "created the slow way")
		XCTAssertEqual(simulators.device(a)?.deviceType, "D-phone")
		XCTAssertEqual(simulators.bootCount("FOREIGN"), 0, "never booted")
		XCTAssertNotNil(simulators.device("FOREIGN"), "never deleted")
		XCTAssertTrue(output.lines.contains { $0.contains("did not record making") }, "\(output.lines)")
	}

	/// Review: with two same-name devices and no records, one was deleted and the other adopted.
	func testSeveralUnrecordedDevicesUnderTheTemplatesNameAreLeftAlone() throws {
		let simulators = FakeSimulators()
		simulators.add(templateName, udid: "ONE")
		simulators.add(templateName, udid: "TWO")
		let a = try simulator("a", simulators).buildDestination()
		XCTAssertFalse(simulators.wasCloned(a))
		XCTAssertEqual(simulators.udids(named: templateName), ["ONE", "TWO"])
		XCTAssertEqual(simulators.bootCount("ONE") + simulators.bootCount("TWO"), 0)
	}

	func testARecordedTemplateOfAnotherKindIsNotCloned() throws {
		let simulators = FakeSimulators()
		let template = UUID().uuidString
		simulators.add(templateName, udid: template, deviceType: "D-tablet", runtime: "R-26")
		try records.mark(.template, template, name: templateName)
		try records.mark(.ready, template, name: templateName)
		let a = try simulator("a", simulators).buildDestination()
		XCTAssertFalse(simulators.wasCloned(a), "a tablet on R-26 is not the phone template")
	}

	func testACloneThatFailsFallsBackToCreating() throws {
		let simulators = FakeSimulators()
		simulators.refuseClone = true
		let output = OutputLines()
		let a = try simulator("a", simulators, output).buildDestination()
		XCTAssertFalse(simulators.wasCloned(a))
		XCTAssertEqual(simulators.udids(named: "headless-a"), [a])
		XCTAssertTrue(output.lines.contains { $0.hasPrefix("Simulator template unavailable") }, "\(output.lines)")
		XCTAssertEqual(output.lines.last, "Created headless-a (\(a))")
	}

	func testAFreshLaunchReplacesTheDeviceWithANewClone() throws {
		let simulators = FakeSimulators()
		simulators.add("headless-a", udid: "USED")
		let replacement = try XCTUnwrap(try simulator("a", simulators).replaceWithFreshClone("USED"))
		XCTAssertEqual(simulators.udids(named: "headless-a"), [replacement])
		XCTAssertTrue(simulators.wasCloned(replacement))
		XCTAssertNil(simulators.device("USED"), "the used device is deleted")
		XCTAssertEqual(records.all(.staging).count, 0, "the staging record goes with the rename")
	}

	func testAnInterruptedRunsRecordedStagingCloneIsRemoved() throws {
		let simulators = FakeSimulators()
		simulators.add("headless-a", udid: "USED")
		let leftover = UUID().uuidString
		simulators.add("headless-a.next.0badf00d", udid: leftover)
		try records.mark(.staging, leftover, name: "headless-a.next.0badf00d")
		_ = try simulator("a", simulators).replaceWithFreshClone("USED")
		XCTAssertNil(simulators.device(leftover))
		XCTAssertTrue(records.all(.staging).isEmpty)
	}

	/// Review: a different device named like a staging clone was deleted before the clone failed.
	func testAnUnrecordedDeviceNamedLikeAStagingCloneIsLeftAlone() throws {
		let simulators = FakeSimulators()
		simulators.add("headless-a", udid: "USED")
		simulators.add("headless-a.next", udid: "OTHER", runtime: "R-26")
		simulators.add("headless-a.next.0badf00d", udid: "OTHER-2")
		simulators.refuseClone = true
		XCTAssertNil(try simulator("a", simulators).replaceWithFreshClone("USED"))
		XCTAssertNotNil(simulators.device("OTHER"))
		XCTAssertNotNil(simulators.device("OTHER-2"))
		XCTAssertEqual(simulators.udids(named: "headless-a"), ["USED"], "untouched: the launch erases it as before")
	}

	/// Review: `clone` succeeding with empty output let the original be deleted.
	func testAReplacementIsVerifiedBeforeTheOriginalIsDeleted() throws {
		let simulators = FakeSimulators()
		let used = UUID().uuidString
		simulators.add("headless-a", udid: used)
		simulators.cloneOutput = ""
		XCTAssertNil(try simulator("a", simulators).replaceWithFreshClone(used))
		XCTAssertNotNil(simulators.device(used), "kept, for erasing")

		simulators.cloneOutput = used // A real UDID, but not the clone's: rejected, and nothing deleted.
		XCTAssertNil(try simulator("a", simulators).replaceWithFreshClone(used))
		XCTAssertNotNil(simulators.device(used))
		XCTAssertEqual(simulators.udids(named: "headless-a"), [used])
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
}
#endif
