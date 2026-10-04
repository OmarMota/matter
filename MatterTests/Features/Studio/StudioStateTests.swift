//
//  StudioStateTests.swift
//  MatterTests
//

import XCTest
@testable import Matter

@MainActor
final class StudioStateTests: XCTestCase {
  func testAddressesBecomeTheRightURLs() {
    XCTAssertEqual(StudioState.url(from: "localhost:3000")?.absoluteString, "http://localhost:3000")
    XCTAssertEqual(StudioState.url(from: "127.0.0.1:5173/docs")?.absoluteString, "http://127.0.0.1:5173/docs")
    XCTAssertEqual(StudioState.url(from: "192.168.1.20:8080")?.absoluteString, "http://192.168.1.20:8080")
    XCTAssertEqual(StudioState.url(from: "my-app.test")?.absoluteString, "http://my-app.test")
    XCTAssertEqual(StudioState.url(from: "linear.app")?.absoluteString, "https://linear.app")
    XCTAssertEqual(StudioState.url(from: "https://example.com/a")?.absoluteString, "https://example.com/a")
    XCTAssertTrue(StudioState.url(from: "pricing page ideas")?.host?.contains("duckduckgo") == true)
    XCTAssertNil(StudioState.url(from: "   "))
  }

  func testZoomKeepsOneCSSPixelPerVideoPixelWhenItFits() {
    let state = StudioState()
    state.preset = StudioState.Preset.all[0]  // 1920×1080
    let roomy = state.zoom(for: CGSize(width: 1400, height: 900), backingScale: 2)
    XCTAssertEqual(roomy, 0.5, accuracy: 0.0001)
    XCTAssertEqual(state.outputSize(zoom: roomy, backingScale: 2), CGSize(width: 1920, height: 1080))

    let tight = state.zoom(for: CGSize(width: 800, height: 900), backingScale: 2)
    XCTAssertLessThan(tight, 0.5)
    XCTAssertEqual(state.outputSize(zoom: tight, backingScale: 2).width, 1600, accuracy: 1)
  }
}
