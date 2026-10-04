//
//  PDFCompressionEngineTests.swift
//  MatterTests
//

import AppKit
import PDFKit
import XCTest
@testable import Matter

final class PDFCompressionEngineTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  /// A one-page PDF carrying a large noisy photo, so lossy presets have something to shrink.
  private func makeImageHeavyPDF() throws -> URL {
    let url = directory.appendingPathComponent("source.pdf")
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
    let side = 1600
    let image = NSImage(size: NSSize(width: side, height: side))
    image.lockFocus()
    for _ in 0..<4000 {
      NSColor(
        red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1
      ).setFill()
      NSRect(x: .random(in: 0...Double(side)), y: .random(in: 0...Double(side)), width: 24, height: 24).fill()
    }
    image.unlockFocus()
    let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    context.beginPDFPage(nil)
    context.draw(cgImage, in: box.insetBy(dx: 36, dy: 36))
    context.endPDFPage()
    context.closePDF()
    return url
  }

  func testPresetsAreOrderedFromLeastToMostAggressive() {
    let ids = PDFCompressionPreset.all.map(\.id)
    XCTAssertEqual(ids, ["lossless", "high", "balanced", "strong", "extreme", "extremeGray"])
    XCTAssertEqual(PDFCompressionPreset.all.filter(\.isRecommended).map(\.id), ["balanced"])
  }

  func testGhostscriptArgumentsPlaceOutputBeforePostScriptAndInputLast() throws {
    let preset = try XCTUnwrap(PDFCompressionPreset.all.first { $0.id == "balanced" })
    let args = PDFCompressionEngine.ghostscriptArguments(
      preset, source: URL(fileURLWithPath: "/in.pdf"), output: URL(fileURLWithPath: "/out.pdf"))
    let output = try XCTUnwrap(args.firstIndex(of: "-sOutputFile=/out.pdf"))
    let postScript = try XCTUnwrap(args.firstIndex(of: "-c"))
    XCTAssertLessThan(output, postScript)
    XCTAssertTrue(args.contains("-dPassThroughJPEGImages=false"))
    XCTAssertEqual(Array(args.suffix(2)), ["-f", "/in.pdf"])
  }

  func testEveryPresetProducesAValidPDFAndLossyOnesShrinkIt() throws {
    try XCTSkipIf(
      PDFCompressionEngine.ghostscriptURL == nil || PDFCompressionEngine.qpdfURL == nil,
      "Needs Homebrew ghostscript + qpdf")
    let source = try makeImageHeavyPDF()
    let originalSize = PDFCompressorState.fileSize(source)

    for preset in PDFCompressionPreset.all {
      let output = directory.appendingPathComponent("\(preset.id).pdf")
      try PDFCompressionEngine.compress(source, preset: preset, to: output)
      XCTAssertEqual(PDFDocument(url: output)?.pageCount, 1, preset.id)
      if preset.engine == .ghostscript, preset.dpi <= 150 {
        XCTAssertLessThan(PDFCompressorState.fileSize(output), originalSize, preset.id)
      }
    }
  }

  @MainActor
  func testRouterSendsEachKindToItsEditor() {
    let route = { (name: String) in MediaOpenRouter.destination(for: URL(fileURLWithPath: "/tmp/\(name)")) }
    XCTAssertEqual(route("clip.mov"), .videoEditor)
    XCTAssertEqual(route("clip.mp4"), .videoEditor)
    XCTAssertEqual(route("shot.png"), .annotate)
    XCTAssertEqual(route("loop.gif"), .annotate)
    XCTAssertEqual(route("doc.pdf"), .pdfCompressor)
    XCTAssertNil(route("notes.txt"))
  }
}
