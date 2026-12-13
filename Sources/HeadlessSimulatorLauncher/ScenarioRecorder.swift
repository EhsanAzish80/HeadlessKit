#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import CryptoKit
import HeadlessKit
import HeadlessKitTransport
import HeadlessScenario

/// One recording per live endpoint, shared across invocations of the command line.
struct ScenarioRecorder {
	struct Draft: Codable {
		let include: Set<String>
		var steps: [Step] = []
	}

	let file: URL

	init(endpoint: HeadlessEndpoint, directory: URL = FileManager.default.temporaryDirectory) {
		let key = SHA256.hash(data: Data(endpoint.token.utf8)).map { String(format: "%02x", $0) }.joined()
		file = directory.appendingPathComponent("headless-record-\(key).json")
	}

	func start(include: Set<String>) throws {
		guard !FileManager.default.fileExists(atPath: file.path) else {
			throw HeadlessUsageError("already recording. Use record stop or record cancel.")
		}
		try save(Draft(include: include))
	}

	private func save(_ draft: Draft) throws {
		try HeadlessEndpoint.writeOwnerOnly(HeadlessCoding.makeEncoder().encode(draft), to: file)
	}

	private func read() throws -> Draft {
		guard FileManager.default.fileExists(atPath: file.path) else { throw HeadlessUsageError("no recording in progress") }
		return try HeadlessCoding.makeDecoder().decode(Draft.self, from: Data(contentsOf: file))
	}

	func append(_ command: Command, response: Response) throws {
		guard response.ok, FileManager.default.fileExists(atPath: file.path) else { return }
		var draft = try read()
		let expect: [Expectation] = [.route(response.route)]
		func arguments(_ values: [String: JSONValue]) -> [String: JSONValue] {
			var result = values
			for (index, key) in values.keys.sorted().enumerated() where !draft.include.contains(key) {
				result[key] = .string("${env:HEADLESS_STEP_\(draft.steps.count)_ARG_\(index)}")
			}
			return result
		}
		let step: Step
		switch command {
		case .help, .map: return
		case .state: step = Step(expect: expect)
		case .goto(let route): step = Step(goto: route, expect: expect)
		case .perform(let action, let values):
			step = Step(perform: Perform(action: action, arguments: arguments(values)), expect: expect)
		case .wait(let condition, let values, let timeout):
			let args = condition == HeadlessSession.routeCondition ? values : arguments(values)
			step = Step(wait: Wait(condition: condition, arguments: args, timeout: timeout), expect: expect)
		}
		draft.steps.append(step)
		try save(draft)
	}

	func stop(to destination: URL) throws {
		let draft = try read()
		let scenario = Scenario(name: destination.deletingPathExtension().lastPathComponent,
			installations: ["a": Installation()], steps: draft.steps)
		try scenario.validate()
		let encoder = HeadlessCoding.makeEncoder()
		encoder.outputFormatting.insert(.prettyPrinted)
		try encoder.encode(scenario).write(to: destination, options: .withoutOverwriting)
		try cancel()
	}

	func cancel() throws { try FileManager.default.removeItem(at: file) }
}

#endif
#endif
