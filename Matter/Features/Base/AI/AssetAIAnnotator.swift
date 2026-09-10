//
//  AssetAIAnnotator.swift
//  Matter
//
//  The service boundary for AI understanding (§4, §5, §19). Everything AI stays
//  behind this protocol so the rest of the Base never depends on the model,
//  MLX, or the XPC service directly.
//
//  V1 ships:
//    • VisionOCRAssetAnnotator — deterministic Apple Vision OCR only, fills
//      AssetAIMetadata.ocrRawText. Not an LLM.
//    • NoopAIAnnotator          — used when even OCR is disabled.
//
//  Later: XPCAIAnnotator talks to CreativeAIAnnotationService.xpc running
//  Qwen3-VL-4B-Instruct-MLX-4bit, and returns a structured
//  AssetAIMetadata (title/summary/tags/categories) — never prose to parse (§5).
//

import Foundation

/// What an annotator produces. All fields optional and additive; the store
/// merges this into the `assetAIMetadata` row without touching user data.
struct AIAnnotation: Equatable {
  var title: String?
  var summary: String?
  var visualDescription: String?
  var detectedSubject: String?
  var designStyle: String?
  var usefulnessNote: String?
  var ocrRawText: String?
  var ocrInterpretation: String?
  var tags: [String] = []
  var visualCategories: [String] = []
  var modelIdentifier: String?
}

protocol AssetAIAnnotator: Sendable {
  /// Analyse the media at `fileURL` (kind given for routing). Throwing or
  /// returning nil must leave the asset fully usable (§25).
  func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation?
}

/// No AI at all.
struct NoopAIAnnotator: AssetAIAnnotator {
  func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation? {
    nil
  }
}

/// Deterministic OCR via the existing Vision pipeline. Wired in the next slice
/// once `VisionOCRProvider`'s call shape is adapted; kept as an explicit type
/// now so the pipeline already routes through the boundary.
struct VisionOCRAssetAnnotator: AssetAIAnnotator {
  func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation? {
    guard kind == .image else { return nil }
    // TODO(base-slice-7): call VisionOCRProvider on fileURL and set ocrRawText.
    return nil
  }
}
