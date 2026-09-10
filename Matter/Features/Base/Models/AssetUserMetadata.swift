//
//  AssetUserMetadata.swift
//  Matter
//
//  User-owned record (§6 "User metadata"). 0..1 per asset, keyed by assetID.
//  Written only in response to a direct user action. AI must never touch this
//  table. `removedAITags` records tags the user rejected so a later AI re-run
//  does not resurrect them (see AssetDetail merge rules).
//

import Foundation
import GRDB

struct AssetUserMetadata: Codable, Equatable, FetchableRecord, PersistableRecord {
  static let databaseTableName = "assetUserMetadata"

  let assetID: String

  var customTitle: String?
  var notes: String?
  var whySaved: String?

  var manualTagsJSON: String?
  var removedAITagsJSON: String?

  var rating: Int?            // 0…5
  var isFavorite: Bool
  var isArchived: Bool

  var createdAt: Date
  var updatedAt: Date

  var manualTags: [String] { AssetAIMetadata.decodeStringArray(manualTagsJSON) }
  var removedAITags: Set<String> { Set(AssetAIMetadata.decodeStringArray(removedAITagsJSON)) }

  static func empty(assetID: String, now: Date = Date()) -> AssetUserMetadata {
    AssetUserMetadata(
      assetID: assetID,
      customTitle: nil, notes: nil, whySaved: nil,
      manualTagsJSON: nil, removedAITagsJSON: nil,
      rating: nil, isFavorite: false, isArchived: false,
      createdAt: now, updatedAt: now
    )
  }
}

/// The editable surface presented by the detail view. `BaseLibraryStore`
/// translates this into an `AssetUserMetadata` upsert.
struct AssetUserMetadataEdit: Equatable {
  var customTitle: String?
  var notes: String?
  var whySaved: String?
  var manualTags: [String]
  var removedAITags: [String]
  var rating: Int?
  var isFavorite: Bool
  var isArchived: Bool

  init(from record: AssetUserMetadata?) {
    customTitle = record?.customTitle
    notes = record?.notes
    whySaved = record?.whySaved
    manualTags = record?.manualTags ?? []
    removedAITags = Array(record?.removedAITags ?? [])
    rating = record?.rating
    isFavorite = record?.isFavorite ?? false
    isArchived = record?.isArchived ?? false
  }
}
