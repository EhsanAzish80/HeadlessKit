// swift-tools-version: 6.1

import PackageDescription

// A minimal adopter for the Release-footprint check (scripts/check-example-footprint.sh). It links
// all three products, as an app does, and uses them only under `#if DEBUG`.
let package = Package(
	name: "FootprintApp",
	platforms: [
		.macOS(.v14)
	],
	dependencies: [
		.package(name: "HeadlessKit", path: "../..")
	],
	targets: [
		.executableTarget(
			name: "FootprintApp",
			dependencies: [
				.product(name: "HeadlessKit", package: "HeadlessKit"),
				.product(name: "HeadlessKitTransport", package: "HeadlessKit"),
				.product(name: "HeadlessScenario", package: "HeadlessKit")
			]
		)
	]
)
