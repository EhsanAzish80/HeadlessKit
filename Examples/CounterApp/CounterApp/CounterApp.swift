//
//  CounterApp.swift
//  CounterApp
//
//  The app: a model and its view. Launched with `-interface headless`, a Debug build serves the
//  same model over HeadlessKit instead of showing the view.
//

import Observation
import SwiftUI
import HeadlessKitUI

@MainActor
@Observable
final class Counter {
	private(set) var count = 0

	func increment() { count += 1 }
	func reset() { count = 0 }
}

struct CounterView: View {
	let counter: Counter

	var body: some View {
		VStack {
			Text("\(counter.count)").font(.largeTitle)
			HStack {
				Button("Add one", action: counter.increment)
				Button("Reset", action: counter.reset)
			}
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
