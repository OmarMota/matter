//
//  AssetAIMetadata.swift
//  Matter
//
//  AI-owned record (§6 "AI metadata"). 0..1 per asset, keyed by assetID.
//  Regenerating AI == delete + reinsert this row; nothing else is touched, so
//  user edits (AssetUserMetadata) can never be clobbered.
//
//  V1 populates only `ocrRawText` (Apple Vision, deterministic). The title /
//  summary / tags fields are filled later by CreativeAIAnnotationService.xpc.
//

import Foundation
import GRDB

enum AssetAIStatus: String, Codable, Equatable, Sendable {
  case pending
  case running
  case succeeded
  case failed
  case skipped
}

struct AssetAIMetadata: Codable, Equatable, FetchableRecord, PersistableRecord {
  static let databaseTableName = "assetAIMetadata"

  let assetID: String

  var title: String?
  var summary: String?
  var visualDescription: String?
  var detectedSubject: String?
  var designStyle: String?
  var usefulnessNote: String?

  /// Raw Apple Vision OCR text (deterministic). Distinct from any AI-rewritten
  /// interpretation stored in `ocrInterpretation`.
  var ocrRawText: String?
  var ocrInterpretation: String?

  var tagsJSON: String?               // ["dashboard", "dark-ui", …]
  var visualCategoriesJSON: String?   // ["product-design", "ui-design"]

  var modelIdentifier: String?
  var schemaVersion: Int
  var status: AssetAIStatus
  var generatedAt: Date?
  var errorMessage: String?

  var tags: [String] { Self.decodeStringArray(tagsJSON) }
  var visualCategories: [String] { Self.decodeStringArray(visualCategoriesJSON) }

  static func pending(assetID: String) -> AssetAIMetadata {
    AssetAIMetadata(
      assetID: assetID,
      title: nil, summary: nil, visualDescription: nil,
      detectedSubject: nil, designStyle: nil, usefulnessNote: nil,
      ocrRawText: nil, ocrInterpretation: nil,
      tagsJSON: nil, visualCategoriesJSON: nil,
      modelIdentifier: nil, schemaVersion: Self.currentSchemaVersion,
      status: .pending, generatedAt: nil, errorMessage: nil
    )
  }

  static let currentSchemaVersion = 1

  static func decodeStringArray(_ json: String?) -> [String] {
    guard let json, let data = json.data(using: .utf8),
          let values = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return values
  }

  static func encodeStringArray(_ values: [String]) -> String? {
    guard !values.isEmpty, let data = try? JSONEncoder().encode(values) else { return nil }
    return String(data: data, encoding: .utf8)
  }
}
