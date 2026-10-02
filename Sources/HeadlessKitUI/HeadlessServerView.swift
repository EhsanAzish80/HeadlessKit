//
//  HeadlessServerView.swift
//  HeadlessKitUI
//

// Compiled only into Debug builds and host tools; see "Release footprint" in README.md.
#if DEBUG || HeadlessHost

#if canImport(SwiftUI) && canImport(Network)
import Foundation
import HeadlessKit
import HeadlessKitTransport
import SwiftUI
#if canImport(UIKit)
import HeadlessKitUIKit
#endif

/// Where a headless process is: shown by ``HeadlessServerView`` and handed to its `onStatus`.
/// Declared beside the server, and named here so `import HeadlessKitUI` alone reaches it.
public typealias HeadlessStatus = HeadlessKitTransport.HeadlessStatus

/// A headless process in place of an app's views: one status line, and a `HeadlessServer`
/// serving the application `application` makes.
///
/// ```swift
/// WindowGroup {
///     #if DEBUG
///     ContentView(model: model).headless { CounterHeadless(model: model) }
///     #else
///     ContentView(model: model)
///     #endif
/// }
/// ```
///
/// The server belongs to the process, not to the view: it starts the first time any
/// `HeadlessServerView` appears and runs until the process ends. A second window, or the view made
/// again, shows the same status and starts nothing; the first view's arguments are the ones used.
/// `application` runs at most once, on the main actor, when the server starts. A refusal or a
/// failure is final for the process.
public struct HeadlessServerView: View {

	private let controller: HeadlessController
	let configuration: HeadlessController.Configuration

	/// - Parameters:
	///   - appMoves: the session's rule for the app's own moves, by default the launch's
	///     `-headlessAppMoves`.
	///   - endpointFile: where the server publishes its endpoint for the client that launched it.
	///   - onStatus: called with every status change, for an app's own logging.
	///   - application: makes the application to serve; throw a ``HeadlessRefusal`` to refuse.
	public init(
		appMoves: AppMoves = HeadlessLaunch.current.appMoves,
		endpointFile: URL = HeadlessEndpoint.defaultFile,
		onStatus: @escaping @MainActor (HeadlessStatus) -> Void = { _ in },
		application: @escaping @MainActor () throws -> any HeadlessApplication
	) {
		self.init(
			controller: .shared,
			configuration: .init(appMoves: appMoves, endpointFile: endpointFile, onStatus: onStatus, application: application)
		)
	}

	/// The same, for a session that awaits `settle` after each action's handler, before it reads the
	/// landing and the screen (`HeadlessSession.settle`): `{ await HeadlessWait.mainQueueDrained() }`
	/// for an app whose effects are dispatched to the main queue. It does not wait for a `Task` a
	/// handler started; see ``HeadlessWait/untilChanged(timeout:pollInterval:_:after:until:)``.
	public init(
		appMoves: AppMoves = HeadlessLaunch.current.appMoves,
		endpointFile: URL = HeadlessEndpoint.defaultFile,
		onStatus: @escaping @MainActor (HeadlessStatus) -> Void = { _ in },
		settle: @escaping @MainActor () async throws -> Void,
		application: @escaping @MainActor () throws -> any HeadlessApplication
	) {
		self.init(
			controller: .shared,
			configuration: .init(appMoves: appMoves, endpointFile: endpointFile, onStatus: onStatus, settle: settle, application: application)
		)
	}

	init(controller: HeadlessController, configuration: HeadlessController.Configuration) {
		self.controller = controller
		self.configuration = configuration
	}

	public var body: some View {
		// Not localized: a developer-only line in a Debug-only build.
		Text(verbatim: controller.status.description)
			.font(.system(.footnote, design: .monospaced))
			.padding()
			.task { await controller.start(configuration) }
	}
}

extension View {

	/// This view, or, when `requested`, a ``HeadlessServerView`` in its place.
	///
	/// For an app with one `App`: put it on the window's root view, inside `#if DEBUG`, since the
	/// kit compiles to nothing in Release.
	@ViewBuilder
	public func headless(
		when requested: Bool = HeadlessLaunch.isRequested,
		endpointFile: URL = HeadlessEndpoint.defaultFile,
		onStatus: @escaping @MainActor (HeadlessStatus) -> Void = { _ in },
		application: @escaping @MainActor () throws -> any HeadlessApplication
	) -> some View {
		if requested {
			switch HeadlessLaunch.current.views {
			case .replaced:
				HeadlessServerView(endpointFile: endpointFile, onStatus: onStatus, application: application)
			case .live:
				headlessBeside(HeadlessServerView(endpointFile: endpointFile, onStatus: onStatus, settle: Self.liveSettle, application: application))
			}
		} else {
			self
		}
	}

	/// ``headless(when:endpointFile:onStatus:application:)`` for a session that awaits `settle` after
	/// each action's handler, as ``HeadlessServerView/init(appMoves:endpointFile:onStatus:settle:application:)``.
	@ViewBuilder
	public func headless(
		when requested: Bool = HeadlessLaunch.isRequested,
		endpointFile: URL = HeadlessEndpoint.defaultFile,
		onStatus: @escaping @MainActor (HeadlessStatus) -> Void = { _ in },
		settle: @escaping @MainActor () async throws -> Void,
		application: @escaping @MainActor () throws -> any HeadlessApplication
	) -> some View {
		if requested {
			let server = HeadlessServerView(endpointFile: endpointFile, onStatus: onStatus, settle: settle, application: application)
			switch HeadlessLaunch.current.views {
			case .replaced: server
			case .live: headlessBeside(server)
			}
		} else {
			self
		}
	}

	/// The default `settle` of `-headlessViews live`. A drained main queue is enough for a push or a
	/// presentation, whose `.onAppear` and `.task` run in the same update. A pop or a dismissal runs
	/// `.onDisappear` when its transition ends, about half a second later, so on iOS the default
	/// waits until no view controller is in transition (the spike measured both).
	@MainActor private static func liveSettle() async throws {
		#if canImport(UIKit)
		try await HeadlessUIKit.settle()
		#else
		await HeadlessWait.mainQueueDrained()
		#endif
	}

	/// `-headlessViews live`: this view, mounted, with the server view behind it and hidden. A hidden
	/// view takes no space and draws nothing, and its `.task` still runs.
	private func headlessBeside(_ server: HeadlessServerView) -> some View {
		background { server.hidden().accessibilityHidden(true) }
	}
}

#endif

#endif
