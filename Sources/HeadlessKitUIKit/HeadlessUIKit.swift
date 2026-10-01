//
//  HeadlessUIKit.swift
//  HeadlessKitUIKit
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

#if canImport(UIKit) && canImport(Network)
import Foundation
import HeadlessKit
import HeadlessKitTransport
import UIKit

/// Where a headless process is, as ``HeadlessUIKit/serve(when:appMoves:endpointFile:onStatus:application:)``
/// hands it to `onStatus`. Named here so `import HeadlessKitUIKit` alone reaches it.
public typealias HeadlessStatus = HeadlessKitTransport.HeadlessStatus

/// The in-app wiring for a UIKit app: the process's one server, and a wait for UIKit to settle.
///
/// ```swift
/// func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
///     // … make the window and its root view controller …
///     #if DEBUG
///     HeadlessUIKit.serve { CounterHeadless(window: window) }
///     #endif
/// }
/// ```
///
/// The app keeps its own views: a headless launch shows them, and the adapter drives the live
/// controllers through what their controls call.
@MainActor
public enum HeadlessUIKit {

	/// Serves the application `application` makes, when `requested`; otherwise does nothing.
	///
	/// The server belongs to the process: the first call starts it and it runs until the process
	/// ends. A later call, from a second scene, starts nothing; the first call's arguments are the
	/// ones used. `application` runs at most once, on the main actor, when the server starts. A
	/// refusal or a failure is final for the process.
	///
	/// The session awaits ``settle(in:timeout:)`` after each action's handler, so a response
	/// describes the app once UIKit has finished what the handler started.
	///
	/// - Parameters:
	///   - requested: whether to serve, by default whether the launch asked for headless mode.
	///   - appMoves: the session's rule for the app's own moves; `nil` is the launch's
	///     `-headlessAppMoves`, read only when `requested`.
	///   - endpointFile: where the server publishes its endpoint for the client that launched it.
	///   - onStatus: called with every status change; by default it prints the status line, which
	///     never contains the endpoint's token.
	///   - application: makes the application to serve; throw a ``HeadlessRefusal`` to refuse.
	public static func serve(
		when requested: Bool = HeadlessLaunch.isRequested,
		appMoves: AppMoves? = nil,
		endpointFile: URL = HeadlessEndpoint.defaultFile,
		onStatus: @escaping @MainActor (HeadlessStatus) -> Void = { print($0) },
		application: @escaping @MainActor () throws -> any HeadlessApplication
	) {
		guard requested else { return }
		let configuration = HeadlessController.Configuration(
			appMoves: appMoves ?? HeadlessLaunch.current.appMoves,
			endpointFile: endpointFile,
			onStatus: onStatus,
			settle: { try await HeadlessUIKit.settle() },
			application: application
		)
		Task { @MainActor in await HeadlessController.shared.start(configuration) }
	}

	/// How often ``settle(in:timeout:)`` samples the controllers while one is in transition.
	private static let pollInterval: Duration = .milliseconds(20)

	/// Waits until UIKit has settled: the work already enqueued on the main queue has run, and no
	/// view controller is in transition.
	///
	/// What it waits for, and nothing else:
	/// - blocks enqueued on the main queue before the call (a target-action that hops through
	///   `DispatchQueue.main.async`), as ``HeadlessWait/mainQueueDrained()`` does;
	/// - view-controller transitions: a push or a pop, a presentation or a dismissal, a controller
	///   moving to or from its parent.
	///
	/// It does not wait for work on a background queue, for a timer, or for an animation that is
	/// not a view-controller transition (`UIView.animate`, a layer animation): a handler that
	/// starts one of those waits for its own named condition with
	/// ``HeadlessWait/until(timeout:pollInterval:_:)``.
	///
	/// Animations may stay enabled. `UIView.setAnimationsEnabled(false)` in a headless launch makes
	/// every transition end sooner, so a run is faster; it is not required.
	///
	/// - Parameters:
	///   - root: the controller whose hierarchy is watched; `nil` is the root view controller of
	///     every window of every connected window scene.
	///   - timeout: an upper bound on the wait, never the thing waited for.
	/// - Throws: a `HeadlessError` with the code `timeout`, naming a controller still in transition.
	public static func settle(in root: UIViewController? = nil, timeout: Duration = .seconds(10)) async throws {
		await HeadlessWait.mainQueueDrained()
		let clock = ContinuousClock()
		let deadline = clock.now.advanced(by: timeout)
		// Idle must hold on two samples a main-queue turn apart: an animated push starts its
		// transition on the next layout pass, so a single sample can read an idle that is about to end.
		var wasIdle = false
		while true {
			guard let busy = controllerInTransition(under: root) else {
				if wasIdle { break }
				wasIdle = true
				await HeadlessWait.mainQueueDrained()
				continue
			}
			wasIdle = false
			guard clock.now < deadline else {
				// The type's name is for the message only.
				throw HeadlessError(.timeout, "UIKit did not settle within \(timeout): \(String(describing: type(of: busy))) is still in transition")
			}
			try await Task.sleep(for: min(pollInterval, deadline - clock.now))
		}
		await HeadlessWait.mainQueueDrained()
	}

	/// One sample: lays the roots out, then the first controller under them that is in transition,
	/// or `nil` when every one is idle.
	private static func controllerInTransition(under root: UIViewController?) -> UIViewController? {
		let roots = root.map { [$0] } ?? UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.flatMap(\.windows)
			.compactMap(\.rootViewController)
		for root in roots where root.isViewLoaded && root.view.window != nil {
			root.view.layoutIfNeeded()
		}
		// A presented controller is reachable from every controller under its presenter.
		var seen = Set<ObjectIdentifier>()
		var pending = roots
		while let controller = pending.popLast() {
			guard seen.insert(ObjectIdentifier(controller)).inserted else { continue }
			if isInTransition(controller) { return controller }
			pending.append(contentsOf: controller.children)
			if let presented = controller.presentedViewController { pending.append(presented) }
		}
		return nil
	}

	private static func isInTransition(_ controller: UIViewController) -> Bool {
		controller.transitionCoordinator != nil
			|| controller.isBeingPresented
			|| controller.isBeingDismissed
			|| controller.isMovingToParent
			|| controller.isMovingFromParent
	}
}

#endif

#endif
