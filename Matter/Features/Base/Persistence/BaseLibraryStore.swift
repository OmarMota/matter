//
//  BaseLibraryStore.swift
//  Matter
//
//  The Base's public surface for the UI. Owns the Base DatabasePool, publishes
//  a live list of assets via ValueObservation, and is the ONE place that
//  writes across the three metadata tables while keeping their ownership rules
//  (§6). Mirrors CaptureHistoryStore.
//

import AppKit
import Combine
import Foundation
import GRDB
import os.log

private let logger = Logger(subsystem: "Matter", category: "BaseLibraryStore")

@MainActor
final class BaseLibraryStore: ObservableObject {

  /// App-wide instance. Opening the Base can fail (missing folder, unreadable
  /// database); when it does, `loadError` is set and the store is inert rather
  /// than absent, so the gallery can show the reason.
  static let shared = BaseLibraryStore()

  @Published private(set) var items: [AssetListItem] = []
  @Published private(set) var collections: [CollectionSummary] = []
  /// collectionID → the asset ids it contains. Personal-scale, kept in memory
  /// so the gallery can filter reactively.
  @Published private(set) var membership: [String: Set<String>] = [:]
  @Published private(set) var isReady = false
  @Published private(set) var loadError: String?

  private(set) var location: BaseLocation?
  private var database: BaseDatabase?
  private var pipeline: AssetIngestPipeline?
  private let annotators: [AssetAIAnnotator]
  private var observationCancellable: AnyDatabaseCancellable?

  private var dbPool: DatabasePool? { database?.dbPool }

  init(location: BaseLocation? = nil, annotators: [AssetAIAnnotator]? = nil) {
    self.annotators = annotators ?? Self.defaultAnnotators()
    open(location: location)
  }

  /// Deterministic Vision OCR always; the local VLM (title/summary/tags) when a
  /// model is installed and AI understanding is enabled. Run as independent
  /// jobs so the fast one (OCR, ~0.2s) lands immediately and the slow one
  /// (VLM, ~20s) fills in later without blocking it (§20). Both are behind the
  /// same `AssetAIAnnotator` boundary — swapping in the XPC service later is
  /// local to `AIModelManager.makeEngine()` (docs/MATTER_AI_WORKER.md).
  static func defaultAnnotators() -> [AssetAIAnnotator] {
    [
      VisionOCRAssetAnnotator(),
      DocumentTextAssetAnnotator(),
      VLMAssetAnnotator(engine: AIModelManager.shared.makeEngine()),
    ]
  }

  /// (Re)open the Base at the given location, or the user's current choice.
  func open(location explicit: BaseLocation? = nil) {
    observationCancellable = nil
    isReady = false
    loadError = nil
    do {
      let resolved = try explicit ?? BaseLocation.current()
      let db = try BaseDatabase(location: resolved)
      let pipeline = AssetIngestPipeline(location: resolved, dbPool: db.dbPool)
      pipeline.onAssetInserted = { [weak self] assetID, fileURL, kind in
        Task { @MainActor in
          self?.generateThumbnail(assetID: assetID, fileURL: fileURL, kind: kind)
          self?.annotateAsset(assetID: assetID, fileURL: fileURL, kind: kind)
        }
      }
      self.location = resolved
      self.database = db
      self.pipeline = pipeline
      self.isReady = true
      startObservation()
      refresh()
    } catch {
      logger.error("Base unavailable: \(error.localizedDescription, privacy: .public)")
      self.loadError = error.localizedDescription
      self.database = nil
      self.pipeline = nil
      self.items = []
    }
  }

  private func generateThumbnail(assetID: String, fileURL: URL, kind: AssetKind) {
    guard let location else { return }
    Task.detached(priority: .utility) {
      let relPath = await AssetThumbnailService.generate(
        for: assetID, fileURL: fileURL, kind: kind, location: location
      )
      guard let relPath else { return }
      await MainActor.run { try? self.setThumbnailRelativePath(id: assetID, relPath) }
    }
  }

