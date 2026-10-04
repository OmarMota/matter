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
  /// PDFs, Word/Pages, Keynote/PowerPoint, Numbers/Excel, RTF, plain text, EPUB.
  case document

  var systemIconName: String {
    switch self {
    case .image: return "photo"
    case .video: return "film"
    case .gif: return "photo.stack"
    case .document: return "doc.text"
    }
  }

  /// Canonical subdirectory (relative to the Base root) where originals of this
  /// kind are stored.
  var storageSubdirectory: BaseSubdirectory {
    switch self {
    case .image: return .assets
    case .video, .gif: return .recordings
    case .document: return .documents
    }
  }

  var carriesTimeline: Bool {
    self == .video || self == .gif
  }

  static func from(type: UTType) -> AssetKind? {
    if type.conforms(to: .gif) { return .gif }
    if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
    if type.conforms(to: .image) { return .image }
    if documentTypes.contains(where: { type.conforms(to: $0) }) { return .document }
    return nil
  }

  static let documentTypes: [UTType] = [
    .pdf, .rtf, .rtfd, .plainText, .epub, .presentation, .spreadsheet,
  ] + [
    "org.openxmlformats.wordprocessingml.document",  // .docx
    "com.microsoft.word.doc",
    "org.openxmlformats.presentationml.presentation",  // .pptx
    "org.openxmlformats.spreadsheetml.sheet",  // .xlsx
    "com.apple.iwork.pages.sffpages", "com.apple.iwork.pages.pages",
    "com.apple.iwork.keynote.sffkey", "com.apple.iwork.keynote.key",
    "com.apple.iwork.numbers.sffnumbers", "com.apple.iwork.numbers.numbers",
    "org.oasis-open.opendocument.text",
  ].compactMap { UTType($0) }
}
