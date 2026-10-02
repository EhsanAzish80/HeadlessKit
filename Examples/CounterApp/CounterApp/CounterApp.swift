//
//  CounterApp.swift
//  CounterApp
//
//  The app: a model and its views. Launched with `-interface headless`, a Debug build serves the
//  same model over HeadlessKit instead of showing the views; with `-headlessViews live` as well,
//  it keeps the views and serves beside them.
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
	/// How often the settings sheet came up and went away, counted by the sheet's own `.task`
	/// and `.onDisappear`. Nothing else counts them: in a headless launch they stay 0 unless the
	/// views are live (`-headlessViews live`).
	private(set) var settingsShown = 0
	private(set) var settingsHidden = 0
	/// Whether the main view's `.onAppear` ran.
	private(set) var hasAppeared = false

	func increment() { count += step }
	func reset() { count = 0 }
	func setStep(_ value: Int) { step = min(max(value, Self.steps.lowerBound), Self.steps.upperBound) }
	func openSettings() { isShowingSettings = true }
	func closeSettings() { isShowingSettings = false }
	func viewAppeared() { hasAppeared = true }
	func settingsDidShow() { settingsShown += 1 }
	func settingsDidHide() { settingsHidden += 1 }

	/// A deep link: `counter://settings` shows the settings, and `counter://settings?step=3` sets
	/// the step first. Any other URL is ignored.
	func open(_ url: URL) {
		guard url.scheme == "counter", url.host() == "settings" else { return }
		let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
		if let step = items?.first(where: { $0.name == "step" })?.value.flatMap(Int.init) {
			setStep(step)
		}
		openSettings()
	}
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
		.onAppear(perform: counter.viewAppeared)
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
		.task { counter.settingsDidShow() }
		.onDisappear(perform: counter.settingsDidHide)
	}
}

@main
struct CounterApp: App {
	@State private var counter = Counter()

	var body: some Scene {
		WindowGroup {
			// After `.headless`, so the link reaches the model in a headless launch too: `.headless`
			// replaces the view it is applied to, and a modifier inside that view would go with it.
			#if DEBUG
			CounterView(counter: counter)
				.headless { counter }
				.onOpenURL(perform: counter.open)
			#else
			CounterView(counter: counter)
				.onOpenURL(perform: counter.open)
			#endif
		}
	}
}
