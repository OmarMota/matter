//
//  AssetDocumentKindTests.swift
//  MatterTests
//

import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import Matter

final class AssetDocumentKindTests: XCTestCase {
  func testDocumentTypesClassifyAsDocuments() {
    for ext in ["pdf", "docx", "doc", "rtf", "txt", "pages", "key", "pptx", "xlsx", "numbers", "epub"] {
      guard let type = UTType(filenameExtension: ext) else { XCTFail("no UTType for \(ext)"); continue }
      XCTAssertEqual(AssetKind.from(type: type), .document, ext)
    }
  }

  func testMediaKeepsItsKind() {
    XCTAssertEqual(AssetKind.from(type: .png), .image)
    XCTAssertEqual(AssetKind.from(type: .gif), .gif)
    XCTAssertEqual(AssetKind.from(type: .quickTimeMovie), .video)
    XCTAssertEqual(AssetKind.document.storageSubdirectory, .documents)
  }

  func testDocumentTextIsExtractedForSearch() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let rtf = dir.appendingPathComponent("brief.rtf")
    let data = try NSAttributedString(string: "Quarterly brief for Lin3s").data(
      from: NSRange(location: 0, length: 25), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    try data.write(to: rtf)

    let annotation = try await DocumentTextAssetAnnotator().annotate(assetID: "a", fileURL: rtf, kind: .document)
    XCTAssertEqual(annotation?.ocrRawText, "Quarterly brief for Lin3s")
    let skipped = try await DocumentTextAssetAnnotator().annotate(assetID: "a", fileURL: rtf, kind: .image)
    XCTAssertNil(skipped)
  }
}
