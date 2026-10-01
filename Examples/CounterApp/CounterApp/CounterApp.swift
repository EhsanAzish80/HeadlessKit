//
//  CounterApp.swift
//  CounterApp
//
//  The app: a model and its views. Launched with `-interface headless`, a Debug build serves the
//  same model over HeadlessKit instead of showing the views.
//

import Observation
import SwiftUI
import HeadlessKitUI

@MainActor
@Observable
final class Counter {
	/// The steps the settings allow.
	static let steps = 1...10

	private(set) var count = 0
	/// How much `increment` adds.
	private(set) var step = 1
	/// Whether the settings sheet is up. Navigation lives here, not in a view's `@State`, so the
	/// headless adapter reads the same fact the view shows.
	var isShowingSettings = false

	func increment() { count += step }
	func reset() { count = 0 }
	func setStep(_ value: Int) { step = min(max(value, Self.steps.lowerBound), Self.steps.upperBound) }
	func openSettings() { isShowingSettings = true }
	func closeSettings() { isShowingSettings = false }
}

struct CounterView: View {
	@Bindable var counter: Counter

	var body: some View {
		VStack {
			Text("\(counter.count)").font(.largeTitle)
			HStack {
				Button("Add \(counter.step)", action: counter.increment)
				Button("Reset", action: counter.reset)
			}
			Button("Settings", action: counter.openSettings)
		}
		.padding()
		.sheet(isPresented: $counter.isShowingSettings) {
			SettingsView(counter: counter)
		}
	}
}

struct SettingsView: View {
	let counter: Counter

	var body: some View {
		VStack {
			Stepper(
				"Add \(counter.step) each time",
				value: Binding(get: { counter.step }, set: { counter.setStep($0) }),
				in: Counter.steps
			)
			Button("Done", action: counter.closeSettings)
		}
		.padding()
	}
}

@main
struct CounterApp: App {
	@State private var counter = Counter()

	var body: some Scene {
		WindowGroup {
			#if DEBUG
			CounterView(counter: counter)
				.headless { counter }
			#else
			CounterView(counter: counter)
			#endif
		}
	}
}
