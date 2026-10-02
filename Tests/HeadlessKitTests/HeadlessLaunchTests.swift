//
//  HeadlessLaunchTests.swift
//  HeadlessKitTests
//

import HeadlessKit
import XCTest

final class HeadlessLaunchTests: XCTestCase {

	private func launch(_ arguments: [String], environment: [String: String] = [:]) throws(HeadlessRefusal) -> HeadlessLaunch {
		try HeadlessLaunch(arguments: ["/path/App"] + arguments, environment: environment)
	}

	private func assertRefused(_ arguments: [String], environment: [String: String] = [:], file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertThrowsError(try launch(arguments, environment: environment), file: file, line: line)
	}

	func testNoInterfaceOrUIIsTheApp() throws {
		XCTAssertEqual(try launch([]), HeadlessLaunch(isRequested: false))
		XCTAssertEqual(try launch(["-interface", "ui"]), HeadlessLaunch(isRequested: false))
	}

	func testHeadlessIsRequestedWithTheOneHopRuleByDefault() throws {
		XCTAssertEqual(try launch(["-interface", "headless"]), HeadlessLaunch(isRequested: true, appMoves: .oneHop))
	}

	func testTheLastInterfaceWinsAndOnlyItIsChecked() throws {
		XCTAssertEqual(try launch(["-interface", "headless", "-interface", "ui"]).isRequested, false)
		XCTAssertEqual(try launch(["-interface", "ui", "-interface", "headless"]).isRequested, true)
		XCTAssertEqual(try launch(["-interface", "cli", "-interface", "ui"]).isRequested, false)
		XCTAssertEqual(try launch(["-interface", "-interface", "headless"]).isRequested, true)
	}

	func testAMalformedFinalInterfaceIsRefused() {
		assertRefused(["-interface"])
		assertRefused(["-interface", "-headlessAppMoves", "off"])
		assertRefused(["-interface", "Headless"])
		assertRefused(["-interface", "cli"])
		assertRefused(["-interface", "ui", "-interface", "cli"])
	}

	func testHeadlessInATestHostIsRefused_butTheUIIsNot() throws {
		assertRefused(["-interface", "headless"], environment: ["XCTestConfigurationFilePath": "/tmp/x"])
		XCTAssertEqual(try launch(["-interface", "ui"], environment: ["XCTestConfigurationFilePath": "/tmp/x"]).isRequested, false)
	}

	func testReadsTheAppMovesSwitchInHeadlessMode() throws {
		XCTAssertEqual(try launch(["-interface", "headless", "-headlessAppMoves", "off"]).appMoves, .off)
		XCTAssertEqual(try launch(["-headlessAppMoves", "off", "-interface", "headless"]).appMoves, .off)
		XCTAssertEqual(try launch(["-interface", "headless", "-headlessAppMoves", "oneHop"]).appMoves, .oneHop)
		assertRefused(["-interface", "headless", "-headlessAppMoves", "sometimes"])
		assertRefused(["-interface", "headless", "-headlessAppMoves"])
	}

	func testAUILaunchNeverReadsTheAppMovesSwitch() throws {
		XCTAssertEqual(try launch(["-headlessAppMoves", "sometimes"]), HeadlessLaunch(isRequested: false))
		XCTAssertEqual(try launch(["-interface", "ui", "-headlessAppMoves"]), HeadlessLaunch(isRequested: false))
	}

	func testArgumentsReadBackAsTheSameLaunch() throws {
		for expected in [HeadlessLaunch(isRequested: true, appMoves: .oneHop), HeadlessLaunch(isRequested: true, appMoves: .off), HeadlessLaunch(isRequested: false)] {
			XCTAssertEqual(try launch(expected.arguments), expected)
		}
		XCTAssertEqual(HeadlessLaunch(isRequested: true).arguments, ["-interface", "headless"], "the default rule needs no argument")
		XCTAssertEqual(HeadlessLaunch(isRequested: true, appMoves: .off).arguments, ["-interface", "headless", "-headlessAppMoves", "off"])
	}

	// MARK: - -headlessViews

	func testTheViewsAreReplacedUnlessTheLaunchAsksForLiveOnes() throws {
		XCTAssertEqual(try launch(["-interface", "headless"]).views, .replaced, "absent: the default stays view-free")
		XCTAssertEqual(try launch(["-interface", "headless", "-headlessViews", "replaced"]).views, .replaced)
		let live = try launch(["-interface", "headless", "-headlessViews", "live"])
		XCTAssertEqual(live.views, .live)
		XCTAssertTrue(live.isRequested)
		XCTAssertEqual(live.appMoves, .oneHop, "the views mode leaves the transition rule alone")
		XCTAssertEqual(try launch(["-headlessViews", "live", "-interface", "headless", "-headlessAppMoves", "off"]), HeadlessLaunch(isRequested: true, appMoves: .off, views: .live), "in any order")
		XCTAssertEqual(HeadlessLaunch(isRequested: true).views, .replaced, "the 1.0.0 initializer is view-free")
	}

	func testTheLastViewsModeWins() throws {
		XCTAssertEqual(try launch(["-interface", "headless", "-headlessViews", "live", "-headlessViews", "replaced"]).views, .replaced)
		XCTAssertEqual(try launch(["-interface", "headless", "-headlessViews", "replaced", "-headlessViews", "live"]).views, .live)
	}

	/// An unknown mode is never taken for one of the two: a run that meant live views and got the
	/// status line would pass or fail for the wrong reason.
	func testAMalformedViewsModeIsRefused() {
		assertRefused(["-interface", "headless", "-headlessViews", "sometimes"])
		assertRefused(["-interface", "headless", "-headlessViews", "Live"])
		assertRefused(["-interface", "headless", "-headlessViews"])
		assertRefused(["-interface", "headless", "-headlessViews", "-headlessAppMoves", "off"])
		assertRefused(["-interface", "headless", "-headlessViews", "live", "-headlessViews", "sometimes"])
		XCTAssertThrowsError(try launch(["-interface", "headless", "-headlessViews", "sometimes"])) { error in
			XCTAssertEqual((error as? HeadlessRefusal)?.message, "-headlessViews needs replaced or live, got sometimes")
		}
	}

	func testAUILaunchNeverReadsTheViewsMode() throws {
		XCTAssertEqual(try launch(["-headlessViews", "sometimes"]), HeadlessLaunch(isRequested: false))
		XCTAssertEqual(try launch(["-interface", "ui", "-headlessViews", "live"]), HeadlessLaunch(isRequested: false))
	}

	func testALiveLaunchReadsBackAsTheSameLaunch() throws {
		let live = HeadlessLaunch(isRequested: true, views: .live)
		XCTAssertEqual(live.arguments, ["-interface", "headless", "-headlessViews", "live"])
		XCTAssertEqual(try launch(live.arguments), live)
		let audit = HeadlessLaunch(isRequested: true, appMoves: .off, views: .live)
		XCTAssertEqual(audit.arguments, ["-interface", "headless", "-headlessAppMoves", "off", "-headlessViews", "live"])
		XCTAssertEqual(try launch(audit.arguments), audit)
		XCTAssertEqual(HeadlessLaunch(isRequested: true, views: .replaced).arguments, ["-interface", "headless"], "the default mode needs no argument")
		XCTAssertEqual(HeadlessLaunch(isRequested: false, views: .live).arguments, [], "a UI launch needs none")
	}
}
