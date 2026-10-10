//
//  ImageTextLinesTests.swift
//  MatterTests
//
//  The lines the detail view lays over a picture: read in order, measured
//  from the top left, and found where the text really is.
//

import AppKit
import XCTest
@testable import Matter

final class ImageTextLinesTests: XCTestCase {
  func testLinesReadTopToBottomThenLeftToRightFromTheTopLeft() {
    // Vision boxes: origin bottom left.
    let lines = ImageTextLines.lines(from: [
      ("footer", CGRect(x: 0.1, y: 0.05, width: 0.3, height: 0.05)),
      ("right", CGRect(x: 0.6, y: 0.805, width: 0.2, height: 0.05)),
      ("title", CGRect(x: 0.1, y: 0.8, width: 0.4, height: 0.06)),
      ("  ", CGRect(x: 0.1, y: 0.5, width: 0.1, height: 0.05)),
    ])
    XCTAssertEqual(lines.map(\.text), ["title", "right", "footer"])
    XCTAssertEqual(lines[0].y, 0.14, accuracy: 0.0001)
    XCTAssertEqual(lines[2].y, 0.9, accuracy: 0.0001)
  }

  func testAnAreaIsClippedToTheImageAndItsBoxesComeBackInImageTerms() {
    // Top-left quarter, drawn past the edge.
    let region = ImageTextLines.visionRegion(CGRect(x: -0.2, y: 0, width: 0.7, height: 0.5))
    assertEqual(region, CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5))
    XCTAssertEqual(ImageTextLines.visionRegion(CGRect(x: 2, y: 2, width: 1, height: 1)), .zero)
    // A box filling the right half of that region.
    let box = ImageTextLines.inImage(CGRect(x: 0.5, y: 0, width: 0.5, height: 1), of: region)
    assertEqual(box, CGRect(x: 0.25, y: 0.5, width: 0.25, height: 0.5))
  }

  private func assertEqual(_ a: CGRect, _ b: CGRect, line: UInt = #line) {
    for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
      XCTAssertEqual(x, y, accuracy: 0.000001, line: line)
    }
  }

  func testAnAreaReadsOnlyWhatIsInside() throws {
    let image = try OCRTestImageRenderer.renderImage(textChunks: ["Left words", "Right words"], horizontalGap: 300)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ImageTextLines-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)

    XCTAssertEqual(try ImageTextLines.recognize(in: url).map(\.text), ["Left words", "Right words"])
    let right = try ImageTextLines.recognize(in: url, area: CGRect(x: 0.55, y: 0, width: 0.45, height: 1))
    XCTAssertEqual(right.map(\.text), ["Right words"])
    XCTAssertGreaterThan(try XCTUnwrap(right.first).x, 0.55, "placed on the whole image, not on the area")
    XCTAssertTrue(try ImageTextLines.recognize(in: url, area: CGRect(x: 0.4, y: 0, width: 0.1, height: 1)).isEmpty)
  }

  func testFindsTheTextAndWhereItIs() throws {
    // 40 pt of white around one line of 48 pt text.
    let image = try OCRTestImageRenderer.renderImage(text: "Copy this sentence")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ImageTextLines-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)

    let lines = try ImageTextLines.recognize(in: url)
    XCTAssertEqual(lines.map(\.text), ["Copy this sentence"])
    let line = try XCTUnwrap(lines.first)
    // The same margin on both sides, whatever the screen's scale made of the 40 pt.
    XCTAssertEqual(line.x, 1 - (line.x + line.width), accuracy: 0.02)
    XCTAssertGreaterThan(line.x, 0.03)
    XCTAssertLessThan(line.x, 0.15)
    XCTAssertGreaterThan(line.y, 0.15)
    XCTAssertLessThan(line.y + line.height, 0.85)
  }
}
