//
//  HeadlessStatusNamingTests.swift
//  HeadlessKitTests
//
//  Compile-only: `HeadlessStatus` is declared in HeadlessKitTransport and named again, as a
//  typealias, by HeadlessKitUI and HeadlessKitUIKit. A file that imports them together must still
//  name it unqualified, with no ambiguity.
//

#if canImport(SwiftUI) && canImport(Network)
import HeadlessKit
import HeadlessKitTransport
import HeadlessKitUI
import HeadlessKitUIKit
import XCTest

final class HeadlessStatusNamingTests: XCTestCase {

	func testTheNameIsOneTypeThroughEveryModule() {
		let status: HeadlessStatus = .listening(HeadlessEndpoint(port: 1, token: "t"))
		let transport: HeadlessKitTransport.HeadlessStatus = status
		let ui: HeadlessKitUI.HeadlessStatus = transport
		XCTAssertEqual(ui, status)
		XCTAssertEqual(status.description, "Headless: listening on \(HeadlessEndpoint(port: 1, token: "t").host):1")
	}
}
#endif
