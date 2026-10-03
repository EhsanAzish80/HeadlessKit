//
//  CountedViewCallSites.swift
//  UIKitCounterApp
//
//  Never called: it only has to compile. Every call site here is built against HeadlessUIView in
//  Debug (check-example.sh) and against UIView in Release (check-example-footprint.sh), so a form
//  that compiles against one name and not the other fails one of those builds.
//

import UIKit

@MainActor
final class CountedViewCallSites {
	let view = UIView()

	/// Forms that compile against `UIView` on every SDK: defaults, trailing closures, `nil`.
	func everySDK(escaping forwarded: @escaping () -> Void, optional: (() -> Void)?) {
		CountedView.animate(withDuration: 0.1, animations: { self.view.alpha = 0 })
		CountedView.animate(withDuration: 0.1) { self.view.alpha = 0 }
		CountedView.animate(withDuration: 0.1, animations: { self.view.alpha = 0 }) { finished in _ = finished }
		CountedView.animate(withDuration: 0.1, animations: { self.view.alpha = 0 }, completion: nil)
		CountedView.animate(withDuration: 0.1, delay: 0, animations: { self.view.alpha = 0 })
		CountedView.animate(withDuration: 0.1, delay: 0.1, options: [.curveEaseIn]) { self.view.alpha = 0 } completion: { _ in }
		CountedView.animate(withDuration: 0.1, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, animations: { self.view.alpha = 0 })
		CountedView.animate(withDuration: 0.1, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: []) { self.view.alpha = 0 }
		CountedView.transition(with: view, duration: 0.1, animations: { self.view.alpha = 0 })
		CountedView.transition(with: view, duration: 0.1, options: [.transitionCrossDissolve], animations: nil)
		CountedView.transition(with: view, duration: 0.1, animations: optional) { _ in }
		CountedView.animate(withDuration: 0.1, animations: forwarded)
	}

	// The SDKs whose UIView takes the animations block non-escaping (iOS 27.2 on, UIKit 9127.1):
	// implicit `self`, and a forwarded non-escaping closure.
	#if canImport(UIKit, _version: 9127.1)
	func nonEscapingSDK(forwarded: () -> Void) {
		CountedView.animate(withDuration: 0.1) { view.alpha = 0 }
		CountedView.animate(withDuration: 0.1, animations: forwarded)
		CountedView.animate(withDuration: 0.1, animations: forwarded, completion: nil)
		CountedView.animate(withDuration: 0.1, delay: 0, options: [], animations: forwarded)
		CountedView.animate(withDuration: 0.1, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, animations: forwarded)
		CountedView.transition(with: view, duration: 0.1, animations: forwarded)
		CountedView.transition(with: view, duration: 0.1) { view.alpha = 0 }
	}
	#endif
}
