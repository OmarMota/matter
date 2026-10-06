//
//  AssetDetail.swift
//  Matter
//
//  The merged, non-persisted read model. Storage keeps system / AI / user
//  metadata in three physically separate tables (§6); the UI reads this.
//  Merge rules — docs/MATTER_ARCHITECTURE.md §2.4:
//
//    effectiveTitle = user.customTitle ?? ai.title ?? asset.originalFileName
//    effectiveTags  = user.manualTags ∪ (ai.tags \ user.removedAITags)
//    summary        = ai.summary            (user writes notes, not summary)
//    provenance     = asset.source*         (always system columns)
//

import Foundation

/// Lightweight projection the gallery observes.
struct AssetListItem: Identifiable, Equatable {
  let id: String
  let kind: AssetKind
  let thumbnailRelativePath: String?
  let storedRelativePath: String
  let effectiveTitle: String
  let isFavorite: Bool
  let isArchived: Bool
  let importedAt: Date
  /// Bumped on every write to the row (a replaced file, a new thumbnail, an
  /// edit) — the Wall uses it to cache-bust media URLs.
  let updatedAt: Date
  let pixelWidth: Int?
  let pixelHeight: Int?
  let sourceDomain: String?
  let sourceURLString: String?
  let isLinkPreview: Bool
  let byteSize: Int64
  /// No AI tags and no manual tags — used by the "Unorganized" smart filter
  /// alongside collection membership (which the store tracks separately).
  let hasTags: Bool
  /// Lowercased haystack for the gallery's text filter (title, summary, tags,
  /// OCR, notes, source).
  let searchText: String

  /// Height/width ratio for masonry layout; sensible default when unknown.
  var aspectRatio: CGFloat {
    guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else { return 0.72 }
    return min(max(CGFloat(h) / CGFloat(w), 0.4), 1.9)
  }

  func matches(_ query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return q.isEmpty || searchText.contains(q) || effectiveTitle.lowercased().contains(q)
  }
}

/// Full detail for one asset.
struct AssetDetail: Identifiable, Equatable {
  let asset: Asset
  let ai: AssetAIMetadata?
  let user: AssetUserMetadata?

  var id: String { asset.id }

  var effectiveTitle: String {
    if let t = user?.customTitle, !t.isEmpty { return t }
    if let t = ai?.title, !t.isEmpty { return t }
    return asset.originalFileName
  }

  var summary: String? { ai?.summary }

  var effectiveTags: [String] {
    let removed = user?.removedAITags ?? []
    let aiTags = (ai?.tags ?? []).filter { !removed.contains($0) }
    let manual = user?.manualTags ?? []
    var seen = Set<String>()
    return (manual + aiTags).filter { seen.insert($0).inserted }
  }

  var visualCategories: [String] { ai?.visualCategories ?? [] }
  var ocrText: String? { ai?.ocrRawText }
  var notes: String? { user?.notes }
  var whySaved: String? { user?.whySaved }
  var isFavorite: Bool { user?.isFavorite ?? false }
  var isArchived: Bool { user?.isArchived ?? false }
  var rating: Int? { user?.rating }

  var listItem: AssetListItem {
    AssetListItem(
      id: asset.id,
      kind: asset.kind,
      thumbnailRelativePath: asset.thumbnailRelativePath,
      storedRelativePath: asset.storedRelativePath,
      effectiveTitle: effectiveTitle,
      isFavorite: isFavorite,
      isArchived: isArchived,
      importedAt: asset.importedAt,
      updatedAt: asset.updatedAt,
      pixelWidth: asset.pixelWidth,
      pixelHeight: asset.pixelHeight,
      sourceDomain: asset.sourceDomain,
      sourceURLString: asset.sourceURLString,
      isLinkPreview: asset.isLinkPreview,
      byteSize: asset.byteSize,
      hasTags: !effectiveTags.isEmpty,
      searchText: searchableText
    )
  }

  /// Every string a text search over this asset should match (§11 V1).
  var searchableText: String {
    [
      asset.originalFileName,
      asset.sourceDomain, asset.sourceTitle, asset.sourceAuthor,
      ai?.title, ai?.summary, ai?.visualDescription, ai?.ocrRawText, ai?.detectedSubject,
      user?.customTitle, user?.notes, user?.whySaved,
      effectiveTags.joined(separator: " "),
      visualCategories.joined(separator: " "),
    ]
    .compactMap { $0 }
    .joined(separator: " ")
    .lowercased()
  }
}
