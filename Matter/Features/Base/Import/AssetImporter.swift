//
//  AssetImporter.swift
//  Matter
//
//  An importer turns an `AssetImportRequest` into a `StagedAsset` sitting in
//  `<Base>/Imports/`. It does NOT touch the database or the canonical folders —
//  that is `AssetIngestPipeline`'s job. Keep importers small and composable
//  (§26): one per source.
//

import Foundation
import UniformTypeIdentifiers

protocol AssetImporter: Sendable {
  func canHandle(_ request: AssetImportRequest) -> Bool
  /// Copy the source into `importsDirectory` and return where it landed.
  func stage(_ request: AssetImportRequest, importsDirectory: URL) async throws -> StagedAsset
}

enum AssetImportError: LocalizedError {
  case noImporter(AssetImportRequest)
  case sourceMissing(URL)
  case stagingFailed(Error)

  var errorDescription: String? {
    switch self {
    case .noImporter: return "Nothing knows how to import this."
    case let .sourceMissing(url): return "\(url.lastPathComponent) no longer exists."
    case let .stagingFailed(error): return "Could not stage the import: \(error.localizedDescription)"
    }
  }
}

/// Local files: PNG, JPEG, HEIC, WebP, GIF, MP4, MOV (§9). Others are rejected
/// here rather than failing later in the probe.
struct FileAssetImporter: AssetImporter {
  static let acceptedExtensions: Set<String> = [
    "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "mp4", "mov", "m4v",
  ]

  func canHandle(_ request: AssetImportRequest) -> Bool {
    switch request.source {
    case let .fileURL(url):
      return Self.acceptedExtensions.contains(url.pathExtension.lowercased())
    case let .data(_, fileExtension, _):
      return Self.acceptedExtensions.contains(fileExtension.lowercased())
    case .webURL:
      return false
    }
  }

  func stage(_ request: AssetImportRequest, importsDirectory: URL) async throws -> StagedAsset {
    let fm = FileManager.default
    switch request.source {
    case let .fileURL(url):
      guard fm.fileExists(atPath: url.path) else { throw AssetImportError.sourceMissing(url) }
      let ext = url.pathExtension.lowercased()
      let dest = importsDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(ext.isEmpty ? "bin" : ext)
      do {
        try fm.copyItem(at: url, to: dest)
      } catch {
        throw AssetImportError.stagingFailed(error)
      }
      return StagedAsset(stagedURL: dest, originalFileName: url.lastPathComponent)

    case let .data(data, fileExtension, suggestedName):
      let ext = fileExtension.lowercased()
      let dest = importsDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(ext.isEmpty ? "bin" : ext)
      do {
        try data.write(to: dest, options: .atomic)
      } catch {
        throw AssetImportError.stagingFailed(error)
      }
      let name = suggestedName ?? "Pasted \(Self.timestamp()).\(ext)"
      return StagedAsset(stagedURL: dest, originalFileName: name)

    case .webURL:
      throw AssetImportError.noImporter(request)
    }
  }

  private static func timestamp() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return f.string(from: Date())
  }
}
