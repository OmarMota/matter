//
//  Asset.swift
//  Matter
//
//  System-owned record for one item in the Base (§6 "System metadata").
//  Every field here is set by Matter from deterministic sources — file probing
//  and import provenance. AI never writes to this table; the user edits are in
//  `AssetUserMetadata`. See docs/MATTER_ARCHITECTURE.md §2.3.
//

import Foundation
import GRDB

/// Where an asset entered the Base. Kept apart from AI metadata so provenance
/// is never confused with interpretation (§9).
enum AssetSourceKind: String, Codable, Equatable, Sendable {
  case screenshot
  case recording
  case clipboard
  case file
  case url
}

struct Asset: Identifiable, Codable, Equatable, FetchableRecord, PersistableRecord {
  static let databaseTableName = "asset"

  // Identity / system
  let id: String                       // asset_<ULID>
  var kind: AssetKind
  var storedRelativePath: String       // relative to the Base root, e.g. "Assets/asset_….png"
  var originalFileName: String
  var fileHashSHA256: String
  var perceptualHash: String?
  var byteSize: Int64
  var pixelWidth: Int?
  var pixelHeight: Int?
  var durationSeconds: Double?
  var frameRate: Double?
  var dominantColorsJSON: String?      // ["#rrggbb", …]
  var thumbnailRelativePath: String?

  // Provenance (system-owned, distinct from AI metadata)
  var sourceKind: AssetSourceKind
  var sourceURLString: String?
  var sourceDomain: String?
  var sourceTitle: String?
  var sourceAuthor: String?
  var sourcePublishedAt: Date?

  // Timestamps
  var originalCreatedAt: Date?         // source file ctime, when known
  var importedAt: Date
  var updatedAt: Date

  // Soft delete tombstone. A hard delete removes the row and the files.
  var deletedAt: Date?

  var isDeleted: Bool { deletedAt != nil }

  var dominantColors: [String] {
    guard let json = dominantColorsJSON,
          let data = json.data(using: .utf8),
          let colors = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return colors
  }

  /// True when the stored file is a *stand-in preview* for a web page
  /// (an Open Graph image `URLAssetImporter` downloaded), not the actual
  /// media — e.g. a pasted YouTube or X link. `URLAssetImporter` only sets
  /// a title on that scrape path; a direct image/video URL never does.
  var isLinkPreview: Bool { sourceKind == .url && (sourceTitle?.isEmpty == false) }
}

extension Asset {
  /// A fresh row for a probed, staged file that has just been adopted into the
  /// Base's canonical storage.
  static func make(
    id: String,
    kind: AssetKind,
    storedRelativePath: String,
    originalFileName: String,
    probe: AssetProbeResult,
    request: AssetImportRequest,
    now: Date = Date()
  ) -> Asset {
    Asset(
      id: id,
      kind: kind,
      storedRelativePath: storedRelativePath,
      originalFileName: originalFileName,
      fileHashSHA256: probe.sha256,
      perceptualHash: probe.perceptualHash,
      byteSize: probe.byteSize,
      pixelWidth: probe.pixelWidth,
      pixelHeight: probe.pixelHeight,
      durationSeconds: probe.durationSeconds,
      frameRate: probe.frameRate,
      dominantColorsJSON: probe.dominantColorsJSON,
      thumbnailRelativePath: nil,
      sourceKind: request.sourceKind,
      sourceURLString: request.provenance?.urlString,
      sourceDomain: request.provenance?.domain,
      sourceTitle: request.provenance?.title,
      sourceAuthor: request.provenance?.author,
      sourcePublishedAt: request.provenance?.publishedAt,
      originalCreatedAt: probe.originalCreatedAt,
      importedAt: now,
      updatedAt: now,
      deletedAt: nil
    )
  }
}
