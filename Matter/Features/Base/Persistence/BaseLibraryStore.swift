//
//  BaseLibraryStore.swift
//  Matter
//
//  The Base's public surface for the UI. Owns the Base DatabasePool, publishes
//  a live list of assets via ValueObservation, and is the ONE place that
//  writes across the three metadata tables while keeping their ownership rules
//  (§6). Mirrors CaptureHistoryStore.
//

import Combine
import Foundation
import GRDB
import os.log

private let logger = Logger(subsystem: "Matter", category: "BaseLibraryStore")

@MainActor
final class BaseLibraryStore: ObservableObject {

  @Published private(set) var items: [AssetListItem] = []
  @Published private(set) var isReady = false
  @Published private(set) var loadError: String?

  let location: BaseLocation
  private let database: BaseDatabase
  private let pipeline: AssetIngestPipeline
  private let annotator: AssetAIAnnotator
  private var observationCancellable: AnyDatabaseCancellable?

  private var dbPool: DatabasePool { database.dbPool }

  init(
    location: BaseLocation? = nil,
    annotator: AssetAIAnnotator? = nil
  ) throws {
    let resolved = try location ?? BaseLocation.current()
    self.location = resolved
    self.database = try BaseDatabase(location: resolved)
    self.annotator = annotator ?? NoopAIAnnotator()
    self.pipeline = AssetIngestPipeline(location: resolved, dbPool: database.dbPool)
    self.isReady = true
    startObservation()
  }

  // MARK: - Observation

  private struct ListRow: FetchableRecord, Decodable {
    var id: String
    var kind: String
    var thumbnailRelativePath: String?
    var originalFileName: String
    var aiTitle: String?
    var customTitle: String?
    var isFavorite: Bool
    var isArchived: Bool
    var importedAt: Date

    var listItem: AssetListItem {
      let title: String = {
        if let t = customTitle, !t.isEmpty { return t }
        if let t = aiTitle, !t.isEmpty { return t }
        return originalFileName
      }()
      return AssetListItem(
        id: id,
        kind: AssetKind(rawValue: kind) ?? .image,
        thumbnailRelativePath: thumbnailRelativePath,
        effectiveTitle: title,
        isFavorite: isFavorite,
        isArchived: isArchived,
        importedAt: importedAt
      )
    }
  }

  private static let listSQL = """
    SELECT a.id, a.kind, a.thumbnailRelativePath, a.originalFileName,
           ai.title AS aiTitle,
           u.customTitle AS customTitle,
           COALESCE(u.isFavorite, 0) AS isFavorite,
           COALESCE(u.isArchived, 0) AS isArchived,
           a.importedAt
    FROM \(Asset.databaseTableName) a
    LEFT JOIN \(AssetAIMetadata.databaseTableName) ai ON ai.assetID = a.id
    LEFT JOIN \(AssetUserMetadata.databaseTableName) u ON u.assetID = a.id
    WHERE a.deletedAt IS NULL
    ORDER BY a.importedAt DESC
    """

  private func startObservation() {
    let sql = Self.listSQL
    let observation = ValueObservation.tracking { db in
      try ListRow.fetchAll(db, sql: sql)
    }
    // The @MainActor `start` overload (scheduling: .mainActor) delivers on the
    // main actor, so the closures can touch published state directly.
    observationCancellable = observation.start(
      in: dbPool,
      onError: { [weak self] error in
        logger.error("Base observation failed: \(error.localizedDescription, privacy: .public)")
        self?.loadError = error.localizedDescription
      },
      onChange: { [weak self] rows in
        self?.items = rows.map(\.listItem)
      }
    )
  }

  // MARK: - Reads

  func assetDetail(id: String) throws -> AssetDetail? {
    try dbPool.read { db in
      guard let asset = try Asset.fetchOne(db, key: id) else { return nil }
      let ai = try AssetAIMetadata.fetchOne(db, key: id)
      let user = try AssetUserMetadata.fetchOne(db, key: id)
      return AssetDetail(asset: asset, ai: ai, user: user)
    }
  }

  func fileURL(for item: AssetListItem) throws -> URL? {
    try dbPool.read { db in
      try Asset.fetchOne(db, key: item.id).map { location.url(forRelativePath: $0.storedRelativePath) }
    }
  }

  // MARK: - Import

