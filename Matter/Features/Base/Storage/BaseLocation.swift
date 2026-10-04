//
//  BaseLocation.swift
//  Matter
//
//  Resolves and creates the on-disk Base folder tree. The user chooses where
//  the Base lives (§8 of the project prompt); the choice is persisted as a
//  security-scoped bookmark so it survives relaunch and sandboxing.
//
//  Layout:
//    <root>/Assets  Recordings  Documents  Imports  Exports  Thumbnails  Database/library.sqlite
//

import Foundation
import os.log

private let logger = Logger(subsystem: "Matter", category: "BaseLocation")

enum BaseSubdirectory: String, CaseIterable {
  case assets = "Assets"
  case recordings = "Recordings"
  case documents = "Documents"
  case imports = "Imports"
  case exports = "Exports"
  case thumbnails = "Thumbnails"
  case database = "Database"
}

enum BaseLocationError: LocalizedError {
  case cannotResolveDefaultRoot
  case directoryCreationFailed(URL, Error)
  case bookmarkStale(URL)

  var errorDescription: String? {
    switch self {
    case .cannotResolveDefaultRoot:
      return "Could not resolve a default location for the Base."
    case let .directoryCreationFailed(url, error):
      return "Could not create \(url.path): \(error.localizedDescription)"
    case let .bookmarkStale(url):
      return "The saved Base location (\(url.path)) is no longer reachable."
    }
  }
}

struct BaseLocation {
  let root: URL

  static let bookmarkDefaultsKey = "matterBaseBookmark"
  static let databaseFileName = "library.sqlite"

  // MARK: - Resolution

  /// The Base the app should use: the user's saved choice, or the default
  /// `~/Matter/Base`. Creates the folder tree if needed.
  static func current(
    defaults: UserDefaults = .standard,
    fileManager: FileManager = .default
  ) throws -> BaseLocation {
    if let saved = try? resolveSavedRoot(defaults: defaults) {
        let location = BaseLocation(root: saved)
        try location.ensureDirectoryTree(fileManager: fileManager)
        return location
    }

    let fallback = try defaultRoot(fileManager: fileManager)
    let location = BaseLocation(root: fallback)
    try location.ensureDirectoryTree(fileManager: fileManager)
    return location
  }

  static func defaultRoot(fileManager: FileManager = .default) throws -> URL {
    let home = fileManager.homeDirectoryForCurrentUser
    return home
      .appendingPathComponent("Matter", isDirectory: true)
      .appendingPathComponent("Base", isDirectory: true)
  }

  /// Persist a user-picked folder as the Base root.
  static func setRoot(_ url: URL, defaults: UserDefaults = .standard) throws {
    let bookmark = try url.bookmarkData(
      options: [.withSecurityScope],
      includingResourceValuesForKeys: nil,
      relativeTo: nil
    )
    defaults.set(bookmark, forKey: bookmarkDefaultsKey)
  }

  private static func resolveSavedRoot(defaults: UserDefaults) throws -> URL {
    guard let bookmark = defaults.data(forKey: bookmarkDefaultsKey) else {
      throw BaseLocationError.cannotResolveDefaultRoot
    }
    var isStale = false
    let url = try URL(
      resolvingBookmarkData: bookmark,
      options: [.withSecurityScope],
      relativeTo: nil,
      bookmarkDataIsStale: &isStale
    )
    if isStale { throw BaseLocationError.bookmarkStale(url) }
    return url
  }

  // MARK: - Paths

  func directory(_ sub: BaseSubdirectory) -> URL {
    root.appendingPathComponent(sub.rawValue, isDirectory: true)
  }

  var databaseURL: URL {
    directory(.database).appendingPathComponent(Self.databaseFileName)
  }

  /// Absolute URL for a path that was stored relative to the Base root.
  func url(forRelativePath relativePath: String) -> URL {
    root.appendingPathComponent(relativePath)
  }

  /// The path to store in SQLite for an absolute URL inside the Base.
  func relativePath(for url: URL) -> String {
    let rootComponents = root.standardizedFileURL.pathComponents
    let urlComponents = url.standardizedFileURL.pathComponents
    guard urlComponents.count > rootComponents.count,
          Array(urlComponents.prefix(rootComponents.count)) == rootComponents
    else {
      return url.lastPathComponent
    }
    return urlComponents.dropFirst(rootComponents.count).joined(separator: "/")
  }

  // MARK: - Setup

  func ensureDirectoryTree(fileManager: FileManager = .default) throws {
    for sub in BaseSubdirectory.allCases {
      let dir = directory(sub)
      do {
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
      } catch {
        logger.error("Failed to create \(dir.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        throw BaseLocationError.directoryCreationFailed(dir, error)
      }
    }
  }
}
