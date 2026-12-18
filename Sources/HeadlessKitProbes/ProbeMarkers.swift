//
//  ProbeMarkers.swift
//  HeadlessKitProbes
//
//  The view modifiers an app writes inline, with no #if DEBUG at the call site. The one source
//  file of the kit that is not wholly gated, held to a fixed shape by SourceGateTests: every
//  declaration is an @_alwaysEmitIntoClient View method, so the module defines no symbol of its
//  own, and in a Release build each body is `self`: nothing of the kit is compiled into the app.
//  What the modifiers do is in HeadlessProbes.swift, which is gated like every other file.
//

import SwiftUI
#if DEBUG || HeadlessHost
import HeadlessKit
#endif

extension View {

	/// Names the screen this view shows. The most recently appeared `headlessRoute` still on
	/// screen is the current route.
	@_alwaysEmitIntoClient
	public func headlessRoute(_ route: String) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessRouteProbe(route: route))
		#else
		self
		#endif
	}

	/// A value in the current screen's state, read only.
	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ value: String) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessValueProbe(key: key, value: .string(value)))
		#else
		self
		#endif
	}

	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ value: Int) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessValueProbe(key: key, value: .number(Double(value))))
		#else
		self
		#endif
	}

	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ value: Double) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessValueProbe(key: key, value: .number(value)))
		#else
		self
		#endif
	}

	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ value: Bool) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessValueProbe(key: key, value: .bool(value)))
		#else
		self
		#endif
	}

	/// Any `Encodable` value in the current screen's state, read only, as plain JSON.
	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, encoding value: some Encodable) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessValueProbe(key: key, encoding: value))
		#else
		self
		#endif
	}

	/// A value in the current screen's state that a client can also set, with `set-<key>`.
	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ binding: Binding<String>) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessBindingProbe(key: key, binding: binding))
		#else
		self
		#endif
	}

	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ binding: Binding<Int>) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessBindingProbe(key: key, binding: binding))
		#else
		self
		#endif
	}

	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ binding: Binding<Double>) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessBindingProbe(key: key, binding: binding))
		#else
		self
		#endif
	}

	@_alwaysEmitIntoClient
	public func headlessState(_ key: String, _ binding: Binding<Bool>) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessBindingProbe(key: key, binding: binding))
		#else
		self
		#endif
	}

	/// An action the current screen offers while this view is on screen. An empty `leadsTo`
	/// declares that it stays; otherwise each name is a route it may land on.
	@_alwaysEmitIntoClient
	public func headlessAction(
		_ name: String,
		summary: String,
		leadsTo: [String] = [],
		perform: @escaping @MainActor () async throws -> Void
	) -> some View {
		#if DEBUG || HeadlessHost
		modifier(HeadlessActionProbe(name: name, summary: summary, leadsTo: leadsTo, perform: perform))
		#else
		self
		#endif
	}
}