  @discardableResult
  func importFiles(_ urls: [URL], sourceKind: AssetSourceKind = .file) async -> [Result<AssetIngestOutcome, Error>] {
    var results: [Result<AssetIngestOutcome, Error>] = []
    for url in urls {
      do {
        let outcome = try await pipeline.ingest(.file(url, sourceKind: sourceKind))
        results.append(.success(outcome))
      } catch {
        logger.error("Import failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        results.append(.failure(error))
      }
    }
    return results
  }

  // MARK: - User metadata (only ever from a user action)

  func setUserMetadata(id: String, _ edit: AssetUserMetadataEdit) throws {
    let now = Date()
    try dbPool.write { db in
      var record = try AssetUserMetadata.fetchOne(db, key: id) ?? .empty(assetID: id, now: now)
      record.customTitle = edit.customTitle?.nilIfBlank
      record.notes = edit.notes?.nilIfBlank
      record.whySaved = edit.whySaved?.nilIfBlank
      record.manualTagsJSON = AssetAIMetadata.encodeStringArray(edit.manualTags)
      record.removedAITagsJSON = AssetAIMetadata.encodeStringArray(edit.removedAITags)
      record.rating = edit.rating
      record.isFavorite = edit.isFavorite
      record.isArchived = edit.isArchived
      record.updatedAt = now
      try record.save(db)
      try Self.rebuildTags(db, assetID: id)
      try Self.touch(db, assetID: id, at: now)
    }
  }

  func setFavorite(id: String, _ value: Bool) throws {
    try mutateUser(id: id) { $0.isFavorite = value }
  }

  func setArchived(id: String, _ value: Bool) throws {
    try mutateUser(id: id) { $0.isArchived = value }
  }

  private func mutateUser(id: String, _ change: (inout AssetUserMetadata) -> Void) throws {
    let now = Date()
    try dbPool.write { db in
      var record = try AssetUserMetadata.fetchOne(db, key: id) ?? .empty(assetID: id, now: now)
      change(&record)
      record.updatedAt = now
      try record.save(db)
    }
  }

  // MARK: - AI metadata (only ever from the annotator boundary)

  func applyAIAnnotation(id: String, _ annotation: AIAnnotation) throws {
    let now = Date()
    try dbPool.write { db in
      var record = try AssetAIMetadata.fetchOne(db, key: id) ?? .pending(assetID: id)
      record.title = annotation.title ?? record.title
      record.summary = annotation.summary ?? record.summary
      record.visualDescription = annotation.visualDescription ?? record.visualDescription
      record.detectedSubject = annotation.detectedSubject ?? record.detectedSubject
      record.designStyle = annotation.designStyle ?? record.designStyle
      record.usefulnessNote = annotation.usefulnessNote ?? record.usefulnessNote
      record.ocrRawText = annotation.ocrRawText ?? record.ocrRawText
      record.ocrInterpretation = annotation.ocrInterpretation ?? record.ocrInterpretation
      if !annotation.tags.isEmpty { record.tagsJSON = AssetAIMetadata.encodeStringArray(annotation.tags) }
      if !annotation.visualCategories.isEmpty {
        record.visualCategoriesJSON = AssetAIMetadata.encodeStringArray(annotation.visualCategories)
      }
      record.modelIdentifier = annotation.modelIdentifier ?? record.modelIdentifier
      record.status = .succeeded
      record.generatedAt = now
      record.errorMessage = nil
      try record.save(db)
      try Self.rebuildTags(db, assetID: id)
      try Self.touch(db, assetID: id, at: now)
    }
  }

  // MARK: - Delete / archive

  /// Soft delete (tombstone) by default; `hard` also removes the media + thumbnail.
  func delete(id: String, hard: Bool) throws {
    let now = Date()
    let removedFileURLs: [URL] = try dbPool.write { db in
      guard let asset = try Asset.fetchOne(db, key: id) else { return [] }
      if hard {
        try asset.delete(db)   // cascades to ai/user/tag rows
        var urls = [location.url(forRelativePath: asset.storedRelativePath)]
        if let thumb = asset.thumbnailRelativePath {
          urls.append(location.url(forRelativePath: thumb))
        }
        return urls
      } else {
        var updated = asset
        updated.deletedAt = now
        updated.updatedAt = now
        try updated.update(db)
        return []
      }
    }
    for url in removedFileURLs {
      try? FileManager.default.removeItem(at: url)
    }
  }

  func setThumbnailRelativePath(id: String, _ path: String?) throws {
    try dbPool.write { db in
      guard var asset = try Asset.fetchOne(db, key: id) else { return }
      asset.thumbnailRelativePath = path
      asset.updatedAt = Date()
      try asset.update(db)
    }
  }

  // MARK: - Helpers

  private static func touch(_ db: Database, assetID: String, at date: Date) throws {
    try db.execute(
      sql: "UPDATE \(Asset.databaseTableName) SET updatedAt = ? WHERE id = ?",
      arguments: [date, assetID]
    )
  }

  /// Rebuilds the flat `assetTag` index from the JSON columns after any
  /// metadata write, so tag search (§11 V1) stays a simple lookup.
  private static func rebuildTags(_ db: Database, assetID: String) throws {
    try db.execute(sql: "DELETE FROM assetTag WHERE assetID = ?", arguments: [assetID])

    let user = try AssetUserMetadata.fetchOne(db, key: assetID)
    let ai = try AssetAIMetadata.fetchOne(db, key: assetID)
    let removed = user?.removedAITags ?? []

    var inserted = Set<String>()
    for tag in user?.manualTags ?? [] where inserted.insert(tag).inserted {
      try db.execute(
        sql: "INSERT OR IGNORE INTO assetTag (assetID, tag, origin) VALUES (?, ?, 'user')",
        arguments: [assetID, tag]
      )
    }
    for tag in (ai?.tags ?? []) where !removed.contains(tag) && inserted.insert(tag).inserted {
      try db.execute(
        sql: "INSERT OR IGNORE INTO assetTag (assetID, tag, origin) VALUES (?, ?, 'ai')",
        arguments: [assetID, tag]
      )
    }
  }
}

private extension String {
  var nilIfBlank: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
