//
//  ScenarioText.swift
//  HeadlessScenario
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

import Foundation
import HeadlessKit

/// How a failure's text shows what the app answered.
package enum ScenarioText {

	/// JSON text with what a reader cannot see written out as `\u{202F}`: every non-ASCII space
	/// and separator, control and format character (a no-break space, a zero-width joiner, a
	/// direction mark). A failure prints what was expected beside what was found, and a locale's
	/// narrow no-break space in `9:30 AM` otherwise reads exactly as the space that was expected.
	/// ASCII is left as it is: JSON has already escaped its control characters and its
	/// backslashes, so a value that holds the six characters `\u{A0}` reads `\\u{A0}`.
	package static func visible(json text: String) -> String {
		escaped(text, ascii: false)
	}

	/// A string that is not JSON (a route, a regular expression as the scenario writes it), with
	/// the same written out, and its ASCII control characters and backslashes too: `\` is `\\`.
	/// Without that, a route that holds U+00A0 and one that holds the six characters `\u{A0}`
	/// would print alike.
	package static func visible(raw text: String) -> String {
		escaped(text, ascii: true)
	}

	private static func escaped(_ text: String, ascii: Bool) -> String {
		var result = ""
		for scalar in text.unicodeScalars {
			guard scalar.isASCII == false else {
				if ascii, scalar == "\\" {
					result += "\\\\"
				} else if ascii, scalar.value < 0x20 || scalar.value == 0x7F {
					result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
				} else {
					result.unicodeScalars.append(scalar)
				}
				continue
			}
			switch scalar.properties.generalCategory {
			case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format:
				result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
			default:
				result.unicodeScalars.append(scalar)
			}
		}
		return result
	}

	/// How much of a state a failure's text quotes: enough to see what the screen held, and a
	/// report keeps the whole response.
	static let stateLimit = 1_000

	/// A driver may format a timeout before the runner sees the error. Share only this step's
	/// mask so a cut cannot leave a prefix of a sensitive value in either timeout diagnostic.
	@TaskLocal static var redaction: ReportRedaction?

	/// `on 'home'; state: {"count":3}` — where `response` says the app is and what its screen
	/// holds, the state cut at ``stateLimit`` characters. `keptInReport` says whether the step's
	/// report holds this response, so a cut state can be read there whole: a failed step's own
	/// response is, an answer to a read made only for the failure's text is not.
	package static func whereabouts(in response: Response, keptInReport: Bool) -> String {
		let original = visible(json: response.state.jsonString)
		let state = redaction?.text(original) ?? original
		let note = keptInReport ? "… (cut; the report has it whole)" : "… (cut)"
		let shown = state.count > stateLimit ? state.prefix(stateLimit) + note : state
		return "on '\(visible(raw: response.route.rawValue))'; state: \(shown)"
	}
}

#endif
