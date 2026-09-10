//
//  Collection.swift
//  Matter
//
//  A named board of assets (§7). Membership is many-to-many; deleting a
//  collection or an asset cascades to `collectionMember`.
//

import Foundation
import GRDB

struct Collection: Identifiable, Codable, Equatable, FetchableRecord, PersistableRecord {
  static let databaseTableName = "collection"

  let id: String                 // coll_<ULID>
  var name: String
  var position: Int
  var createdAt: Date
  var updatedAt: Date

  static func make(name: String, position: Int, now: Date = Date()) -> Collection {
    Collection(
      id: "coll_" + ULID.generate(date: now),
      name: name,
      position: position,
      createdAt: now,
      updatedAt: now
    )
  }
}

struct CollectionMember: Codable, Equatable, FetchableRecord, PersistableRecord {
  static let databaseTableName = "collectionMember"

  var collectionID: String
  var assetID: String
  var addedAt: Date
}

/// Lightweight projection for the gallery sidebar.
struct CollectionSummary: Identifiable, Equatable {
  let id: String
  let name: String
  let count: Int
}
