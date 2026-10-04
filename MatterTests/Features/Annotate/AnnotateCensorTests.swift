//
//  AnnotateCensorTests.swift
//  MatterTests
//

import AppKit
import SwiftUI
import XCTest
@testable import Matter

final class AnnotateCensorTests: XCTestCase {
  func testDetectsIBANAndItalianTaxCode() {
    let detector = AnnotateSensitiveDataDetector()
    let text = "IBAN IT60 X054 2811 1010 0000 0123 456 · CF RSSMRA85T10A562S"
    let kinds = Set(detector.detect(in: text).map(\.kind))
    XCTAssertTrue(kinds.contains(.iban))
    XCTAssertTrue(kinds.contains(.taxCode))
  }

  func testPlainProseIsLeftAlone() {
    let matches = AnnotateSensitiveDataDetector().detect(in: "Meeting moved to Thursday afternoon")
    XCTAssertTrue(matches.isEmpty)
  }

  @MainActor
  func testCensorCoversRegionsWithBlackBarsInOneUndo() throws {
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 100))
    let state = AnnotateState()
    state.loadImage(NSImage(cgImage: cgImage, size: NSSize(width: 200, height: 100)))

    let inserted = state.applySensitiveRedactionRegions([
      AnnotateSensitiveRedactionRegion(kind: .iban, bounds: CGRect(x: 10, y: 12, width: 120, height: 16), confidence: 0.95),
    ], style: .censor)

    XCTAssertEqual(inserted, 1)
    let bar = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(bar.type, .filledRectangle)
    XCTAssertEqual(bar.properties.fillColor, .black)
    XCTAssertTrue(state.canUndo)
    state.undo()
    XCTAssertTrue(state.annotations.isEmpty)
  }
}
