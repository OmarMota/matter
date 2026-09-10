//
//  VisionOCRAssetAnnotatorTests.swift
//  MatterTests
//
//  The deterministic OCR annotator: text drawn into a PNG comes back in
//  AIAnnotation.ocrRawText; a blank image yields nil (not an error).
//

import AppKit
import XCTest
@testable import Matter

@MainActor
final class VisionOCRAssetAnnotatorTests: XCTestCase {

  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterOCRTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func writePNG(drawing: (NSSize) -> Void, size: NSSize = NSSize(width: 480, height: 160)) throws -> URL {
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill()
    NSRect(origin: .zero, size: size).fill()
    drawing(size)
    image.unlockFocus()
    let tiff = try XCTUnwrap(image.tiffRepresentation)
    let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let url = tempDir.appendingPathComponent("\(UUID().uuidString).png")
    try png.write(to: url)
    return url
  }

  func testAnnotate_returnsRecognisedText() async throws {
    let url = try writePNG { size in
      let text = "MATTER BASE OCR" as NSString
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.boldSystemFont(ofSize: 44),
        .foregroundColor: NSColor.black,
      ]
      text.draw(at: NSPoint(x: 20, y: size.height / 2 - 26), withAttributes: attrs)
    }

    let annotation = try await VisionOCRAssetAnnotator().annotate(assetID: "asset_x", fileURL: url, kind: .image)
    let ocr = try XCTUnwrap(annotation?.ocrRawText).uppercased()
    XCTAssertTrue(ocr.contains("MATTER") || ocr.contains("BASE") || ocr.contains("OCR"), "got: \(ocr)")
    XCTAssertEqual(annotation?.modelIdentifier, "apple.vision.ocr")
  }

  func testAnnotate_blankImageReturnsNilNotError() async throws {
    let url = try writePNG { _ in }
    let annotation = try await VisionOCRAssetAnnotator().annotate(assetID: "asset_y", fileURL: url, kind: .image)
    XCTAssertNil(annotation)
  }

  func testAnnotate_ignoresNonImageKinds() async throws {
    let url = try writePNG { _ in }
    let annotation = try await VisionOCRAssetAnnotator().annotate(assetID: "asset_z", fileURL: url, kind: .video)
    XCTAssertNil(annotation)
  }
}
