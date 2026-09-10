//
//  CloudManager.swift
//  Matter
//
//  Matter is local-first: the Snapzy cloud-upload feature (Cloudflare R2 / S3 /
//  Google Drive) and its Services/Cloud module were removed. Nothing uploads
//  anywhere.
//
//  This is an inert stand-in so the remaining "upload" affordances (per-window
//  bottom bars, Quick Access swipe action, History context menu, config
//  round-trip) still compile. `isConfigured` is always false, so every one of
//  those affordances stays hidden/disabled; `upload` throws if ever reached.
//
//  TODO(matter): delete the cloud UI/menu/deep-link/config code, then this file.
//

import Combine
import Foundation

enum CloudProviderType: String, CaseIterable, Equatable {
  case awsS3 = "aws_s3"
  case cloudflareR2 = "cloudflare_r2"
  case googleDrive = "google_drive"
}

enum CloudExpireTime: String, CaseIterable, Equatable {
  case never
  case hour1 = "1h"
  case day1 = "1d"
  case day7 = "7d"
  case day30 = "30d"
}

struct CloudUploadResult: Equatable {
  var publicURL: URL
  var key: String
}

struct CloudUnavailableError: LocalizedError {
  var errorDescription: String? { "Matter does not upload to the cloud." }
}

enum CloudError: LocalizedError {
  case unavailable
  case fileNotFound(URL)

  var errorDescription: String? {
    switch self {
    case .unavailable: return "Matter does not upload to the cloud."
    case let .fileNotFound(url): return "\(url.lastPathComponent) could not be found."
    }
  }
}

@MainActor
final class CloudManager: ObservableObject {
  static let shared = CloudManager()

  /// Always false — there is no cloud provider. Callers gate their UI on this.
  let isConfigured = false

  private init() {}

  func upload(fileURL: URL, existingKey: String? = nil) async throws -> CloudUploadResult {
    throw CloudUnavailableError()
  }

  func deleteByKey(key: String) async throws {
    // no-op: nothing was ever uploaded
  }

  func clearConfiguration() {}

  func reloadStateFromDefaults() {}
}
