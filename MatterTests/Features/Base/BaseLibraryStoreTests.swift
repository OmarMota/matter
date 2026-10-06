//
//  BaseLibraryStoreTests.swift
//  MatterTests
//
//  End-to-end coverage for the Base foundation: import a real PNG into a
//  temp Base, then assert the row, deterministic facts, and the three-tier
//  metadata merge rules.
//

import AppKit
import XCTest
@testable import Matter

@MainActor
final class BaseLibraryStoreTests: XCTestCase {

  private var tempRoot: URL!
  private var store: BaseLibraryStore!

  override func setUpWithError() throws {
    tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterBaseTests-\(UUID().uuidString)", isDirectory: true)
    let location = BaseLocation(root: tempRoot)
    try location.ensureDirectoryTree()
    // Deterministic OCR only — the live VLM would load a multi-GB model per test.
    store = BaseLibraryStore(location: location, annotators: [VisionOCRAssetAnnotator()])
    XCTAssertTrue(store.isReady, store.loadError ?? "store not ready")
  }

  override func tearDownWithError() throws {
    store = nil
    try? FileManager.default.removeItem(at: tempRoot)
  }

  private func writeFixturePNG(width: Int = 40, height: Int = 24) throws -> URL {
    let rep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    for x in 0..<width {
      for y in 0..<height {
        rep.setColor(.init(red: 0.1, green: 0.6, blue: 0.7, alpha: 1), atX: x, y: y)
      }
    }
    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let url = tempRoot.appendingPathComponent("fixture.png")
    try png.write(to: url)
    return url
  }

  func testImport_createsAssetRowWithDeterministicFacts() async throws {
    let fixture = try writeFixturePNG()

    let results = await store.importFiles([fixture])
    XCTAssertEqual(results.count, 1)
    guard case .success(.inserted(let assetID)) = results[0] else {
      return XCTFail("expected inserted, got \(results[0])")
    }

    let detail = try XCTUnwrap(try store.assetDetail(id: assetID))
    XCTAssertEqual(detail.asset.kind, .image)
    XCTAssertEqual(detail.asset.pixelWidth, 40)
    XCTAssertEqual(detail.asset.pixelHeight, 24)
    XCTAssertEqual(detail.asset.sourceKind, .file)
    XCTAssertFalse(detail.asset.fileHashSHA256.isEmpty)
    XCTAssertGreaterThan(detail.asset.byteSize, 0)

    // Canonical file adopted into the Base, named by the asset id, original untouched.
    let stored = tempRoot.appendingPathComponent(detail.asset.storedRelativePath)
    XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
    XCTAssertTrue(stored.lastPathComponent.hasPrefix("asset_"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.path), "original must not be moved")

    XCTAssertEqual(store.items.map(\.id), [assetID])
  }

  func testImport_secondIdenticalFileIsDeduped() async throws {
    let fixture = try writeFixturePNG()
    _ = await store.importFiles([fixture])
    let again = await store.importFiles([fixture])

    guard case .success(.duplicate) = again[0] else {
      return XCTFail("expected duplicate, got \(again[0])")
    }
    XCTAssertEqual(store.items.count, 1)
  }

  func testMetadataMerge_userEditsWinAndAITagsAreAdditiveMinusRemovals() async throws {
    let fixture = try writeFixturePNG()
    let assetID: String
    if case .success(.inserted(let id)) = (await store.importFiles([fixture]))[0] {
      assetID = id
    } else {
      return XCTFail("import failed")
    }

    // AI proposes a title + tags.
    try store.applyAIAnnotation(id: assetID, AIAnnotation(
      title: "AI title", summary: "AI summary", tags: ["ui", "dark", "chart"]
    ))
    var detail = try XCTUnwrap(try store.assetDetail(id: assetID))
    XCTAssertEqual(detail.effectiveTitle, "AI title")
    XCTAssertEqual(Set(detail.effectiveTags), ["ui", "dark", "chart"])

    // User overrides the title, adds a manual tag, rejects one AI tag.
    var edit = AssetUserMetadataEdit(from: detail.user)
    edit.customTitle = "My title"
    edit.notes = "keep this"
    edit.manualTags = ["reference"]
    edit.removedAITags = ["dark"]
    try store.setUserMetadata(id: assetID, edit)

    detail = try XCTUnwrap(try store.assetDetail(id: assetID))
    XCTAssertEqual(detail.effectiveTitle, "My title")
    XCTAssertEqual(detail.notes, "keep this")
    XCTAssertEqual(detail.effectiveTags, ["reference", "ui", "chart"])
    XCTAssertEqual(detail.summary, "AI summary", "AI summary is untouched by user edits")

    // Re-running AI must not resurrect the rejected tag or clobber the user title.
    try store.applyAIAnnotation(id: assetID, AIAnnotation(title: "AI title 2", tags: ["ui", "dark", "chart", "new"]))
    detail = try XCTUnwrap(try store.assetDetail(id: assetID))
    XCTAssertEqual(detail.effectiveTitle, "My title")
    XCTAssertFalse(detail.effectiveTags.contains("dark"))
    XCTAssertTrue(detail.effectiveTags.contains("new"))
  }

