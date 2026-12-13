#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit
import HeadlessScenario

/// A tools-only stdio server. No shell, file paths or host environment are exposed to tools.
struct MCPServer {
	let target: LiveTarget
	private enum Phase { case new, negotiated, ready }
	private var phase = Phase.new

	init(target: LiveTarget) { self.target = target }

	private enum Tool: String, CaseIterable {
		case state = "headless_get_state"
		case map = "headless_get_navigation_map"
		case capabilities = "headless_get_capabilities"
		case perform = "headless_perform_action"
		case navigate = "headless_navigate"
		case wait = "headless_wait"
		case scenario = "headless_run_scenario"

		var summary: String {
			switch self {
			case .state: "Read the current screen and available actions."
			case .map: "Read declared navigation and available transitions."
			case .capabilities: "Read platform and adapter capabilities."
			case .perform: "Execute an offered action with typed JSON arguments."
			case .navigate: "Go to a route by an available unambiguous transition."
			case .wait: "Wait for a condition, such as route, with an optional timeout in seconds."
			case .scenario: "Run an inline scenario on the running app. One installation, no launch options, relaunch or openURL."
			}
		}

		var fields: [String: String] {
			switch self {
			case .state, .map, .capabilities: [:]
			case .perform: ["action": "string", "arguments": "object"]
			case .navigate: ["route": "string"]
			case .wait: ["condition": "string", "arguments": "object", "timeout": "number"]
			case .scenario: ["scenario": "object"]
			}
		}

		var required: [String] { fields.keys.filter { !["arguments", "timeout"].contains($0) }.sorted() }

		var schema: JSONValue {
			["name": .string(rawValue), "description": .string(summary), "inputSchema": [
				"type": "object", "additionalProperties": false,
				"properties": .object(fields.mapValues { ["type": .string($0)] }),
				"required": .array(required.map(JSONValue.string))
			]]
		}

		func accepts(_ args: [String: JSONValue]) -> Bool {
			guard required.allSatisfy({ args[$0] != nil }) else { return false }
			return args.allSatisfy { key, value in
				switch (fields[key], value) {
				case ("string", .string), ("number", .number), ("object", .object): true
				default: false
				}
			}
		}
	}

	mutating func reply(_ line: String) async -> JSONValue? {
		let message: JSONValue
		do {
			message = try HeadlessCoding.makeDecoder().decode(JSONValue.self, from: Data(line.utf8))
		} catch {
			return Self.error(.null, -32700, "Parse error")
		}
		guard let request = message.objectValue, request["jsonrpc"] == "2.0",
			  let method = request["method"]?.stringValue else { return Self.error(.null, -32600, "Invalid request") }
		guard let id = request["id"] else {
			if method == "notifications/initialized", phase == .negotiated { phase = .ready }
			return nil
		}
		guard id.stringValue != nil || id.intValue != nil else { return Self.error(.null, -32600, "Invalid request ID") }
		func result(_ value: JSONValue) -> JSONValue { ["jsonrpc": "2.0", "id": id, "result": value] }
		let params = request["params"]?.objectValue ?? [:]
		if method == "ping" { return result([:]) }
		if method == "initialize", phase == .new {
			guard params["protocolVersion"]?.stringValue != nil else { return Self.error(id, -32602, "Missing protocolVersion") }
			phase = .negotiated
			return result(["protocolVersion": "2025-11-25", "capabilities": ["tools": [:]],
						   "serverInfo": ["name": "HeadlessKit", "version": "1"]])
		}
		guard phase == .ready else { return Self.error(id, -32600, "Initialization required") }
		if method == "tools/list" { return result(["tools": .array(Tool.allCases.map(\.schema))]) }
		guard method == "tools/call" else { return Self.error(id, -32601, "Method not found") }
		guard let name = params["name"]?.stringValue, let tool = Tool(rawValue: name),
			  let args = (params["arguments"] ?? .object([:])).objectValue, tool.accepts(args) else {
			return Self.error(id, -32602, "Unknown tool or invalid tool arguments")
		}
		do {
			let (document, failed) = try await call(tool, args)
			return result(["content": [["type": "text", "text": .string(document.jsonString)]],
						   "structuredContent": document, "isError": .bool(failed)])
		} catch {
			return result(["content": [["type": "text", "text": .string(String(describing: error))]], "isError": true])
		}
	}

	private static func error(_ id: JSONValue, _ code: Int, _ message: String) -> JSONValue {
		["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
	}

	private func call(_ tool: Tool, _ args: [String: JSONValue]) async throws -> (JSONValue, Bool) {
		let command: Command
		let arguments = args["arguments"]?.objectValue ?? [:]
		switch tool {
		case .state: command = .state
		case .map: command = .map
		case .capabilities: return (try await target.capabilities(), false)
		case .perform: command = .perform(action: args["action"]?.stringValue ?? "", arguments: arguments)
		case .navigate: command = .goto(Route(args["route"]?.stringValue ?? ""))
		case .wait:
			command = .wait(condition: args["condition"]?.stringValue ?? "", arguments: arguments, timeout: args["timeout"]?.numberValue)
		case .scenario:
			let scenario = try HeadlessCoding.makeDecoder().decode(Scenario.self, from: Data((args["scenario"] ?? .null).jsonString.utf8))
			let report = try await target.scenario(scenario, environment: [:])
			return (try LiveTarget.document(report), !report.passed)
		}
		let response = try await target.send(command)
		return (response.document, !response.ok)
	}
}

#endif
#endif
