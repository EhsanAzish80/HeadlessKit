#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import CryptoKit
import Darwin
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

	// The draft is replaced atomically, so lock a stable sibling inode across the whole
	// read/modify/write operation. Closing the descriptor releases the lock on every exit.
	private func withLock(_ update: () throws -> Void) throws {
		let lock = file.appendingPathExtension("lock")
		let fd = open(lock.path, O_RDWR | O_CREAT | O_EXLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
		guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
		defer { close(fd) }
		try update()
	}

	func start(include: Set<String>) throws {
		try withLock {
			guard !FileManager.default.fileExists(atPath: file.path) else {
				throw HeadlessUsageError("already recording. Use record stop or record cancel.")
			}
			try save(Draft(include: include))
		}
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
		try withLock {
			// A stop or cancel may have won the lock after the fast path above.
			guard FileManager.default.fileExists(atPath: file.path) else { return }
			var draft = try read()
			guard let step = Self.step(for: command, route: response.route, draft: draft) else { return }
			draft.steps.append(step)
			try save(draft)
		}
	}

	private static func step(for command: Command, route: Route, draft: Draft) -> Step? {
		let expect: [Expectation] = [.route(Route(Scenario.literal(route.rawValue)))]
		func arguments(_ values: [String: JSONValue], includeRoute: Bool = false) -> [String: JSONValue] {
			var result = values
			for (index, key) in values.keys.sorted().enumerated() {
				if draft.include.contains(key) || (includeRoute && key == "route") {
					result[key] = values[key].map(Scenario.literal)
				} else {
					result[key] = .string("${env:HEADLESS_STEP_\(draft.steps.count)_ARG_\(index)}")
				}
			}
			return result
		}
		switch command {
		case .help, .map: return nil
		case .state: return Step(expect: expect)
		case .goto(let route): return Step(goto: Route(Scenario.literal(route.rawValue)), expect: expect)
		case .perform(let action, let values):
			return Step(perform: Perform(action: Scenario.literal(action), arguments: arguments(values)), expect: expect)
		case .wait(let condition, let values, let timeout):
			let args = arguments(values, includeRoute: condition == HeadlessSession.routeCondition)
			return Step(wait: Wait(condition: Scenario.literal(condition), arguments: args, timeout: timeout), expect: expect)
		}
	}

	func stop(to destination: URL) throws {
		try withLock {
			let draft = try read()
			let scenario = Scenario(name: destination.deletingPathExtension().lastPathComponent,
				installations: ["a": Installation()], steps: draft.steps)
			try scenario.validate()
			let encoder = HeadlessCoding.makeEncoder()
			encoder.outputFormatting.insert(.prettyPrinted)
			try encoder.encode(scenario).write(to: destination, options: .withoutOverwriting)
			try FileManager.default.removeItem(at: file)
		}
	}

	func cancel() throws {
		try withLock { try FileManager.default.removeItem(at: file) }
	}
}

#endif
#endif
