//
//  WallAPIModels.swift
//  Matter
//
//  Wire format for the Wall's local JSON API. Deliberately separate from the
//  DB-facing models (Asset/AssetDetail/AssetListItem) so the web UI's shape
//  can evolve without touching storage, and vice versa.
//

import Foundation

struct ItemDTO: Encodable {
  let id: String
  let kind: String
  let title: String
  let isFavorite: Bool
  let isArchived: Bool
  let importedAt: Date
  let pixelWidth: Int?
  let pixelHeight: Int?
  let aspectRatio: Double
  let sourceDomain: String?
  let sourceURL: String?
  let isLinkPreview: Bool
  let byteSize: Int64
  let hasTags: Bool
  let hasThumbnail: Bool
  let searchText: String

  init(_ item: AssetListItem) {
    id = item.id
    kind = item.kind.rawValue
    title = item.effectiveTitle
    isFavorite = item.isFavorite
    isArchived = item.isArchived
    importedAt = item.importedAt
    pixelWidth = item.pixelWidth
    pixelHeight = item.pixelHeight
    aspectRatio = Double(item.aspectRatio)
    sourceDomain = item.sourceDomain
    sourceURL = item.sourceURLString
    isLinkPreview = item.isLinkPreview
    byteSize = item.byteSize
    hasTags = item.hasTags
    hasThumbnail = item.thumbnailRelativePath != nil
    searchText = item.searchText
  }
}

struct CollectionDTO: Encodable {
  let id: String
  let name: String
  let count: Int

  init(_ summary: CollectionSummary) {
    id = summary.id
    name = summary.name
    count = summary.count
  }
}

struct FactsDTO: Encodable {
  let kind: String
  let dimensions: String?
  let duration: String?
  let size: String
  let source: String
  let from: String?
  let importedAt: Date
}

struct DetailDTO: Encodable {
  let id: String
  let kind: String
  let title: String
  let customTitle: String?
  let summary: String?
  let notes: String?
  let tags: [String]
  let manualTags: [String]
  let isFavorite: Bool
  let isArchived: Bool
  let ocrText: String?
  let dominantColors: [String]
  let aiStatus: String?
  let collectionIDs: [String]
  let sourceDomain: String?
  let sourceURL: String?
  let isLinkPreview: Bool
  let facts: FactsDTO

  init(_ detail: AssetDetail, collectionIDs: [String]) {
    id = detail.asset.id
    kind = detail.asset.kind.rawValue
    title = detail.effectiveTitle
    customTitle = detail.user?.customTitle
    summary = detail.summary
    notes = detail.notes
    tags = detail.effectiveTags
    manualTags = detail.user?.manualTags ?? []
    isFavorite = detail.isFavorite
    isArchived = detail.isArchived
    ocrText = detail.ocrText
    dominantColors = detail.asset.dominantColors
    aiStatus = detail.ai?.status.rawValue
    self.collectionIDs = collectionIDs
    sourceDomain = detail.asset.sourceDomain
    sourceURL = detail.asset.sourceURLString
    isLinkPreview = detail.asset.isLinkPreview
    facts = FactsDTO(
      kind: detail.asset.kind.rawValue.capitalized,
      dimensions: {
        guard let w = detail.asset.pixelWidth, let h = detail.asset.pixelHeight else { return nil }
        return "\(w) × \(h)"
      }(),
      duration: detail.asset.durationSeconds.map { String(format: "%.1fs", $0) },
      size: ByteCountFormatter.string(fromByteCount: detail.asset.byteSize, countStyle: .file),
      source: detail.asset.sourceKind.rawValue.capitalized,
      from: detail.asset.sourceDomain,
      importedAt: detail.asset.importedAt
    )
  }
}

/// What the web UI PATCHes back for a manual edit. All fields optional/omit-
/// able except the two arrays, which always describe the full desired state
/// (simpler than diffing add/remove on the wire).
struct MetadataEditDTO: Decodable {
  var customTitle: String?
  var notes: String?
  var manualTags: [String]?
  var removedAITags: [String]?
  var isFavorite: Bool?
  var isArchived: Bool?
}

struct ErrorDTO: Encodable {
  let error: String
}

struct OKDTO: Encodable {
  let ok = true
}

struct SavedDTO: Encodable {
  let saved: Bool
}

struct AIStatusDTO: Encodable {
  let state: String
  let detail: String?
}
