//
//  HeadlessOpenURL.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation

/// A deep link a scenario's `openURL` step, or `headless open`, hands to a running app: reading it,
/// and writing it where it may be logged.
package enum HeadlessOpenURL {

	/// `text` as the URL to open: one with a scheme, read as written. Nil for anything else, a
	/// string that would need its characters encoded first included, so what is opened is what
	/// was written.
	package static func url(_ text: String) -> URL? {
		guard let url = URL(string: text, encodingInvalidCharacters: false), url.scheme?.isEmpty == false else { return nil }
		return url
	}

	/// `text` as it may be printed: every query value replaced by `…` and the fragment too, since a
	/// link carries tokens there (`shell://reset-password?token=…`). The scheme, host, path and the
	/// query's names stay, which is what tells one link from another. Works on text, so a string
	/// that is not a URL, or still holds `${…}`, is redacted the same way.
	package static func redacted(_ text: String) -> String {
		let fragment = text.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
		let query = fragment[0].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
		var result = String(query[0])
		if query.count > 1 {
			let items = query[1].split(separator: "&", omittingEmptySubsequences: false).map { item in
				item.firstIndex(of: "=").map { "\(item[..<$0])=…" } ?? String(item)
			}
			result += "?" + items.joined(separator: "&")
		}
		return fragment.count > 1 ? result + "#…" : result
	}

	/// `message` with every spelling of `url` replaced by its redacted form: a tool that fails names
	/// its whole command line, the link included.
	package static func redacting(_ url: URL, in message: String) -> String {
		message.replacingOccurrences(of: url.absoluteString, with: redacted(url.absoluteString))
	}
}

#endif
