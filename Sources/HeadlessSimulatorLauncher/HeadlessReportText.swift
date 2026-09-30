//
//  HeadlessReportText.swift
//  HeadlessSimulatorLauncher
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessScenario

/// How `headless test` prints report messages.
enum HeadlessReportText {

	/// How `test` marks a step: `✓` passed, `–` skipped because its `unless` held (not a warning), `⚠︎`
	/// a best-effort failure (a warning), `✗` a failure. Skipped is decided first: a skipped step
	/// has no failures, so it would otherwise print as passed.
	static func mark(for step: StepReport) -> String {
		if step.skipped { return "–" }
		if step.passed { return "✓" }
		return step.bestEffort ? "⚠︎" : "✗"
	}

	/// Every line of every message, indented: the first by `indent`, a message's continuation lines
	/// two spaces deeper, so a multi-line failure still reads as one.
	static func indented(_ messages: [String], by indent: String) -> [String] {
		messages.flatMap { message in
			message.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
				(index == 0 ? indent : indent + "  ") + line
			}
		}
	}
}

#endif
#endif
