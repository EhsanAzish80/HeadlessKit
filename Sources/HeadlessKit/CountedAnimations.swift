//
//  CountedAnimations.swift
//  HeadlessKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

/// The animations an app started through `HeadlessUIView` (HeadlessKitUIKit) that have not yet run
/// their completion: what `HeadlessUIKit.settle` waits for besides the view controllers. Here, with
/// no UIKit in it, so its rule is tested on every platform.
@MainActor
package enum CountedAnimations {

	/// How many counted animations have started and not yet finished their completion.
	package private(set) static var running = 0

	/// Counts one animation as started, and returns the completion to give UIKit in its place: it
	/// runs `completion`, then counts the animation as finished. The count falls only after the
	/// completion has run, so an animation the completion starts (a chain) is counted before this
	/// one stops being, and the count never reads 0 between the two.
	package static func begin(_ completion: ((Bool) -> Void)?) -> (Bool) -> Void {
		running += 1
		return { finished in
			completion?(finished)
			running -= 1
		}
	}
}

#endif