  /// Re-runs AI annotation for one asset on demand — the "Analyze with AI"
  /// button for content imported before the AI worker existed, or whose
  /// previous run failed/never completed.
  func runAIAnnotation(id: String) throws {
    guard let location else { throw BaseUnavailableError() }
    guard let asset = try requirePool().read({ db in try Asset.fetchOne(db, key: id) }) else { return }
    annotateAsset(assetID: id, fileURL: location.url(forRelativePath: asset.storedRelativePath), kind: asset.kind)
  }

  /// Run each AI annotator as its own job and merge results into the asset's AI
  /// row as they arrive. Best-effort — a failure leaves the asset intact.
  private func annotateAsset(assetID: String, fileURL: URL, kind: AssetKind) {
    guard !annotators.isEmpty else { return }
    markAnnotationRunning(assetID: assetID)
    for annotator in annotators {
      Task { [weak self] in
        do {
          if let annotation = try await annotator.annotate(assetID: assetID, fileURL: fileURL, kind: kind) {
            try self?.applyAIAnnotation(id: assetID, annotation)
          }
        } catch {
          self?.markAnnotationStatus(assetID: assetID, .failed, error: error.localizedDescription)
        }
      }
    }
  }

  private func markAnnotationRunning(assetID: String) {
    markAnnotationStatus(assetID: assetID, .running)
  }

  private func markAnnotationStatus(assetID: String, _ status: AssetAIStatus, error: String? = nil) {
    guard let dbPool else { return }
    try? dbPool.write { db in
      var record = try AssetAIMetadata.fetchOne(db, key: assetID) ?? .pending(assetID: assetID)
      record.status = status
      record.errorMessage = error
      try record.save(db)
    }
    // So a detail sheet already open (watching store.items) picks up the
    // "running" state right away instead of only when the result lands.
    refresh()
  }

  // MARK: - Observation

