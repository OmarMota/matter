//
//  MatterConfigurationResult.swift
//  Matter
//
//  Import/export result models for TOML configuration.
//

import Foundation

enum MatterConfigurationIssueSeverity: Sendable {
  case warning
  case error
}

struct MatterConfigurationIssue: Identifiable, Sendable {
  let id = UUID()
  let severity: MatterConfigurationIssueSeverity
  let message: String
}

struct MatterConfigurationImportResult: Sendable {
  let appliedChangeCount: Int
  let issues: [MatterConfigurationIssue]

  var hasErrors: Bool {
    issues.contains { $0.severity == .error }
  }
}

enum MatterConfigurationSyncDecision: Equatable, Sendable {
  case alreadyCurrent
  case syncAutomatically
  case askBeforeReplacing
}

enum MatterConfigurationSyncStatus: Equatable, Sendable {
  case alreadyCurrent
  case synced
  case needsConfirmation
  case permissionRequired
}

struct MatterConfigurationSyncResult: Sendable {
  let status: MatterConfigurationSyncStatus
  let fileURL: URL
  let observedFileSignature: String?
  let exportedSettingsSignature: String?

  nonisolated init(
    status: MatterConfigurationSyncStatus,
    fileURL: URL,
    observedFileSignature: String? = nil,
    exportedSettingsSignature: String? = nil
  ) {
    self.status = status
    self.fileURL = fileURL
    self.observedFileSignature = observedFileSignature
    self.exportedSettingsSignature = exportedSettingsSignature
  }
}

enum MatterConfigurationSyncError: LocalizedError, Sendable {
  case fileChangedSinceConfirmation

  var errorDescription: String? {
    switch self {
    case .fileChangedSinceConfirmation:
      return "config.toml changed. Review it and try again."
    }
  }
}
