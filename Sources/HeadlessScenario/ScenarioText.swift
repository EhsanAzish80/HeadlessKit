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

	/// `text` with what a reader cannot see written out as `\u{202F}`: every non-ASCII space and
	/// separator, control and format character (a no-break space, a zero-width joiner, a
	/// direction mark). A failure prints what was expected beside what was found, and a locale's
	/// narrow no-break space in `9:30 AM` otherwise reads exactly as the space that was expected.
	/// ASCII is left as it is: JSON has already escaped its control characters.
	package static func visible(_ text: String) -> String {
		var result = ""
		for scalar in text.unicodeScalars {
			guard scalar.isASCII == false else {
				result.unicodeScalars.append(scalar)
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

	/// `on 'home'; state: {"count":3}` — where `response` says the app is and what its screen
	/// holds, the state cut at ``stateLimit`` characters.
	package static func whereabouts(in response: Response) -> String {
		let state = visible(response.state.jsonString)
		let shown = state.count > stateLimit ? state.prefix(stateLimit) + "… (cut; the report has it whole)" : state
		return "on '\(visible(response.route.rawValue))'; state: \(shown)"
	}
}

#endif
