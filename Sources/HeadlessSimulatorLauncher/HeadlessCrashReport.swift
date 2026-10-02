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

	/// How much of a file's end `lastLines(of:count:)` reads: an app can write a great deal to its
	/// standard error, and only its last lines are shown.
	static let tailBytes: UInt64 = 16 * 1024

	/// The last `count` non-empty lines of the text file at `file`, read from its last `tailBytes`
	/// bytes alone; none when it cannot be read. A line cut by that bound is left out.
	static func lastLines(of file: URL, count: Int) -> [String] {
		guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
		defer { try? handle.close() } // Read-only: nothing is lost if closing fails.
		guard let size = try? handle.seekToEnd() else { return [] }
		let start = size > tailBytes ? size - tailBytes : 0
		guard (try? handle.seek(toOffset: start)) != nil,
			  let data = try? handle.read(upToCount: Int(tailBytes)) else {
			return []
		}
		var lines = String(decoding: data, as: UTF8.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
		if start > 0 { lines.removeFirst() } // The read began inside this line.
		return Array(lines
			.map { $0.trimmingCharacters(in: .whitespaces) }
			.filter { $0.isEmpty == false }
			.suffix(count))
	}

	/// Whether `name` is exactly `<executable>-YYYY-MM-DD-HHMMSS.ips`, a crash report's file name:
	/// `Counter-Helper-2026-10-02-101010.ips` is not a report of `Counter`.
	static func isReportName(_ name: String, executable: String) -> Bool {
		let prefix = executable + "-"
		let suffix = ".ips"
		guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { return false }
		let stamp = name.dropFirst(prefix.count).dropLast(suffix.count)
		let shape = "dddd-dd-dd-dddddd"
		return stamp.count == shape.count && zip(stamp, shape).allSatisfy { character, expected in
			expected == "d" ? ("0"..."9").contains(character) : character == expected
		}
	}

	/// The newest report of `executable` in `directory` (`isReportName`) modified at or after `since`,
	/// to the second: a file system may keep no finer time than that.
	///
	/// When `pid`, the launched process, is known, only a report that names that process is this
	/// launch's: one that names another, or none it can read yet, is passed over. Without a `pid` a
	/// report is taken by its time alone.
	static func newest(in directory: URL, executable: String, since: Date, pid: Int32? = nil) -> URL? {
		let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		let earliest = since.timeIntervalSince1970.rounded(.down)
		return files
			.filter { isReportName($0.lastPathComponent, executable: executable) }
			.compactMap { file -> (URL, Date)? in
				guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
					  modified.timeIntervalSince1970 >= earliest else {
					return nil
				}
				return (file, modified)
			}
			.sorted { $0.1 > $1.1 }
			.first { candidate in
				guard let pid else { return true }
				// A report that names no process, or is still being written, is not known to be this
				// launch's: passed over, and the bounded wait goes on.
				return processIdentifier(in: candidate.0) == pid
			}
			// Under `directory` as it was given: a listing may spell the same path differently.
			.map { directory.appendingPathComponent($0.0.lastPathComponent) }
	}

	/// The JSON body of an `.ips` report: the file is a one-line JSON header, then the body. Nil for
	/// a file that cannot be read or is not in this format.
	private static func body(of report: URL) -> [String: JSONValue]? {
		guard let data = try? Data(contentsOf: report),
			  let newline = data.firstIndex(of: UInt8(ascii: "\n")) else {
			return nil
		}
		return try? HeadlessCoding.makeDecoder().decode(JSONValue.self, from: data[data.index(after: newline)...]).objectValue
	}

	/// The process a report is about (its body's `pid`), when it says.
	static func processIdentifier(in report: URL) -> Int32? {
		body(of: report)?["pid"]?.intValue.flatMap(Int32.init(exactly:))
	}

	/// The lines of an `.ips` report that say why the process ended: its exception, its termination
	/// and the application-specific information (a `fatalError`'s text, dyld's missing library).
	///
	/// Anything absent or unreadable is left out; a report that is not in this format gives no lines.
	static func summary(of report: URL) -> [String] {
		guard let body = body(of: report) else { return [] }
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
