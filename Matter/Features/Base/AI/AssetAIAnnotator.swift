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
import PDFKit
import AppKit
import ImageIO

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

/// Deterministic OCR via the existing Apple Vision pipeline (`OCRService`).
/// Fills `AssetAIMetadata.ocrRawText` for images. Not an LLM — this is the
/// "OCR where Apple Vision is sufficient" deterministic operation of §5.
struct VisionOCRAssetAnnotator: AssetAIAnnotator {
  func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation? {
    guard kind == .image else { return nil }
    guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }

    let text: String
    do {
      text = try await OCRService.shared.recognizeText(from: cgImage, contentType: .interfaceText)
    } catch {
      // "No text found" and friends are not failures for a library asset.
      return nil
    }

    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return AIAnnotation(ocrRawText: trimmed, modelIdentifier: "apple.vision.ocr")
  }
}

/// Deterministic text extraction for documents, so a PDF or Word file is
/// searchable by its contents just like OCR makes screenshots searchable.
/// PDFKit for PDFs; AppKit's attributed-string readers for Word, RTF,
/// OpenDocument and plain text. Other formats (iWork, Office slides/sheets)
/// stay searchable by name only.
struct DocumentTextAssetAnnotator: AssetAIAnnotator {
  static let maxCharacters = 20_000

  func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation? {
    guard kind == .document else { return nil }
    let text = Self.extractText(from: fileURL)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !text.isEmpty else { return nil }
    return AIAnnotation(ocrRawText: String(text.prefix(Self.maxCharacters)), modelIdentifier: "document.text")
  }

  static func extractText(from url: URL) -> String? {
    if url.pathExtension.lowercased() == "pdf" {
      return PDFDocument(url: url)?.string
    }
    return try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string
  }
}
