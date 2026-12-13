#if DEBUG || HeadlessHost
import Foundation

/// A session's live notifications. Publish only values safe to show to a headless client.
@MainActor
public final class HeadlessEvents {
	private var sinks: [UUID: (JSONValue) -> Void] = [:]

	public init() {}

	public func emit(_ name: String, data: JSONValue = .null) {
		let event: JSONValue = ["event": .string(name), "data": data]
		for sink in Array(sinks.values) { sink(event) }
	}

	package func subscribe(_ sink: @escaping (JSONValue) -> Void) -> UUID {
		let id = UUID()
		sinks[id] = sink
		return id
	}

	package func unsubscribe(_ id: UUID) { sinks[id] = nil }
}

/// Optional adapter features. Keep the event source stable for the lifetime of the session.
@MainActor
public protocol HeadlessFeatures: HeadlessApplication {
	var headlessCapabilities: [String: Bool] { get }
	var headlessEvents: HeadlessEvents? { get }
}

extension HeadlessFeatures {
	public var headlessCapabilities: [String: Bool] { [:] }
	public var headlessEvents: HeadlessEvents? { nil }
}
#endif
