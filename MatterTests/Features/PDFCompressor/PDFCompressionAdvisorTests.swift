//
//  PDFCompressionAdvisorTests.swift
//  MatterTests
//

import XCTest
@testable import Matter

final class PDFCompressionAdvisorTests: XCTestCase {
  private let mb: Int64 = 1_048_576

  func testImageHeavyPDFGetsThreeDistinctIntents() {
    let sizes: [String: Int64] = [
      "lossless": 75 * mb / 10, "high": 39 * mb / 10, "balanced": 14 * mb / 10,
      "strong": 576 * 1024, "extreme": 323 * 1024, "extremeGray": 250 * 1024,
    ]
    let outcome = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 76 * mb / 10, grayscale: false, targetBytes: nil)
    XCTAssertEqual(outcome.cards.map(\.intent), [.print, .screen, .smallest])
    // Lossless saves ~1%: not worth it, so Print falls back to 200 dpi.
    XCTAssertEqual(outcome.cards.map(\.presetID), ["high", "balanced", "extreme"])
    XCTAssertFalse(outcome.nothingToGain)
  }

  func testTextOnlyPDFCollapsesToTheOneOptionThatHelps() {
    // Everything lands within a few percent of each other.
    let sizes: [String: Int64] = [
      "lossless": 700 * 1024, "high": 690 * 1024, "balanced": 680 * 1024,
      "strong": 675 * 1024, "extreme": 670 * 1024, "extremeGray": 660 * 1024,
    ]
    let outcome = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 1000 * 1024, grayscale: false, targetBytes: nil)
    XCTAssertEqual(outcome.cards.map(\.presetID), ["lossless"], "Lossy levels would cost quality for nothing")
  }

  func testAlreadyCompactPDFSaysSo() {
    let sizes: [String: Int64] = ["lossless": 1000, "high": 1010, "balanced": 990, "strong": 995, "extreme": 985, "extremeGray": 980]
    let outcome = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 1000, grayscale: false, targetBytes: nil)
    XCTAssertTrue(outcome.cards.isEmpty)
    XCTAssertTrue(outcome.nothingToGain)
  }

  func testTargetMarksBestFitOrAddsItsOwnCard() {
    let sizes: [String: Int64] = [
      "lossless": 9 * mb, "high": 6 * mb, "balanced": 3 * mb,
      "strong": 2 * mb, "extreme": 1 * mb, "extremeGray": mb / 2,
    ]
    let fitsScreen = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 10 * mb, grayscale: false, targetBytes: 3 * mb)
    XCTAssertEqual(fitsScreen.cards.first { $0.fitsTarget }?.presetID, "balanced")

    let fitsStrong = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 10 * mb, grayscale: false, targetBytes: 2 * mb)
    XCTAssertEqual(fitsStrong.cards.first { $0.fitsTarget }?.presetID, "strong")
    XCTAssertEqual(fitsStrong.cards.map(\.size), fitsStrong.cards.map(\.size).sorted(by: >))

    let unreachable = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 10 * mb, grayscale: false, targetBytes: mb / 4)
    XCTAssertTrue(unreachable.targetUnreachable)
  }

  func testGrayscaleOnlyWhenAllowed() {
    let sizes: [String: Int64] = ["balanced": 3 * mb, "strong": 2 * mb, "extreme": 15 * mb / 10, "extremeGray": mb / 2]
    let color = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 10 * mb, grayscale: false, targetBytes: nil)
    XCTAssertFalse(color.cards.contains { $0.presetID == "extremeGray" })
    let gray = PDFCompressionAdvisor.advise(sizes: sizes, originalSize: 10 * mb, grayscale: true, targetBytes: nil)
    XCTAssertEqual(gray.cards.last?.presetID, "extremeGray")
  }
}
