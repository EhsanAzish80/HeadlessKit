//
//  HeadlessUIView.swift
//  HeadlessKitUIKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

#if canImport(UIKit)
import HeadlessKit
import UIKit

/// `UIView`'s animation class methods, counted: ``HeadlessUIKit/settle(in:timeout:)`` waits until
/// every animation started here has run its completion, so a response never describes the app
/// halfway through one, or between two links of a chain.
///
/// Each method has the labels and defaults of the `UIView` method of the same name and calls it,
/// with the same arguments, and a completion that runs the app's completion and then counts the
/// animation as finished. A chained animation, started in a completion, is counted before the one
/// before it stops being. Only the completion is wrapped; the animations block is handed through.
///
/// `animations` is non-escaping, as `UIView` takes it from the iOS 27.2 SDK on (`NS_NOESCAPE`):
/// there a call site compiles the same against both names, a forwarded non-escaping closure and
/// implicit `self` included. Earlier SDKs declare it escaping on `UIView`, so there this type
/// accepts more than `UIView` does, and a call site that relies on that (implicit `self`, a
/// forwarded non-escaping closure) compiles in Debug and fails in Release. The block reaches
/// `UIView` through `withoutActuallyEscaping`: UIKit runs it during the call, which the newer
/// SDK's `NS_NOESCAPE` states. `transition(with:…)` also has an overload with an optional block,
/// as `UIView`'s, for `nil` or an optional value.
///
/// The kit is not in a Release build, so the app reaches this type through a type alias of its
/// own, declared once, which is `UIView` itself in Release:
///
/// ```swift
/// // CountedView.swift
/// import UIKit
/// #if DEBUG
/// import HeadlessKitUIKit
/// typealias CountedView = HeadlessUIView
/// #else
/// typealias CountedView = UIView
/// #endif
/// ```
///
/// Its call sites then read `CountedView.animate(withDuration: 0.2) { … }` and need no `#if`: in
/// Release each is the plain `UIView.animate` call, and nothing of the kit is built.
///
/// What it does not count: an animation started with `UIView.animate` directly, a property
/// animator, a layer animation, and `UIView` methods this type does not have (keyframes, the
/// `springDuration:` spring, `transition(from:to:duration:options:completion:)`).
///
/// The count has no other way down than the completion: if UIKit never calls one, the count stays
/// raised for the rest of the process, and every settle after it waits its whole timeout and fails.
@MainActor
public enum HeadlessUIView {

	/// `UIView.animate(withDuration:animations:)`, counted.
	public static func animate(withDuration duration: TimeInterval, animations: () -> Void) {
		withoutActuallyEscaping(animations) { animations in
			UIView.animate(withDuration: duration, animations: animations, completion: CountedAnimations.begin(nil))
		}
	}

	/// `UIView.animate(withDuration:animations:completion:)`, counted.
	public static func animate(withDuration duration: TimeInterval, animations: () -> Void, completion: ((Bool) -> Void)? = nil) {
		withoutActuallyEscaping(animations) { animations in
			UIView.animate(withDuration: duration, animations: animations, completion: CountedAnimations.begin(completion))
		}
	}

	/// `UIView.animate(withDuration:delay:options:animations:completion:)`, counted.
	public static func animate(
		withDuration duration: TimeInterval,
		delay: TimeInterval,
		options: UIView.AnimationOptions = [],
		animations: () -> Void,
		completion: ((Bool) -> Void)? = nil
	) {
		withoutActuallyEscaping(animations) { animations in
			UIView.animate(withDuration: duration, delay: delay, options: options, animations: animations, completion: CountedAnimations.begin(completion))
		}
	}

	/// `UIView.animate(withDuration:delay:usingSpringWithDamping:initialSpringVelocity:options:animations:completion:)`,
	/// counted.
	public static func animate(
		withDuration duration: TimeInterval,
		delay: TimeInterval,
		usingSpringWithDamping dampingRatio: CGFloat,
		initialSpringVelocity velocity: CGFloat,
		options: UIView.AnimationOptions = [],
		animations: () -> Void,
		completion: ((Bool) -> Void)? = nil
	) {
		withoutActuallyEscaping(animations) { animations in
			UIView.animate(
				withDuration: duration, delay: delay, usingSpringWithDamping: dampingRatio, initialSpringVelocity: velocity,
				options: options, animations: animations, completion: CountedAnimations.begin(completion)
			)
		}
	}

	/// `UIView.transition(with:duration:options:animations:completion:)`, counted, for a block.
	public static func transition(
		with view: UIView,
		duration: TimeInterval,
		options: UIView.AnimationOptions = [],
		animations: () -> Void,
		completion: ((Bool) -> Void)? = nil
	) {
		withoutActuallyEscaping(animations) { animations in
			UIView.transition(with: view, duration: duration, options: options, animations: animations, completion: CountedAnimations.begin(completion))
		}
	}

	/// `UIView.transition(with:duration:options:animations:completion:)`, counted, for `nil` or an
	/// optional block.
	public static func transition(
		with view: UIView,
		duration: TimeInterval,
		options: UIView.AnimationOptions = [],
		animations: (() -> Void)?,
		completion: ((Bool) -> Void)? = nil
	) {
		UIView.transition(with: view, duration: duration, options: options, animations: animations, completion: CountedAnimations.begin(completion))
	}
}

#endif

#endif
