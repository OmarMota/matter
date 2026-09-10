//
//  AssetImportRequest.swift
//  Matter
//
//  A request to bring something into the Base. Importers turn a request into a
//  `StagedAsset`; the ingest pipeline probes it and adopts it. Provenance is
//  captured here and stored on system columns, never mixed with AI metadata.
//

import Foundation

struct AssetProvenance: Equatable, Sendable {
  var urlString: String?
  var domain: String?
  var title: String?
  var author: String?
  var publishedAt: Date?

  static func webpage(
    url: URL,
    title: String? = nil,
    author: String? = nil,
    publishedAt: Date? = nil
  ) -> AssetProvenance {
    AssetProvenance(
      urlString: url.absoluteString,
      domain: url.host,
      title: title,
      author: author,
      publishedAt: publishedAt
    )
  }
}

enum AssetImportSource: Equatable, Sendable {
  /// A file already on disk. The original is copied, never moved or mutated.
  case fileURL(URL)
  /// Raw bytes (e.g. an image on the pasteboard) with a declared file extension.
  case data(Data, fileExtension: String, suggestedName: String?)
}

struct AssetImportRequest: Equatable, Sendable {
  var source: AssetImportSource
  var sourceKind: AssetSourceKind
  var provenance: AssetProvenance?

  init(
    source: AssetImportSource,
    sourceKind: AssetSourceKind,
    provenance: AssetProvenance? = nil
  ) {
    self.source = source
    self.sourceKind = sourceKind
    self.provenance = provenance
  }

  static func file(_ url: URL, sourceKind: AssetSourceKind = .file) -> AssetImportRequest {
    AssetImportRequest(source: .fileURL(url), sourceKind: sourceKind)
  }
}

/// A file that an importer has copied into `<Base>/Imports/` and is ready for
/// the ingest pipeline to probe and adopt.
struct StagedAsset {
  /// Temp file inside `<Base>/Imports/`.
  let stagedURL: URL
  /// Name to remember as `originalFileName` (not used for the canonical path).
  let originalFileName: String
}
