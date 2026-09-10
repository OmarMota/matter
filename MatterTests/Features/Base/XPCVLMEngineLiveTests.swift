//
//  XPCVLMEngineLiveTests.swift
//  MatterTests
//
//  Exercises the full out-of-process path: app → NSXPCConnection →
//  CreativeAIAnnotationService → MLX → Qwen3-VL-4B. Skips itself unless the
//  model is present at AIModelManager.modelDirectory, so it never fails on a
//  machine without the weights. Slow: the service loads the model on first call.
//

import AppKit
import XCTest
@testable import Matter

final class XPCVLMEngineLiveTests: XCTestCase {

  @MainActor
  private func modelDirectoryIfPresent() throws -> URL {
    let dir = AIModelManager.shared.modelDirectory
    let hasConfig = FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path)
    let hasWeights = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
      .contains { $0.hasSuffix(".safetensors") } ?? false
    try XCTSkipUnless(hasConfig && hasWeights, "Qwen3-VL model not installed — skipping live XPC inference test")
    return dir
  }

  private func writeDashboardPNG() throws -> URL {
    let size = NSSize(width: 900, height: 560)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.12, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()
    NSColor.systemTeal.setFill(); NSRect(x: 220, y: 360, width: 300, height: 150).fill()
    NSColor.systemPurple.setFill(); NSRect(x: 560, y: 360, width: 300, height: 150).fill()
    NSColor.systemGreen.setFill(); NSRect(x: 220, y: 120, width: 640, height: 180).fill()
    ("ANALYTICS DASHBOARD" as NSString).draw(
      at: NSPoint(x: 220, y: 520),
      withAttributes: [.font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.white]
    )
    image.unlockFocus()
    let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("xpc-live-\(UUID().uuidString).png")
    try png.write(to: url)
    return url
  }

  func testXPCEngine_returnsParseableStructuredJSONThroughTheService() async throws {
    let dir = try await MainActor.run { try modelDirectoryIfPresent() }
    let imageURL = try writeDashboardPNG()
    defer { try? FileManager.default.removeItem(at: imageURL) }

    let engine = XPCVLMEngine(modelDirectory: dir)
    let available = await engine.isAvailable
    XCTAssertTrue(available)

    let raw = try await engine.generate(VLMPrompt(
      imageURL: imageURL,
      system: VLMAnnotationContract.systemPrompt,
      user: VLMAnnotationContract.userPrompt(ocrText: "ANALYTICS DASHBOARD")
    ))
    XCTAssertFalse(raw.isEmpty, "service returned nothing")

    let parsed = try XCTUnwrap(
      VLMAnnotationContract.parse(raw),
      "service reply did not contain parseable JSON:\n\(raw)"
    )
    XCTAssertNotNil(parsed.title ?? parsed.summary ?? parsed.tags?.first,
                    "parsed JSON had no usable fields:\n\(raw)")
    print("XPC live reply:\n\(raw)")
  }

  func testVLMAssetAnnotator_populatesAnnotationThroughTheService() async throws {
    let dir = try await MainActor.run { try modelDirectoryIfPresent() }
    let imageURL = try writeDashboardPNG()
    defer { try? FileManager.default.removeItem(at: imageURL) }

    let annotator = VLMAssetAnnotator(engine: XPCVLMEngine(modelDirectory: dir))
    let annotation = try await annotator.annotate(assetID: "asset_live", fileURL: imageURL, kind: .image)
    let result = try XCTUnwrap(annotation)
    XCTAssertNotNil(result.title ?? result.summary ?? result.tags.first)
    XCTAssertEqual(result.modelIdentifier, "qwen3-vl-4b-instruct-mlx-4bit")
  }
}
