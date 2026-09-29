// swift-tools-version: 6.0

import PackageDescription

// Drive an app through screens and actions without its UI. App-agnostic and dependency-free on
// purpose: an adopter takes these three products without anything else.
let package = Package(
	name: "HeadlessKit",
	platforms: [
		.iOS(.v17),
		.macOS(.v14)
	],
	products: [
		.library(name: "HeadlessKit", targets: ["HeadlessKit"]),
		.library(name: "HeadlessKitTransport", targets: ["HeadlessKitTransport"]),
		.library(name: "HeadlessScenario", targets: ["HeadlessScenario"])
	],
	targets: [
		.target(name: "HeadlessKit"),
		.target(name: "HeadlessKitTransport", dependencies: ["HeadlessKit"]),
		.target(name: "HeadlessScenario", dependencies: ["HeadlessKit"]),
		.testTarget(
			name: "HeadlessKitTests",
			dependencies: ["HeadlessKit", "HeadlessKitTransport", "HeadlessScenario"]
		)
	]
)
