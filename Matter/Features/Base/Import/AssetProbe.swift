//
//  AssetProbe.swift
//  Matter
//
//  Deterministic facts about a media file (§5 "Deterministic operations").
//  No LLM: UTType, dimensions, duration, frame rate, byte size, SHA-256, and a
//  dominant-colour palette. Perceptual hash is a stub until the dedupe slice
//  (§9, V3).
//

import AVFoundation
import CoreImage
import CryptoKit
import Foundation
import PDFKit
import ImageIO
import UniformTypeIdentifiers

struct AssetProbeResult: Equatable {
  var kind: AssetKind
  var utType: String
  var byteSize: Int64
  var sha256: String
  var perceptualHash: String?
  var pixelWidth: Int?
  var pixelHeight: Int?
  var durationSeconds: Double?
  var frameRate: Double?
  var dominantColorsJSON: String?
  var originalCreatedAt: Date?
}

enum AssetProbeError: LocalizedError {
  case unreadable(URL)
  case unsupportedType(URL)

  var errorDescription: String? {
    switch self {
    case let .unreadable(url): return "Could not read \(url.lastPathComponent)."
    case let .unsupportedType(url): return "\(url.lastPathComponent) is not a supported media type."
    }
  }
}

enum AssetProbe {
  static func probe(fileAt url: URL, fileManager: FileManager = .default) async throws -> AssetProbeResult {
    let attrs = try fileManager.attributesOfItem(atPath: url.path)
    let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    let createdAt = attrs[.creationDate] as? Date

    guard let type = resolvedType(for: url) else { throw AssetProbeError.unsupportedType(url) }
    guard let kind = AssetKind.from(type: type) else { throw AssetProbeError.unsupportedType(url) }

    let sha = try sha256(ofFileAt: url)

    var result = AssetProbeResult(
      kind: kind,
      utType: type.identifier,
      byteSize: byteSize,
      sha256: sha,
      perceptualHash: nil,
      pixelWidth: nil,
      pixelHeight: nil,
      durationSeconds: nil,
      frameRate: nil,
      dominantColorsJSON: nil,
      originalCreatedAt: createdAt
    )

    switch kind {
    case .image:
      probeImage(at: url, into: &result)
    case .gif:
      probeImage(at: url, into: &result)
      await probeMovie(at: url, into: &result)  // duration/fps for animated GIF
    case .video:
      await probeMovie(at: url, into: &result)
      await probeVideoDimensions(at: url, into: &result)
    case .document:
      probeDocument(at: url, into: &result)
    }

    return result
  }

  /// Page size of a PDF's first page so the Wall lays the card out at its real
  /// shape; other documents keep the default portrait card.
  private static func probeDocument(at url: URL, into result: inout AssetProbeResult) {
    guard let page = PDFDocument(url: url)?.page(at: 0) else { return }
    let box = page.bounds(for: .mediaBox)
    let rotated = page.rotation % 180 != 0
    result.pixelWidth = Int(rotated ? box.height : box.width)
    result.pixelHeight = Int(rotated ? box.width : box.height)
  }

  // MARK: - Type

  private static func resolvedType(for url: URL) -> UTType? {
    if let values = try? url.resourceValues(forKeys: [.contentTypeKey]),
       let type = values.contentType {
      return type
    }
    return UTType(filenameExtension: url.pathExtension.lowercased())
  }

  // MARK: - Hash

  static func sha256(ofFileAt url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while autoreleasepool(invoking: {
      let chunk = handle.readData(ofLength: 1 << 20)
      guard !chunk.isEmpty else { return false }
      hasher.update(data: chunk)
      return true
    }) {}
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  // MARK: - Image

  private static func probeImage(at url: URL, into result: inout AssetProbeResult) {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
    else { return }

    if let w = props[kCGImagePropertyPixelWidth] as? Int { result.pixelWidth = w }
    if let h = props[kCGImagePropertyPixelHeight] as? Int { result.pixelHeight = h }

    if let cgImage = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceThumbnailMaxPixelSize: 64, kCGImageSourceCreateThumbnailFromImageAlways: true] as CFDictionary) {
      result.dominantColorsJSON = AssetAIMetadata.encodeStringArray(dominantColors(from: cgImage, count: paletteExtractionCount))
    }
  }

  /// Extracted eagerly so the detail view's palette counter (starts at 4) can
  /// reveal more without recomputing anything.
  private static let paletteExtractionCount = 8

  // MARK: - Movie

  private static func probeMovie(at url: URL, into result: inout AssetProbeResult) async {
    let asset = AVURLAsset(url: url)
    if let duration = try? await asset.load(.duration) {
      let seconds = CMTimeGetSeconds(duration)
      if seconds.isFinite, seconds > 0 { result.durationSeconds = seconds }
    }
    if let track = try? await asset.loadTracks(withMediaType: .video).first,
       let rate = try? await track.load(.nominalFrameRate), rate > 0 {
      result.frameRate = Double(rate)
    }
  }

  private static func probeVideoDimensions(at url: URL, into result: inout AssetProbeResult) async {
    let asset = AVURLAsset(url: url)
    guard let track = try? await asset.loadTracks(withMediaType: .video).first,
          let (size, transform) = try? await track.load(.naturalSize, .preferredTransform)
    else { return }
    let oriented = size.applying(transform)
    result.pixelWidth = Int(abs(oriented.width))
    result.pixelHeight = Int(abs(oriented.height))

    // A representative frame stands in for "the" palette — good enough for a
    // deterministic, no-AI pass; a real scene-aware palette is future work.
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    let midpoint = min(0.5, (result.durationSeconds ?? 1) / 2)
    let time = CMTime(seconds: midpoint, preferredTimescale: 600)
    if let frame = try? await generator.image(at: time).image {
      result.dominantColorsJSON = AssetAIMetadata.encodeStringArray(dominantColors(from: frame, count: paletteExtractionCount))
    }
  }

  // MARK: - Palette (deterministic, coarse)

  private static func dominantColors(from cgImage: CGImage, count: Int = 5) -> [String] {
    let width = cgImage.width
    let height = cgImage.height
    guard width > 0, height > 0 else { return [] }

    let bytesPerPixel = 4
    let bytesPerRow = bytesPerPixel * width
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    guard let ctx = CGContext(
      data: &pixels,
      width: width, height: height,
      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return [] }
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

    // Bucket into a 4×4×4 RGB histogram, return the most populous buckets.
    var histogram = [Int: Int]()
    for y in stride(from: 0, to: height, by: 2) {
      for x in stride(from: 0, to: width, by: 2) {
        let offset = y * bytesPerRow + x * bytesPerPixel
        let r = Int(pixels[offset]) >> 6
        let g = Int(pixels[offset + 1]) >> 6
        let b = Int(pixels[offset + 2]) >> 6
        histogram[(r << 4) | (g << 2) | b, default: 0] += 1
      }
    }

    return histogram.sorted { $0.value > $1.value }.prefix(count).map { bucket, _ in
      let r = (bucket >> 4) & 0x3
      let g = (bucket >> 2) & 0x3
      let b = bucket & 0x3
      return String(format: "#%02x%02x%02x", r * 85, g * 85, b * 85)
    }
  }
}
