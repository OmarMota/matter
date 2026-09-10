//
//  AssetIngestPipeline.swift
//  Matter
//
//  stage → probe → dedupe → adopt into canonical storage → insert row →
//  enqueue thumbnail + AI jobs. Deterministic steps are synchronous; anything
//  that can fail without harming the asset (thumbnail, AI) is fire-and-forget
//  (§20, §25). Importing many files enqueues many independent jobs.
//

import Foundation
import GRDB
import os.log

private let logger = Logger(subsystem: "Matter", category: "AssetIngest")

enum AssetIngestOutcome: Equatable {
  case inserted(assetID: String)
  case duplicate(existingAssetID: String)
}

enum AssetIngestError: LocalizedError {
  case adoptFailed(Error)
  case databaseWriteFailed(Error)

  var errorDescription: String? {
    switch self {
    case let .adoptFailed(error): return "Could not move the file into the Base: \(error.localizedDescription)"
    case let .databaseWriteFailed(error): return "Could not record the asset: \(error.localizedDescription)"
    }
  }
}

/// Not an actor: mirrors Snapzy's stores, which call GRDB's synchronous
/// `DatabasePool` API directly (the pool is itself thread-safe). Heavy probe /
/// copy work runs inline for now — moving ingest onto a bounded background
/// queue is a follow-up (see docs/MATTER_ARCHITECTURE.md §2.7).
final class AssetIngestPipeline {
  private let location: BaseLocation
  private let dbPool: DatabasePool
  private let importers: [AssetImporter]
  private let fileManager: FileManager

  /// Post-insert side effects. Injected so tests can assert they were requested
  /// without doing the work.
  var onAssetInserted: ((_ assetID: String, _ fileURL: URL, _ kind: AssetKind) -> Void)?

  init(
    location: BaseLocation,
    dbPool: DatabasePool,
    importers: [AssetImporter] = [FileAssetImporter(), URLAssetImporter()],
    fileManager: FileManager = .default
  ) {
    self.location = location
    self.dbPool = dbPool
    self.importers = importers
    self.fileManager = fileManager
  }

  func setOnAssetInserted(_ handler: @escaping (String, URL, AssetKind) -> Void) {
    self.onAssetInserted = handler
  }

  func ingest(_ request: AssetImportRequest) async throws -> AssetIngestOutcome {
    guard let importer = importers.first(where: { $0.canHandle(request) }) else {
      throw AssetImportError.noImporter(request)
    }

    let importsDir = location.directory(.imports)
    let staged = try await importer.stage(request, importsDirectory: importsDir)
    defer { try? fileManager.removeItem(at: staged.stagedURL) }

    // An importer (e.g. the web importer) may have discovered provenance.
    var request = request
    if let discovered = staged.discoveredProvenance {
      request.provenance = discovered
    }

    let probe = try await AssetProbe.probe(fileAt: staged.stagedURL, fileManager: fileManager)

    if let existing = try findDuplicate(sha256: probe.sha256) {
      logger.info("Skipping duplicate import (sha match \(existing, privacy: .public))")
      return .duplicate(existingAssetID: existing)
    }

    let assetID = ULID.assetID()
    let ext = staged.stagedURL.pathExtension.lowercased()
    let subdir = probe.kind.storageSubdirectory
    let destURL = location.directory(subdir)
      .appendingPathComponent(assetID)
      .appendingPathExtension(ext.isEmpty ? "bin" : ext)

    do {
      try fileManager.copyItem(at: staged.stagedURL, to: destURL)
    } catch {
      throw AssetIngestError.adoptFailed(error)
    }

    let asset = Asset.make(
      id: assetID,
      kind: probe.kind,
      storedRelativePath: location.relativePath(for: destURL),
      originalFileName: staged.originalFileName,
      probe: probe,
      request: request
    )

    do {
      try persist(asset)
    } catch {
      try? fileManager.removeItem(at: destURL)
      throw AssetIngestError.databaseWriteFailed(error)
    }

    logger.info("Ingested \(assetID, privacy: .public) (\(probe.kind.rawValue, privacy: .public))")
    onAssetInserted?(assetID, destURL, probe.kind)
    return .inserted(assetID: assetID)
  }

  // Synchronous DB helpers. Kept out of the `async` `ingest` body so overload
  // resolution picks GRDB's synchronous `DatabasePool` API (the pool is
  // thread-safe on its own).

  private func persist(_ asset: Asset) throws {
    try dbPool.write { db in
      try asset.insert(db)
      try AssetAIMetadata.pending(assetID: asset.id).insert(db)
    }
  }

  private func findDuplicate(sha256: String) throws -> String? {
    try dbPool.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT id FROM \(Asset.databaseTableName) WHERE fileHashSHA256 = ? AND deletedAt IS NULL LIMIT 1",
        arguments: [sha256]
      )
    }
  }
}
