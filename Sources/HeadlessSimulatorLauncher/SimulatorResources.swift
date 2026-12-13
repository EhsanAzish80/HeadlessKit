#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// Simulator-wide inputs are prepared once per installation, outside app launch retries.
struct SimulatorResources: Sendable {
	var photos: [HeadlessProjectFile.StagedEntry] = []
	var location: String?
	var appearance: String?
	var locale: String?

	init(_ value: JSONValue, directory: URL) throws {
		guard let fields = value.objectValue,
			  Set(fields.keys).isSubset(of: ["photos", "location", "appearance", "locale"]) else {
			throw HeadlessUsageError("resources expects an object with photos, location, appearance or locale")
		}
		if let input = fields["photos"] {
			guard let paths = input.arrayValue else { throw HeadlessUsageError("resources.photos expects an array of paths") }
			for path in paths {
				guard let text = path.stringValue, !text.contains("\0"),
					  let file = try HeadlessProjectFile.stagedEntries(["photo": path], directory: directory).first,
					  !file.isDirectory else { throw HeadlessUsageError("resources.photos expects project files") }
				photos.append(file)
			}
		}
		if let input = fields["location"] {
			guard let pair = input.objectValue, pair.count == 2,
				  let lat = pair["latitude"]?.numberValue, (-90...90).contains(lat),
				  let lon = pair["longitude"]?.numberValue, (-180...180).contains(lon) else {
				throw HeadlessUsageError("resources.location requires latitude within ±90 and longitude within ±180")
			}
			location = "\(lat),\(lon)"
		}
		if let input = fields["appearance"] {
			guard let text = input.stringValue, ["light", "dark"].contains(text) else {
				throw HeadlessUsageError("resources.appearance expects light or dark")
			}
			appearance = text
		}
		if let input = fields["locale"] {
			guard let text = input.stringValue, Locale.availableIdentifiers.contains(text) else {
				throw HeadlessUsageError("resources.locale expects an available locale such as de_DE")
			}
			locale = text
		}
	}

	func prepare(_ udid: String, run: ([String]) throws -> Void) throws {
		for photo in photos {
			try HeadlessProjectFile.recheckSource(photo, refuse: { .init(description: "resources.photos: \($0)") })
		}
		if let appearance { try run(["ui", udid, "appearance", appearance]) }
		if let location { try run(["location", udid, "set", location]) }
		if !photos.isEmpty { try run(["addmedia", udid] + photos.map(\.source)) }
	}
}

extension HeadlessLaunchPreparation {
	/// Apply the same launch fields as a headless.json project after parsing app-specific options.
	/// Photo paths are relative to the project directory. A failed validation leaves the plan intact.
	public mutating func applySimulatorOptions(resources: JSONValue?, requires: JSONValue?, relativeTo directory: URL) throws {
		let inputs = try resources.map { try SimulatorResources($0, directory: directory) }
		if let inputs {
			guard self.resources == nil else { throw HeadlessUsageError("resources already configured") }
			if inputs.locale != nil, arguments.contains("-AppleLocale") {
				throw HeadlessUsageError("use only one of resources.locale and -AppleLocale")
			}
		}
		if let requires {
			guard let names = requires.arrayValue, names.allSatisfy({ $0.stringValue?.isEmpty == false }) else {
				throw HeadlessUsageError("requires expects an array of capability names")
			}
			requiredCapabilities = names.compactMap(\.stringValue)
		}
		if let inputs {
			self.resources = inputs
			if let locale = inputs.locale { arguments += ["-AppleLocale", locale] }
		}
	}

	func checkCapabilities(_ hello: ServerHello) throws {
		let offered = hello.capabilities?.value(at: "/capabilities")?.objectValue ?? [:]
		let missing = requiredCapabilities.filter { offered[$0] != true }
		if !missing.isEmpty {
			throw HeadlessUsageError("app lacks required capabilities: \(missing.joined(separator: ", "))")
		}
	}
}

#endif
#endif
