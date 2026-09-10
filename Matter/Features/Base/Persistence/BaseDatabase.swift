//
//  BaseDatabase.swift
//  Matter
//
//  Opens the Base's own SQLite database at <BaseRoot>/Database/library.sqlite
//  and owns its migrations. Separate from the app DB (DatabaseManager) so the
//  Base folder is portable — move it and the media + library travel together.
//  Mirrors the DatabaseManager pattern.
//

import Foundation
import GRDB
import os.log

private let logger = Logger(subsystem: "Matter", category: "BaseDatabase")

enum BaseDatabaseError: LocalizedError {
  case openFailed(URL, Error)

  var errorDescription: String? {
    switch self {
    case let .openFailed(url, error):
      return "Could not open the Base library at \(url.path): \(error.localizedDescription)"
    }
  }
}

final class BaseDatabase {
  let dbPool: DatabasePool
  let location: BaseLocation

  init(location: BaseLocation) throws {
    self.location = location
    do {
      try location.ensureDirectoryTree()
      let pool = try DatabasePool(path: location.databaseURL.path)
      try Self.migrator.migrate(pool)
      self.dbPool = pool
      logger.info("Base library opened at \(location.databaseURL.path, privacy: .public)")
    } catch {
      throw BaseDatabaseError.openFailed(location.databaseURL, error)
    }
  }

  // MARK: - Migrations

  private static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()

    #if DEBUG
    migrator.eraseDatabaseOnSchemaChange = true
    #endif

    migrator.registerMigration("v1_base") { db in
      try db.create(table: Asset.databaseTableName) { t in
        t.column("id", .text).primaryKey()
        t.column("kind", .text).notNull()
        t.column("storedRelativePath", .text).notNull()
        t.column("originalFileName", .text).notNull()
        t.column("fileHashSHA256", .text).notNull()
        t.column("perceptualHash", .text)
        t.column("byteSize", .integer).notNull()
        t.column("pixelWidth", .integer)
        t.column("pixelHeight", .integer)
        t.column("durationSeconds", .double)
        t.column("frameRate", .double)
        t.column("dominantColorsJSON", .text)
        t.column("thumbnailRelativePath", .text)
        t.column("sourceKind", .text).notNull()
        t.column("sourceURLString", .text)
        t.column("sourceDomain", .text)
        t.column("sourceTitle", .text)
        t.column("sourceAuthor", .text)
        t.column("sourcePublishedAt", .datetime)
        t.column("originalCreatedAt", .datetime)
        t.column("importedAt", .datetime).notNull()
        t.column("updatedAt", .datetime).notNull()
        t.column("deletedAt", .datetime)
      }
      try db.create(index: "idx_asset_kind", on: Asset.databaseTableName, columns: ["kind"])
      try db.create(index: "idx_asset_importedAt", on: Asset.databaseTableName, columns: ["importedAt"])
      try db.create(index: "idx_asset_hash", on: Asset.databaseTableName, columns: ["fileHashSHA256"])
      try db.create(index: "idx_asset_deletedAt", on: Asset.databaseTableName, columns: ["deletedAt"])

      try db.create(table: AssetAIMetadata.databaseTableName) { t in
        t.column("assetID", .text).primaryKey()
          .references(Asset.databaseTableName, onDelete: .cascade)
        t.column("title", .text)
        t.column("summary", .text)
        t.column("visualDescription", .text)
        t.column("detectedSubject", .text)
        t.column("designStyle", .text)
        t.column("usefulnessNote", .text)
        t.column("ocrRawText", .text)
        t.column("ocrInterpretation", .text)
        t.column("tagsJSON", .text)
        t.column("visualCategoriesJSON", .text)
        t.column("modelIdentifier", .text)
        t.column("schemaVersion", .integer).notNull().defaults(to: 1)
        t.column("status", .text).notNull().defaults(to: AssetAIStatus.pending.rawValue)
        t.column("generatedAt", .datetime)
        t.column("errorMessage", .text)
      }

      try db.create(table: AssetUserMetadata.databaseTableName) { t in
        t.column("assetID", .text).primaryKey()
          .references(Asset.databaseTableName, onDelete: .cascade)
        t.column("customTitle", .text)
        t.column("notes", .text)
        t.column("whySaved", .text)
        t.column("manualTagsJSON", .text)
        t.column("removedAITagsJSON", .text)
        t.column("rating", .integer)
        t.column("isFavorite", .boolean).notNull().defaults(to: false)
        t.column("isArchived", .boolean).notNull().defaults(to: false)
        t.column("createdAt", .datetime).notNull()
        t.column("updatedAt", .datetime).notNull()
      }

      try db.create(table: "assetTag") { t in
        t.column("assetID", .text).notNull()
          .references(Asset.databaseTableName, onDelete: .cascade)
        t.column("tag", .text).notNull()
        t.column("origin", .text).notNull()   // ai | user
        t.primaryKey(["assetID", "tag"])
      }
      try db.create(index: "idx_assetTag_tag", on: "assetTag", columns: ["tag"])
    }

    migrator.registerMigration("v2_collections") { db in
      try db.create(table: Collection.databaseTableName) { t in
        t.column("id", .text).primaryKey()
        t.column("name", .text).notNull()
        t.column("position", .integer).notNull().defaults(to: 0)
        t.column("createdAt", .datetime).notNull()
        t.column("updatedAt", .datetime).notNull()
      }
      try db.create(table: CollectionMember.databaseTableName) { t in
        t.column("collectionID", .text).notNull()
          .references(Collection.databaseTableName, onDelete: .cascade)
        t.column("assetID", .text).notNull()
          .references(Asset.databaseTableName, onDelete: .cascade)
        t.column("addedAt", .datetime).notNull()
        t.primaryKey(["collectionID", "assetID"])
      }
      try db.create(index: "idx_collectionMember_asset", on: CollectionMember.databaseTableName, columns: ["assetID"])
    }

    return migrator
  }
}
