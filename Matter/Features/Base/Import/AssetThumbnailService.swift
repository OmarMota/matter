//
//  AssetThumbnailService.swift
//  Matter
//
//  Generates one 512-pt thumbnail per asset off the main actor and writes it to
//  <Base>/Thumbnails/<assetID>.heic. Mirrors HistoryThumbnailGenerator's intent
//  but scoped to the Base. A missing thumbnail is never fatal — the gallery
//  falls back to a kind placeholder (docs/MATTER_ARCHITECTURE.md §2.5).
//

import AVFoundation
import CoreImage
import Foundation
import QuickLookThumbnailing
import ImageIO
import UniformTypeIdentifiers
import os.log

private let logger = Logger(subsystem: "Matter", category: "AssetThumbnail")

enum AssetThumbnailService {
  static let pointSize: CGFloat = 512
  static let scale: CGFloat = 2

  private static var maxPixel: Int { Int(pointSize * scale) }

  /// Render a thumbnail for `fileURL` and write it into the Base. Returns the
  /// path relative to the Base root, or nil on failure.
  static func generate(
    for assetID: String,
    fileURL: URL,
    kind: AssetKind,
    location: BaseLocation
  ) async -> String? {
    let destURL = location.directory(.thumbnails)
      .appendingPathComponent(assetID)
      .appendingPathExtension("heic")

    let cgImage: CGImage?
    switch kind {
    case .image, .gif:
      cgImage = imageThumbnail(from: fileURL)
    case .video:
      cgImage = await videoThumbnail(from: fileURL)
    case .document:
      cgImage = await documentThumbnail(from: fileURL)
    }

    guard let cgImage, writeHEIC(cgImage, to: destURL) else {
      logger.error("Thumbnail generation failed for \(assetID, privacy: .public)")
      return nil
    }
    return location.relativePath(for: destURL)
  }

  static func deleteThumbnail(for assetID: String, location: BaseLocation) {
    let url = location.directory(.thumbnails)
      .appendingPathComponent(assetID)
      .appendingPathExtension("heic")
    try? FileManager.default.removeItem(at: url)
  }

  // MARK: - Rendering

  private static func imageThumbnail(from url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
  }

  private static func videoThumbnail(from url: URL) async -> CGImage? {
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)

    let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
    let seconds = duration > 0 ? min(max(duration * 0.1, 0), duration) : 0
    let time = CMTime(seconds: seconds, preferredTimescale: 600)

    return await withCheckedContinuation { continuation in
      generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, _ in
        continuation.resume(returning: image)
      }
    }
  }

  /// Quick Look renders the first page of PDFs, Office and iWork files alike.
  private static func documentThumbnail(from url: URL) async -> CGImage? {
    let request = QLThumbnailGenerator.Request(
      fileAt: url,
      size: CGSize(width: pointSize, height: pointSize * 1.4),
      scale: scale,
      representationTypes: .thumbnail
    )
    return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
  }

  private static func writeHEIC(_ image: CGImage, to url: URL) -> Bool {
    let type = UTType.heic.identifier as CFString
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
      // HEIC unavailable on this machine — fall back to JPEG at the same path.
      guard let jpeg = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
      else { return false }
      CGImageDestinationAddImage(jpeg, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
      return CGImageDestinationFinalize(jpeg)
    }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    return CGImageDestinationFinalize(dest)
  }
}
