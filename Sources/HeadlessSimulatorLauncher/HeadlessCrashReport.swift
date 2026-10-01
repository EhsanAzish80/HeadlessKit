//
//  HeadlessCrashReport.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit

/// What a launch that exited left behind, read for the failure's message. Every function answers
/// with nothing when there is nothing usable: the message then falls back to its hint.
enum HeadlessCrashReport {

	/// `CFBundleExecutable` from the app's Info.plist: what a crash report's file name starts with.
	static func executableName(of app: URL) -> String? {
		guard let data = try? Data(contentsOf: app.appendingPathComponent("Info.plist")),
			  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
			  let name = info["CFBundleExecutable"] as? String, name.isEmpty == false else {
			return nil
		}
		return name
	}

	/// The last `count` non-empty lines of the text file at `file`; none when it cannot be read.
	static func lastLines(of file: URL, count: Int) -> [String] {
		guard let data = try? Data(contentsOf: file) else { return [] }
		let lines = String(decoding: data, as: UTF8.self)
			.split(whereSeparator: \.isNewline)
			.map { $0.trimmingCharacters(in: .whitespaces) }
			.filter { $0.isEmpty == false }
		return Array(lines.suffix(count))
	}

	/// The newest `<executable>-….ips` in `directory` modified at or after `since`, to the second: a
	/// file system may keep no finer time than that.
	static func newest(in directory: URL, executable: String, since: Date) -> URL? {
		let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		let earliest = since.timeIntervalSince1970.rounded(.down)
		return files
			.filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix(executable + "-") }
			.compactMap { file -> (URL, Date)? in
				guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
					  modified.timeIntervalSince1970 >= earliest else {
					return nil
				}
				return (file, modified)
			}
			.max { $0.1 < $1.1 }
			// Under `directory` as it was given: a listing may spell the same path differently.
			.map { directory.appendingPathComponent($0.0.lastPathComponent) }
	}

	/// The lines of an `.ips` report that say why the process ended: its exception, its termination
	/// and the application-specific information (a `fatalError`'s text, dyld's missing library).
	///
	/// An `.ips` file is a one-line JSON header, then a JSON body. Anything absent or unreadable
	/// is left out; a report that is not in this format gives no lines.
	static func summary(of report: URL) -> [String] {
		guard let data = try? Data(contentsOf: report),
			  let newline = data.firstIndex(of: UInt8(ascii: "\n")),
			  let body = try? HeadlessCoding.makeDecoder().decode(JSONValue.self, from: data[data.index(after: newline)...]).objectValue else {
			return []
		}
		func text(_ value: JSONValue?) -> String? {
			guard let value else { return nil }
			if let string = value.stringValue { return string.isEmpty ? nil : string }
			return value.objectValue == nil && value.arrayValue == nil && value != .null ? value.jsonString : nil
		}
		var lines: [String] = []
		if let exception = body["exception"]?.objectValue, let type = text(exception["type"]) {
			let signal = text(exception["signal"]).map { " (\($0))" } ?? ""
			let subtype = text(exception["subtype"]).map { ", \($0)" } ?? ""
			lines.append("exception: \(type)\(signal)\(subtype)")
		}
		if let termination = body["termination"]?.objectValue {
			let parts = [text(termination["namespace"]), text(termination["code"]).map { "code \($0)" }, text(termination["indicator"])].compactMap { $0 }
			if parts.isEmpty == false {
				lines.append("termination: \(parts.joined(separator: ", "))")
			}
			lines += (termination["reasons"]?.arrayValue ?? []).compactMap(text).map { "  \($0)" }
		}
		if let information = body["asi"]?.objectValue {
			for image in information.keys.sorted() {
				lines += (information[image]?.arrayValue ?? []).compactMap(text).map { "\(image): \($0)" }
			}
		}
		return lines
	}
}

#endif
#endif
