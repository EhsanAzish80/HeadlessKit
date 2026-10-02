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

	/// How much of a file's end `lastLines(of:count:)` and `terminationReason(in:)` read: an app can
	/// write a great deal to its standard error, and only its end is shown. An exception's reason
	/// stands above its call stack, a few kilobytes from the end.
	static let tailBytes: UInt64 = 64 * 1024

	/// The last `count` non-empty lines of the text file at `file`, read from its last `tailBytes`
	/// bytes alone; none when it cannot be read. A line cut by that bound is left out.
	static func lastLines(of file: URL, count: Int) -> [String] {
		Array(tailLines(of: file).suffix(count))
	}

	/// What the runtime wrote to the standard error at `file` as it ended the process, from its
	/// last `tailBytes` bytes: the `*** Terminating app due to uncaught exception …, reason: …`
	/// line of an Objective-C exception with what follows it up to the call stack, or else the
	/// last `Fatal error:` line of a Swift trap. The call stack that follows fills the last lines
	/// of the file, so the tail alone shows frames and not the reason. None when neither is there.
	static func terminationReason(in file: URL) -> [String] {
		let lines = tailLines(of: file)
		if let start = lines.lastIndex(where: { $0.contains("*** Terminating app") }) {
			let reason = lines[start...].prefix { $0.hasPrefix("*** First throw call stack") == false }
			return reason.prefix(reasonLines).map(cut)
		}
		return lines.last { $0.contains("Fatal error:") }.map { [cut($0)] } ?? []
	}

	/// How many lines, and how much of each, ``terminationReason(in:)`` shows: a reason is a
	/// sentence or two, and an exception may carry a whole document in its place.
	static let reasonLines = 8
	static let reasonLineLength = 600

	private static func cut(_ line: String) -> String {
		line.count > reasonLineLength ? line.prefix(reasonLineLength) + "…" : line
	}

	/// The non-empty lines in the last `tailBytes` bytes of the text file at `file`, trimmed; none
	/// when it cannot be read. A line cut by that bound is left out.
	private static func tailLines(of file: URL) -> [String] {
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
		return lines
			.map { $0.trimmingCharacters(in: .whitespaces) }
			.filter { $0.isEmpty == false }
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

	/// The lines of an `.ips` report that say why the process ended: its exception, its termination,
	/// the application-specific information when the report has any (a `fatalError`'s text, dyld's
	/// missing library; a Simulator report on iOS 27.0 has none, and the reason is then only on
	/// standard error), and where in the app's own source it ended: the first frame with a source
	/// file, of the exception's backtrace when there is one, else of the thread that crashed.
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
		let raised = body["lastExceptionBacktrace"]?.arrayValue
		let crashed = body["faultingThread"]?.intValue.flatMap { index -> [JSONValue]? in
			guard let threads = body["threads"]?.arrayValue, threads.indices.contains(index) else { return nil }
			return threads[index].objectValue?["frames"]?.arrayValue
		}
		// Frames of the system's libraries carry no source file: the first that does is the app's.
		if let frame = (raised ?? crashed ?? []).lazy.compactMap(\.objectValue).first(where: { text($0["sourceFile"]) != nil }),
		   let file = text(frame["sourceFile"]) {
			let line = text(frame["sourceLine"]).map { ":\($0)" } ?? ""
			let symbol = text(frame["symbol"]).map { " in \($0)" } ?? ""
			lines.append("\(raised == nil ? "crashed" : "raised") at \(file)\(line)\(symbol)")
		}
		return lines
	}
}

#endif
#endif
