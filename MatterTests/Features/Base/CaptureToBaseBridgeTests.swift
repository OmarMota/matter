//
//  CaptureToBaseBridgeTests.swift
//  MatterTests
//

import AppKit
import XCTest
@testable import Matter

@MainActor
final class CaptureToBaseBridgeTests: XCTestCase {

  func testEnabledDefaultsOnAndPersists() throws {
    let name = "MatterBridgeTests-\(UUID().uuidString)"
    let d = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { d.removePersistentDomain(forName: name) }

    let bridge = CaptureToBaseBridge(defaults: d)
    XCTAssertTrue(bridge.isEnabled, "auto-import defaults on")

    bridge.isEnabled = false
    XCTAssertFalse(CaptureToBaseBridge(defaults: d).isEnabled)
  }
}
