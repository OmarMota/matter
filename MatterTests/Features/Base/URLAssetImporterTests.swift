//
//  URLAssetImporterTests.swift
//  MatterTests
//
//  Open Graph scraping (no network) + an end-to-end importURL via a data: URL
//  (URLSession handles the scheme, so no network either).
//

import AppKit
import XCTest
@testable import Matter

final class OpenGraphTests: XCTestCase {

  func testParsesOGTagsRegardlessOfAttributeOrder() {
    let html = """
      <html><head>
      <meta content="A dark dashboard concept" property="og:title">
      <meta property="og:image" content="/img/hero.png">
      <meta property="og:site_name" content="Dribbble">
      <link rel="canonical" href="https://dribbble.com/shots/123">
      <title>ignored</title>
      </head></html>
      """
    let og = OpenGraph(html: html, base: URL(string: "https://dribbble.com/shots/123-slug")!)
    XCTAssertEqual(og.title, "A dark dashboard concept")
    XCTAssertEqual(og.imageURL?.absoluteString, "https://dribbble.com/img/hero.png")
    XCTAssertEqual(og.canonicalURL?.absoluteString, "https://dribbble.com/shots/123")
    XCTAssertEqual(og.siteName, "Dribbble")
  }

  func testFallsBackToTitleTagAndTwitterImage() {
    let html = """
      <head>
      <meta name="twitter:image" content="https://cdn.example.com/p.jpg">
      <title>  Cool &amp; Useful Thing  </title>
      </head>
      """
    let og = OpenGraph(html: html, base: URL(string: "https://example.com/x")!)
    XCTAssertEqual(og.title, "Cool & Useful Thing")
    XCTAssertEqual(og.imageURL?.absoluteString, "https://cdn.example.com/p.jpg")
    XCTAssertNil(og.canonicalURL)
  }

  func testNoImageMeansNil() {
    let og = OpenGraph(html: "<html><body>nothing here</body></html>",
                       base: URL(string: "https://example.com")!)
    XCTAssertNil(og.imageURL)
  }
}

@MainActor
final class URLImportEndToEndTests: XCTestCase {

  func testImportURL_downloadsDirectMediaViaDataScheme() async throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterURLTests-\(UUID().uuidString)", isDirectory: true)
    let location = BaseLocation(root: tempRoot)
    try location.ensureDirectoryTree()
    addTeardownBlock { try? FileManager.default.removeItem(at: tempRoot) }

    let store = BaseLibraryStore(location: location, annotators: [])

    // A 3x2 PNG encoded as a data: URL — URLSession serves it with an
    // image/png Content-Type, so the importer takes the "direct media" path.
    let rep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let dataURL = try XCTUnwrap(URL(string: "data:image/png;base64,\(png.base64EncodedString())"))

    let result = await store.importURL(dataURL)
    guard case .success(.inserted(let assetID)) = result else {
      return XCTFail("expected inserted, got \(result)")
    }
    let detail = try XCTUnwrap(try store.assetDetail(id: assetID))
    XCTAssertEqual(detail.asset.kind, .image)
    XCTAssertEqual(detail.asset.pixelWidth, 3)
    XCTAssertEqual(detail.asset.sourceKind, .url)
    XCTAssertEqual(detail.asset.sourceURLString, dataURL.absoluteString)
  }
}