  /// Backs the Wall's sort-by-size and "Unorganized" smart filter.
  func testListItem_reportsByteSizeAndHasTagsForSortAndSmartFilters() async throws {
    let fixture = try writeFixturePNG()
    let expectedSize = try Int64(FileManager.default.attributesOfItem(atPath: fixture.path)[.size] as? Int ?? -1)
    let assetID: String
    if case .success(.inserted(let id)) = (await store.importFiles([fixture]))[0] {
      assetID = id
    } else {
      return XCTFail("import failed")
    }

    var item = try XCTUnwrap(store.items.first { $0.id == assetID })
    XCTAssertEqual(item.byteSize, expectedSize)
    XCTAssertFalse(item.hasTags, "freshly imported, untagged asset")

    try store.applyAIAnnotation(id: assetID, AIAnnotation(tags: ["ui"]))
    item = try XCTUnwrap(store.items.first { $0.id == assetID })
    XCTAssertTrue(item.hasTags, "AI tags count too, not just manual ones")
  }

  /// The "Analyze with AI" button's backing call: re-runs annotation for an
  /// asset whose first pass failed (or, equivalently, content imported before
  /// the AI worker existed and so never got a first pass at all).
  func testRunAIAnnotation_recoversAnAssetWhoseFirstPassFailed() async throws {
    final class FailThenSucceedAnnotator: AssetAIAnnotator, @unchecked Sendable {
      private(set) var callCount = 0
      func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation? {
        callCount += 1
        if callCount == 1 { throw URLError(.badServerResponse) }
        return AIAnnotation(title: "Recovered title", tags: ["recovered"])
      }
    }

    let root = tempRoot.appendingPathComponent("retry", isDirectory: true)
    let location = BaseLocation(root: root)
    try location.ensureDirectoryTree()
    let annotator = FailThenSucceedAnnotator()
    let retryStore = BaseLibraryStore(location: location, annotators: [annotator])

    let fixture = try writeFixturePNG()
    guard case .success(.inserted(let assetID)) = (await retryStore.importFiles([fixture]))[0] else {
      return XCTFail("import failed")
    }

    // First pass (triggered automatically by import) fails.
    for _ in 0..<40 {
      try await Task.sleep(nanoseconds: 100_000_000)
      if try retryStore.assetDetail(id: assetID)?.ai?.status == .failed { break }
    }
    XCTAssertEqual(try retryStore.assetDetail(id: assetID)?.ai?.status, .failed)

    // The manual re-run succeeds and updates the same row.
    try retryStore.runAIAnnotation(id: assetID)
    var detail: AssetDetail?
    for _ in 0..<40 {
      try await Task.sleep(nanoseconds: 100_000_000)
      detail = try retryStore.assetDetail(id: assetID)
      if detail?.ai?.status == .succeeded { break }
    }
    XCTAssertEqual(detail?.ai?.status, .succeeded)
    XCTAssertEqual(detail?.effectiveTitle, "Recovered title")
    XCTAssertEqual(annotator.callCount, 2)
  }

  func testImport_runsVisionOCRThroughTheAnnotatorBoundary() async throws {
    // A PNG with legible text, imported through the real pipeline (which the
    // shared store wires to VisionOCRAssetAnnotator by default).
    let size = NSSize(width: 520, height: 160)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
    ("MATTER OCR PIPELINE" as NSString).draw(
      at: NSPoint(x: 16, y: 60),
      withAttributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.black]
    )
    image.unlockFocus()
    let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
    let url = tempRoot.appendingPathComponent("ocr.png")
    try (try XCTUnwrap(rep.representation(using: .png, properties: [:]))).write(to: url)

    guard case .success(.inserted(let assetID)) = (await store.importFiles([url]))[0] else {
      return XCTFail("import failed")
    }