  private struct ListRow: FetchableRecord, Decodable {
    var id: String
    var kind: String
    var thumbnailRelativePath: String?
    var storedRelativePath: String
    var originalFileName: String
    var aiTitle: String?
    var customTitle: String?
    var isFavorite: Bool
    var isArchived: Bool
    var importedAt: Date
    var updatedAt: Date
    var pixelWidth: Int?
    var pixelHeight: Int?
    var sourceDomain: String?
    var sourceURLString: String?
    var sourceKind: String
    var sourceTitle: String?
    var byteSize: Int64
    var hasTags: Bool
    var searchBlob: String?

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
        storedRelativePath: storedRelativePath,
        effectiveTitle: title,
        isFavorite: isFavorite,
        isArchived: isArchived,
        importedAt: importedAt,
        updatedAt: updatedAt,
        pixelWidth: pixelWidth,
        pixelHeight: pixelHeight,
        sourceDomain: sourceDomain,
        sourceURLString: sourceURLString,
        isLinkPreview: sourceKind == AssetSourceKind.url.rawValue && (sourceTitle?.isEmpty == false),
        byteSize: byteSize,
        hasTags: hasTags,
        searchText: (searchBlob ?? "").lowercased()
      )
    }
  }

  private static let listSQL = """
    SELECT a.id, a.kind, a.thumbnailRelativePath, a.storedRelativePath, a.originalFileName,
           a.pixelWidth, a.pixelHeight, a.sourceDomain, a.sourceURLString, a.sourceKind, a.sourceTitle,
           a.byteSize,
           ai.title AS aiTitle,
           u.customTitle AS customTitle,
           COALESCE(u.isFavorite, 0) AS isFavorite,
           COALESCE(u.isArchived, 0) AS isArchived,
           (ai.tagsJSON IS NOT NULL OR u.manualTagsJSON IS NOT NULL) AS hasTags,
           a.importedAt, a.updatedAt,
           COALESCE(u.customTitle,'') || ' ' || COALESCE(ai.title,'') || ' ' ||
           COALESCE(ai.summary,'') || ' ' || COALESCE(ai.ocrRawText,'') || ' ' ||
           COALESCE(ai.tagsJSON,'') || ' ' || COALESCE(u.manualTagsJSON,'') || ' ' ||
           COALESCE(a.sourceDomain,'') || ' ' || COALESCE(a.sourceTitle,'') || ' ' ||
           COALESCE(u.notes,'') || ' ' || a.originalFileName AS searchBlob
    FROM \(Asset.databaseTableName) a
    LEFT JOIN \(AssetAIMetadata.databaseTableName) ai ON ai.assetID = a.id
    LEFT JOIN \(AssetUserMetadata.databaseTableName) u ON u.assetID = a.id
    WHERE a.deletedAt IS NULL
    ORDER BY a.importedAt DESC
    """

  struct BaseUnavailableError: LocalizedError {
    var errorDescription: String? { "The Base library is not available." }
  }

  private func requirePool() throws -> DatabasePool {
    guard let dbPool else { throw BaseUnavailableError() }
    return dbPool
  }

  private func startObservation() {
    guard let dbPool else { return }
    let sql = Self.listSQL
    let observation = ValueObservation.tracking { db in
      try ListRow.fetchAll(db, sql: sql)
    }
    // Picks up changes made from elsewhere (e.g. a future capture→Base bridge).
    // Writes made through this store also call refresh() so `items` is current
    // synchronously right after any mutating call, without waiting on the
    // observation to schedule.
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

  /// Re-read the asset list + collections now. Called after every write so
  /// callers (and the UI) see the change immediately.
  func refresh() {
    guard let dbPool else { return }
    do {
      let rows = try dbPool.read { db in try ListRow.fetchAll(db, sql: Self.listSQL) }
      items = rows.map(\.listItem)
      refreshCollections()
    } catch {
      logger.error("Base refresh failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func refreshCollections() {
    guard let dbPool else { return }
    do {
      let (summaries, map) = try dbPool.read { db -> ([CollectionSummary], [String: Set<String>]) in
        let cols = try Collection.order(Column("position"), Column("createdAt")).fetchAll(db)
        var map: [String: Set<String>] = [:]
        let members = try CollectionMember.fetchAll(db)
        for m in members { map[m.collectionID, default: []].insert(m.assetID) }
        let summaries = cols.map {
          CollectionSummary(id: $0.id, name: $0.name, count: map[$0.id]?.count ?? 0)
        }
        return (summaries, map)
      }
      collections = summaries
      membership = map
    } catch {
      logger.error("Base collections refresh failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Collections

  @discardableResult
  func createCollection(name: String) throws -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let id = try requirePool().write { db -> String in
      let next = (try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM \(Collection.databaseTableName)")) ?? 0
      let coll = Collection.make(name: trimmed.isEmpty ? "Untitled" : trimmed, position: next)
      try coll.insert(db)
      return coll.id
    }
    refreshCollections()
    return id
  }

  func renameCollection(id: String, to name: String) throws {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    try requirePool().write { db in
      guard var coll = try Collection.fetchOne(db, key: id) else { return }
      coll.name = trimmed
      coll.updatedAt = Date()
      try coll.update(db)
    }
    refreshCollections()
  }

  func deleteCollection(id: String) throws {
    try requirePool().write { db in _ = try Collection.deleteOne(db, key: id) }
    refreshCollections()
  }

  func setAsset(_ assetID: String, inCollection collectionID: String, _ member: Bool) throws {
    let now = Date()
    try requirePool().write { db in
      if member {
        try CollectionMember(collectionID: collectionID, assetID: assetID, addedAt: now)
          .insert(db, onConflict: .ignore)
      } else {
        try db.execute(
          sql: "DELETE FROM \(CollectionMember.databaseTableName) WHERE collectionID = ? AND assetID = ?",
          arguments: [collectionID, assetID]
        )
      }
    }
    refreshCollections()
  }

  /// Every tag in use on a live asset, with the assets carrying it.
  func assetsByTag() -> [String: [String]] {
    guard let pool = dbPool else { return [:] }
    let rows = (try? pool.read { db in
      try Row.fetchAll(db, sql: """
        SELECT t.tag AS tag, t.assetID AS assetID FROM assetTag t
        JOIN \(Asset.databaseTableName) a ON a.id = t.assetID
        WHERE a.deletedAt IS NULL
        """)
    }) ?? []
    var groups: [String: [String]] = [:]
    for row in rows { groups[row["tag"], default: []].append(row["assetID"]) }
    return groups
  }

  func collectionIDs(forAsset assetID: String) -> [String] {
    membership.compactMap { $0.value.contains(assetID) ? $0.key : nil }
  }

  // MARK: - Reads

  func assetDetail(id: String) throws -> AssetDetail? {
    try requirePool().read { db in
      guard let asset = try Asset.fetchOne(db, key: id) else { return nil }
      let ai = try AssetAIMetadata.fetchOne(db, key: id)
      let user = try AssetUserMetadata.fetchOne(db, key: id)
      return AssetDetail(asset: asset, ai: ai, user: user)
    }
  }

  func fileURL(for item: AssetListItem) throws -> URL? {
    guard let location else { throw BaseUnavailableError() }
    return try requirePool().read { db in
      try Asset.fetchOne(db, key: item.id).map { location.url(forRelativePath: $0.storedRelativePath) }
    }
  }

  // MARK: - Import

  @discardableResult
  func importFiles(_ urls: [URL], sourceKind: AssetSourceKind = .file) async -> [Result<AssetIngestOutcome, Error>] {
    await ingest(urls.map { .file($0, sourceKind: sourceKind) })
  }

  /// Adopt a capture that already lives in the app's capture history into the
  /// Base. `captureType` picks the provenance (§9).
  @discardableResult
  func importCapture(fileURL: URL, captureType: CaptureHistoryType) async -> Result<AssetIngestOutcome, Error> {
    let sourceKind: AssetSourceKind = captureType == .screenshot ? .screenshot : .recording
    return await ingest([.file(fileURL, sourceKind: sourceKind)]).first
      ?? .failure(BaseUnavailableError())
  }

  /// Save media from a web URL — direct media, or a page's Open Graph image
  /// with its title/domain kept as provenance (§9).
  @discardableResult
  func importURL(_ url: URL) async -> Result<AssetIngestOutcome, Error> {
    await ingest([.web(url)]).first ?? .failure(BaseUnavailableError())
  }

  /// Import an image or web URL sitting on the pasteboard (⌘V in the gallery).
  func importFromPasteboard(_ pasteboard: NSPasteboard = .general) async -> Result<AssetIngestOutcome, Error>? {
    // A file promise / file URL first…
    if let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
       let url = urls.first, url.isFileURL {
      return await ingest([.file(url, sourceKind: .clipboard)]).first
    }
    // …then a web URL as text…
    if let string = pasteboard.string(forType: .string),
       let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
       let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
      return await ingest([.web(url)]).first
    }
    // …then raw image data.
    let candidates: [(NSPasteboard.PasteboardType, String)] = [
      (.png, "png"), (.tiff, "tiff"),
      (NSPasteboard.PasteboardType("public.jpeg"), "jpg"),
      (NSPasteboard.PasteboardType("com.compuserve.gif"), "gif"),
    ]
    for (type, ext) in candidates {
      guard let data = pasteboard.data(forType: type) else { continue }
      let name = "Pasted \(Self.timestamp).\(ext)"
      return await ingest([
        AssetImportRequest(source: .data(data, fileExtension: ext, suggestedName: name), sourceKind: .clipboard)
      ]).first
    }
    return nil
  }

  private func ingest(_ requests: [AssetImportRequest]) async -> [Result<AssetIngestOutcome, Error>] {
    var results: [Result<AssetIngestOutcome, Error>] = []
    for request in requests {
      do {
        guard let pipeline else { throw BaseUnavailableError() }
        results.append(.success(try await pipeline.ingest(request)))
      } catch {
        logger.error("Import failed: \(error.localizedDescription, privacy: .public)")
        results.append(.failure(error))
      }
    }
    refresh()
    return results
  }

  private static var timestamp: String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return f.string(from: Date())
  }

  // MARK: - User metadata (only ever from a user action)

  func setUserMetadata(id: String, _ edit: AssetUserMetadataEdit) throws {
    let now = Date()
    try requirePool().write { db in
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
    refresh()
  }

  func setFavorite(id: String, _ value: Bool) throws {
    try mutateUser(id: id) { $0.isFavorite = value }
  }

  func setArchived(id: String, _ value: Bool) throws {
    try mutateUser(id: id) { $0.isArchived = value }
  }

  private func mutateUser(id: String, _ change: (inout AssetUserMetadata) -> Void) throws {
    let now = Date()
    try requirePool().write { db in
      var record = try AssetUserMetadata.fetchOne(db, key: id) ?? .empty(assetID: id, now: now)
      change(&record)
      record.updatedAt = now
      try record.save(db)
    }
    refresh()
  }

  // MARK: - AI metadata (only ever from the annotator boundary)

  func applyAIAnnotation(id: String, _ annotation: AIAnnotation) throws {
    let now = Date()
    try requirePool().write { db in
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
    refresh()
    if let title = annotation.title, !title.isEmpty {
      NotificationCenter.default.post(name: .baseAssetTitled, object: nil, userInfo: ["assetID": id, "title": title])
    }
  }

  // MARK: - Delete / archive

  /// Soft delete (tombstone) by default; `hard` also removes the media + thumbnail.
  func delete(id: String, hard: Bool) throws {
    guard let location else { throw BaseUnavailableError() }
    let now = Date()
    let removedFileURLs: [URL] = try requirePool().write { db in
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
    refresh()
  }

  func setThumbnailRelativePath(id: String, _ path: String?) throws {
    try requirePool().write { db in
      guard var asset = try Asset.fetchOne(db, key: id) else { return }
      asset.thumbnailRelativePath = path
      asset.updatedAt = Date()
      try asset.update(db)
    }
    refresh()
  }

  // MARK: - File replaced in place

  /// Re-reads an asset after its file was rewritten outside the Base (the video
  /// editor's Replace). Keeps the asset id; `newURL` differs from `originalURL`
  /// when the container changed (asset_….mov → asset_….mp4). Returns the asset
  /// id, or nil when `originalURL` isn't a Base asset or the file can't be read.
  @discardableResult
  func refreshReplacedFile(originalURL: URL, newURL: URL) async -> String? {
    guard let location, let dbPool else { return nil }
    let relativePath = location.relativePath(for: originalURL)
    guard location.url(forRelativePath: relativePath).standardizedFileURL == originalURL.standardizedFileURL,
          let asset = try? Self.asset(storedAt: relativePath, in: dbPool)
    else { return nil }

    let probe: AssetProbeResult
    do {
      probe = try await AssetProbe.probe(fileAt: newURL)
    } catch {
      logger.error("Replaced file unreadable for \(asset.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }

    var updated = asset
    updated.kind = probe.kind
    updated.storedRelativePath = location.relativePath(for: newURL)
    if newURL.pathExtension != originalURL.pathExtension {
      updated.originalFileName = (asset.originalFileName as NSString).deletingPathExtension
        + "." + newURL.pathExtension
    }
    updated.fileHashSHA256 = probe.sha256
    updated.perceptualHash = probe.perceptualHash
    updated.byteSize = probe.byteSize
    updated.pixelWidth = probe.pixelWidth
    updated.pixelHeight = probe.pixelHeight
    updated.durationSeconds = probe.durationSeconds
    updated.frameRate = probe.frameRate
    updated.dominantColorsJSON = probe.dominantColorsJSON
    // The old thumbnail shows the old cut; the Wall shows a placeholder until
    // the new one lands.
    updated.thumbnailRelativePath = nil
    updated.updatedAt = Date()

    do {
      try Self.save(updated, in: dbPool)
    } catch {
      logger.error("Could not update replaced asset \(asset.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
    AssetThumbnailService.deleteThumbnail(for: asset.id, location: location)
    refresh()

    // Same follow-up work as a fresh import.
    generateThumbnail(assetID: asset.id, fileURL: newURL, kind: probe.kind)
    annotateAsset(assetID: asset.id, fileURL: newURL, kind: probe.kind)
    logger.info("Refreshed \(asset.id, privacy: .public) after its file was replaced")
    return asset.id
  }

  // Synchronous so overload resolution inside the `async` caller picks GRDB's
  // synchronous `DatabasePool` API (as in AssetIngestPipeline).

  private static func asset(storedAt relativePath: String, in dbPool: DatabasePool) throws -> Asset? {
    try dbPool.read { db in
      try Asset.filter(Column("storedRelativePath") == relativePath).fetchOne(db)
    }
  }

  private static func save(_ asset: Asset, in dbPool: DatabasePool) throws {
    try dbPool.write { db in try asset.update(db) }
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
