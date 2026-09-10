//
//  MLXVLMEngineLiveTests.swift
//  MatterTests
//
//  Real inference against Qwen3-VL-4B-Instruct-MLX-4bit. Skips itself unless
//  the model is present at AIModelManager.modelDirectory, so it never fails on
//  a machine without the ~3 GB weights. Slow: loads the model + generates.
//

#if canImport(MLXVLM)

import AppKit
import XCTest
@testable import Matter

final class MLXVLMEngineLiveTests: XCTestCase {

  @MainActor
  private func modelDirectoryIfPresent() throws -> URL {
    let dir = AIModelManager.shared.modelDirectory
    let hasConfig = FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path)
    let hasWeights = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
      .contains { $0.hasSuffix(".safetensors") } ?? false
    try XCTSkipUnless(hasConfig && hasWeights, "Qwen3-VL model not installed — skipping live inference test")
    return dir
  }

  private func writeDashboardPNG() throws -> URL {
    let size = NSSize(width: 900, height: 560)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.12, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()
    NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.24, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 180, height: size.height).fill()            // sidebar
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
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mlx-live-\(UUID().uuidString).png")
    try png.write(to: url)
    return url
  }

  func testGenerate_returnsParseableStructuredJSONForARealImage() async throws {
    let dir = try await MainActor.run { try modelDirectoryIfPresent() }
    let imageURL = try writeDashboardPNG()
    defer { try? FileManager.default.removeItem(at: imageURL) }

    let engine = MLXVLMEngine(modelDirectory: dir)
    let available = await engine.isAvailable
    XCTAssertTrue(available)

    let raw = try await engine.generate(VLMPrompt(
      imageURL: imageURL,
      system: VLMAnnotationContract.systemPrompt,
      user: VLMAnnotationContract.userPrompt(ocrText: "ANALYTICS DASHBOARD")
    ))
    XCTAssertFalse(raw.isEmpty, "model returned nothing")

    let parsed = try XCTUnwrap(
      VLMAnnotationContract.parse(raw),
      "model reply did not contain parseable JSON:\n\(raw)"
    )
    XCTAssertNotNil(parsed.title ?? parsed.summary ?? parsed.tags?.first,
                    "parsed JSON had no usable fields:\n\(raw)")

    await engine.unload()
    print("MLX live reply:\n\(raw)")
  }

  func testVLMAssetAnnotator_populatesAnnotationEndToEnd() async throws {
    let dir = try await MainActor.run { try modelDirectoryIfPresent() }
    let imageURL = try writeDashboardPNG()
    defer { try? FileManager.default.removeItem(at: imageURL) }

    let annotator = VLMAssetAnnotator(engine: MLXVLMEngine(modelDirectory: dir))
    let annotation = try await annotator.annotate(assetID: "asset_live", fileURL: imageURL, kind: .image)
    let result = try XCTUnwrap(annotation)
    XCTAssertNotNil(result.title ?? result.summary ?? result.tags.first)
    XCTAssertEqual(result.modelIdentifier, "qwen3-vl-4b-instruct-mlx-4bit")
  }
}

#endif
