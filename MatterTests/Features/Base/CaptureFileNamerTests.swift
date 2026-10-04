//
//  CaptureFileNamerTests.swift
//  MatterTests
//

import XCTest
@testable import Matter

@MainActor
final class CaptureFileNamerTests: XCTestCase {
  func testSlugIsReadableAsciiAndBounded() {
    XCTAssertEqual(CaptureFileNamer.slug("Pricing page — three plans (dark)"), "pricing-page-three-plans-dark")
    XCTAssertEqual(CaptureFileNamer.slug("Città: perché è così?"), "citta-perche-e-cosi")
    XCTAssertLessThanOrEqual(CaptureFileNamer.slug(String(repeating: "word ", count: 40)).count, 60)
    XCTAssertEqual(CaptureFileNamer.slug("—!!"), "")
  }

  func testKeepsTheCaptureTimestamp() {
    XCTAssertEqual(CaptureFileNamer.timestamp(in: "Matter_2026-10-04_21-48-47_819"), "2026-10-04_21-48")
    XCTAssertEqual(CaptureFileNamer.timestamp(in: "Matter_Recording_2026-10-04_22-08-07"), "2026-10-04_22-08")
  }

  func testDestinationNeverOverwrites() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("Matter_2026-10-04_21-48-47_819.png")
    FileManager.default.createFile(atPath: source.path, contents: Data([1]))

    let first = try XCTUnwrap(CaptureFileNamer.destination(for: source, title: "Login screen"))
    XCTAssertEqual(first.lastPathComponent, "login-screen_2026-10-04_21-48.png")
    FileManager.default.createFile(atPath: first.path, contents: Data([2]))
    let second = try XCTUnwrap(CaptureFileNamer.destination(for: source, title: "Login screen"))
    XCTAssertEqual(second.lastPathComponent, "login-screen_2026-10-04_21-48-2.png")
  }
}
