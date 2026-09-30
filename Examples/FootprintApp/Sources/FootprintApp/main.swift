//
//  main.swift
//  FootprintApp
//
//  AIA-1006. An adopter reduced to what the Release-footprint check needs: it links the kit in
//  every configuration and uses it only in Debug, as an app's headless mode does.
//

import Foundation
import HeadlessKit
import HeadlessKitTransport
import HeadlessScenario

#if DEBUG

@MainActor
final class Counter: HeadlessApplication {
	var count = 0
	func currentScreen() -> any HeadlessScreen { CounterScreen(counter: self) }
}

@MainActor
struct CounterScreen: HeadlessScreen {
	let counter: Counter
	var route: Route { "counter" }
	func state() -> JSONValue { ["count": .number(Double(counter.count))] }
	func actions() -> [HeadlessAction] {
		[
			HeadlessAction("increment", summary: "Add one.") { [counter] _ in
				counter.count += 1
				return nil
			}
		]
	}
}

/// Serves the counter until the process ends. The endpoint path is the string the check looks for.
@MainActor
func serveHeadless() async throws {
	let endpointFile = URL.applicationSupportDirectory.appending(path: "Headless/endpoint.json")
	let server = HeadlessServer(session: HeadlessSession(application: Counter()), endpointFile: endpointFile)
	print(try await server.start())
	while true {
		try await Task.sleep(for: .seconds(3600))
	}
}

/// Checks a scenario without running it, so the example uses all three products.
func checkScenario(at path: String) throws {
	let scenario = try JSONDecoder().decode(Scenario.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
	print(scenario.name)
}

if CommandLine.arguments.contains("--headless") {
	try await serveHeadless()
}
if let index = CommandLine.arguments.firstIndex(of: "--scenario"), index + 1 < CommandLine.arguments.count {
	try checkScenario(at: CommandLine.arguments[index + 1])
}

#endif

print("FootprintApp")
