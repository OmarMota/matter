//
//  BaseCollectionSuggestions.swift
//  Matter
//
//  Suggested collections, built from the tags the model (and the user) put
//  on assets. A suggestion is only worth showing when it groups enough items
//  to be a real folder, but not so many that it says nothing (a tag on most
//  of the library, like "screenshot", is noise). Near-identical tags
//  ("dashboard" / "dashboards") are merged. Suggestions that match an
//  existing collection's name, or that the user dismissed, are not shown.
//  Accepting one turns it into an ordinary collection the user owns.
//

import Foundation

struct CollectionSuggestion: Equatable, Encodable {
  let key: String
  let name: String
  let assetIDs: [String]
  var count: Int { assetIDs.count }

  enum CodingKeys: String, CodingKey { case key, name, assetIDs, count }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(key, forKey: .key)
    try c.encode(name, forKey: .name)
    try c.encode(assetIDs, forKey: .assetIDs)
    try c.encode(count, forKey: .count)
  }
}

enum CollectionSuggester {
  static let minimumItems = 3
  static let maximumShareOfLibrary = 0.6
  static let maximumSuggestions = 8

  static func suggestions(
    tagGroups: [String: [String]],
    libraryCount: Int,
    existingCollectionNames: [String],
    dismissedKeys: Set<String>
  ) -> [CollectionSuggestion] {
    // Merge tags that only differ by case, spacing or a plural "s".
    var merged: [String: (label: String, ids: Set<String>)] = [:]
    for (tag, ids) in tagGroups {
      let key = normalizedKey(tag)
      guard !key.isEmpty else { continue }
      var entry = merged[key] ?? (label: tag, ids: [])
      if tag.count < entry.label.count { entry.label = tag }  // prefer the shorter spelling
      entry.ids.formUnion(ids)
      merged[key] = entry
    }

    let taken = Set(existingCollectionNames.map(normalizedKey))
    let ceiling = max(minimumItems, Int(Double(libraryCount) * maximumShareOfLibrary))
    return merged
      .filter { key, entry in
        entry.ids.count >= minimumItems && entry.ids.count <= ceiling
          && !taken.contains(key) && !dismissedKeys.contains(key)
      }
      .map { key, entry in
        CollectionSuggestion(key: key, name: displayName(entry.label), assetIDs: entry.ids.sorted())
      }
      .sorted { ($0.count, $1.name) > ($1.count, $0.name) }
      .prefix(maximumSuggestions)
      .map { $0 }
  }

  static func normalizedKey(_ tag: String) -> String {
    var key = tag.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
      .lowercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    if key.count > 3, key.hasSuffix("s"), !key.hasSuffix("ss") { key.removeLast() }
    return key
  }

  static func displayName(_ tag: String) -> String {
    let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
  }
}

@MainActor
extension BaseLibraryStore {
  private static let dismissedSuggestionsKey = "base.dismissedCollectionSuggestions"

  var dismissedSuggestionKeys: Set<String> {
    Set(UserDefaults.standard.stringArray(forKey: Self.dismissedSuggestionsKey) ?? [])
  }

  func collectionSuggestions() -> [CollectionSuggestion] {
    let live = Set(items.filter { !$0.isArchived }.map(\.id))
    let groups = assetsByTag().mapValues { $0.filter(live.contains) }
    return CollectionSuggester.suggestions(
      tagGroups: groups,
      libraryCount: live.count,
      existingCollectionNames: collections.map(\.name),
      dismissedKeys: dismissedSuggestionKeys
    )
  }

  /// Turns a suggestion into a real collection (optionally renamed) and fills it.
  @discardableResult
  func acceptCollectionSuggestion(key: String, name: String? = nil) throws -> String? {
    guard let suggestion = collectionSuggestions().first(where: { $0.key == key }) else { return nil }
    let id = try createCollection(name: name?.isEmpty == false ? name! : suggestion.name)
    for assetID in suggestion.assetIDs { try setAsset(assetID, inCollection: id, true) }
    return id
  }

  func dismissCollectionSuggestion(key: String) {
    var keys = dismissedSuggestionKeys
    keys.insert(key)
    UserDefaults.standard.set(keys.sorted(), forKey: Self.dismissedSuggestionsKey)
  }
}
