//
//  AssetKind.swift
//  Matter
//
//  The coarse media class of a Base asset. Deterministic — derived from the
//  file's UTType at import (see AssetProbe), never from AI.
//

import Foundation
import UniformTypeIdentifiers

enum AssetKind: String, Codable, Equatable, CaseIterable, Sendable {
  case image
  case video
  case gif

  var systemIconName: String {
    switch self {
    case .image: return "photo"
    case .video: return "film"
    case .gif: return "photo.stack"
    }
  }

  /// Canonical subdirectory (relative to the Base root) where originals of this
  /// kind are stored.
  var storageSubdirectory: BaseSubdirectory {
    switch self {
    case .image: return .assets
    case .video, .gif: return .recordings
    }
  }

  var carriesTimeline: Bool {
    self == .video || self == .gif
  }

  static func from(type: UTType) -> AssetKind? {
    if type.conforms(to: .gif) { return .gif }
    if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
    if type.conforms(to: .image) { return .image }
    return nil
  }
}
