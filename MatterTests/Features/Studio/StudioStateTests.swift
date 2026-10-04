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

  func testBrowserModeShowsThePageAt100Percent() {
    let state = StudioState()
    state.preset = .browser
    let frame = state.frameSize(for: CGSize(width: 1300, height: 900))
    XCTAssertEqual(frame.width / frame.height, 16.0 / 9.0, accuracy: 0.01)
    XCTAssertEqual(frame.width, 1300)
    XCTAssertEqual(state.zoom(for: frame), 1)
    XCTAssertEqual(state.cssViewport(for: frame), frame)
    XCTAssertEqual(state.outputSize(for: frame, backingScale: 2).width, 2600)
  }

  func testFixedPresetFillsTheFrameAtItsCSSSize() {
    let state = StudioState()
    state.preset = StudioState.Preset.all.first { $0.id == "1920x1080" }!
    let frame = state.frameSize(for: CGSize(width: 1300, height: 900))
    XCTAssertEqual(state.cssViewport(for: frame), CGSize(width: 1920, height: 1080))
    XCTAssertEqual(state.zoom(for: frame), frame.width / 1920, accuracy: 0.0001)
  }
}
