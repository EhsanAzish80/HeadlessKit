//
//  CountedAnimationsTests.swift
//  HeadlessKitTests
//

import XCTest
@testable import HeadlessKit

/// The count `HeadlessUIView` keeps and `HeadlessUIKit.settle` waits on. The UIKit side runs only
/// in the UIKit example's scenario (scripts/check-example.sh UIKitCounterApp); this is its rule.
@MainActor
final class CountedAnimationsTests: XCTestCase {

	/// The count rises when an animation starts and falls only once its completion has run, so a
	/// chain started in the completion never reads 0 between two links.
	func testTheCountFallsOnlyAfterTheCompletionHasRun() {
		let start = CountedAnimations.running
		var seenInCompletion: [Int] = []
		var next: ((Bool) -> Void)?
		let first = CountedAnimations.begin { finished in
			XCTAssertTrue(finished, "the flag reaches the app's completion")
			seenInCompletion.append(CountedAnimations.running)
			next = CountedAnimations.begin(nil) // The chain's next link.
		}
		XCTAssertEqual(CountedAnimations.running, start + 1)
		first(true)
		XCTAssertEqual(seenInCompletion, [start + 1], "still counted while its completion runs")
		XCTAssertEqual(CountedAnimations.running, start + 1, "the next link, counted before this one stopped being")
		next?(false)
		XCTAssertEqual(CountedAnimations.running, start)
	}
}