    // The annotator runs in a detached task; poll briefly for the result.
    var ocr: String?
    for _ in 0..<40 {
      try await Task.sleep(nanoseconds: 100_000_000)
      if let text = try store.assetDetail(id: assetID)?.ocrText, !text.isEmpty {
        ocr = text
        break
      }
    }
    let recognised = try XCTUnwrap(ocr, "OCR text was never written to the asset's AI row").uppercased()
    XCTAssertTrue(recognised.contains("MATTER") || recognised.contains("OCR") || recognised.contains("PIPELINE"))
    XCTAssertEqual(try store.assetDetail(id: assetID)?.ai?.status, .succeeded)
  }

  func testImportCapture_recordsRecordingProvenance() async throws {
    let fixture = try writeFixturePNG()
    let result = await store.importCapture(fileURL: fixture, captureType: .video)
    guard case .success(.inserted(let assetID)) = result else {
      return XCTFail("expected inserted, got \(result)")
    }
    XCTAssertEqual(try store.assetDetail(id: assetID)?.asset.sourceKind, .recording)
  }

  func testImportFromPasteboard_ingestsImageData() async throws {
    let fixture = try writeFixturePNG()
    let data = try Data(contentsOf: fixture)
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("MatterBaseTests-\(UUID().uuidString)"))
    pasteboard.clearContents()
    pasteboard.setData(data, forType: .png)

    let outcome = await store.importFromPasteboard(pasteboard)
    let result = try XCTUnwrap(outcome)
    guard case .success(.inserted(let assetID)) = result else {
      return XCTFail("expected inserted, got \(result)")
    }
    let detail = try XCTUnwrap(try store.assetDetail(id: assetID))
    XCTAssertEqual(detail.asset.sourceKind, .clipboard)
    XCTAssertEqual(detail.asset.kind, .image)
  }

  func testCollections_createFileAndCascade() async throws {
    let fixture = try writeFixturePNG()
    guard case .success(.inserted(let assetID)) = (await store.importFiles([fixture]))[0] else {
      return XCTFail("import failed")
    }

    let boardID = try store.createCollection(name: "  Inspiration  ")
    XCTAssertEqual(store.collections.map(\.name), ["Inspiration"])
    XCTAssertEqual(store.collections.first?.count, 0)

    try store.setAsset(assetID, inCollection: boardID, true)
    XCTAssertEqual(store.membership[boardID], [assetID])
    XCTAssertEqual(store.collections.first?.count, 1)
    XCTAssertEqual(store.collectionIDs(forAsset: assetID), [boardID])

    // idempotent
    try store.setAsset(assetID, inCollection: boardID, true)
    XCTAssertEqual(store.membership[boardID]?.count, 1)

    try store.renameCollection(id: boardID, to: "Ideas")
    XCTAssertEqual(store.collections.first?.name, "Ideas")

    try store.setAsset(assetID, inCollection: boardID, false)
    XCTAssertTrue(store.membership[boardID, default: []].isEmpty)

    try store.setAsset(assetID, inCollection: boardID, true)
    // deleting the asset removes its membership rows
    try store.delete(id: assetID, hard: true)
    XCTAssertTrue(store.membership[boardID]?.isEmpty ?? true)

    try store.deleteCollection(id: boardID)
    XCTAssertTrue(store.collections.isEmpty)
  }

  func testArchiveAndHardDelete() async throws {
    let fixture = try writeFixturePNG()
    guard case .success(.inserted(let assetID)) = (await store.importFiles([fixture]))[0] else {
      return XCTFail("import failed")
    }

    try store.setArchived(id: assetID, true)
    XCTAssertEqual(try store.assetDetail(id: assetID)?.isArchived, true)

    let stored = try XCTUnwrap(try store.assetDetail(id: assetID)).asset.storedRelativePath
    try store.delete(id: assetID, hard: true)
    XCTAssertNil(try store.assetDetail(id: assetID))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(stored).path),
      "hard delete removes the media file"
    )
  }

  func testRefreshReplacedFile_followsAContainerChangeAndKeepsTheID() async throws {
    let fixture = try writeFixturePNG()
    guard case .success(.inserted(let assetID)) = (await store.importFiles([fixture]))[0] else {
      return XCTFail("import failed")
    }
    let before = try XCTUnwrap(try store.assetDetail(id: assetID)).asset
    let originalURL = tempRoot.appendingPathComponent(before.storedRelativePath)

    // What Replace does on a format change: write a new extension, drop the old file.
    let rep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: originalURL)))
    let tiff = try XCTUnwrap(rep.representation(using: .tiff, properties: [:]))
    let newURL = originalURL.deletingPathExtension().appendingPathExtension("tiff")
    try tiff.write(to: newURL)
    try FileManager.default.removeItem(at: originalURL)

    let refreshed = await store.refreshReplacedFile(originalURL: originalURL, newURL: newURL)
    XCTAssertEqual(refreshed, assetID)

    let after = try XCTUnwrap(try store.assetDetail(id: assetID)).asset
    XCTAssertEqual(after.storedRelativePath, (before.storedRelativePath as NSString).deletingPathExtension + ".tiff")
    XCTAssertEqual(after.originalFileName, "fixture.tiff")
    XCTAssertNotEqual(after.fileHashSHA256, before.fileHashSHA256)
    XCTAssertEqual(after.byteSize, Int64(tiff.count))
    XCTAssertEqual(after.pixelWidth, 40)
    XCTAssertEqual(after.importedAt, before.importedAt)
    XCTAssertEqual(store.items.map(\.id), [assetID], "no duplicate entry")

    // A file that isn't a Base asset is left alone.
    let outside = await store.refreshReplacedFile(originalURL: fixture, newURL: fixture)
    XCTAssertNil(outside)
  }
}
