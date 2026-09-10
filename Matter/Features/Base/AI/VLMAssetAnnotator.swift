//
//  VLMAssetAnnotator.swift
//  Matter
//
//  Turns a VLMEngine reply into an AIAnnotation. Prompt building + JSON parsing
//  + validation live in VLMAnnotationContract; this is the glue that the Base's
//  AssetAIAnnotator boundary sees.
//

import Foundation
import ImageIO

struct VLMAssetAnnotator: AssetAIAnnotator {
  let engine: VLMEngine
  let modelIdentifier: String

  init(engine: VLMEngine, modelIdentifier: String = "qwen3-vl-4b-instruct-mlx-4bit") {
    self.engine = engine
    self.modelIdentifier = modelIdentifier
  }

  func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation? {
    guard kind == .image || kind == .gif else { return nil }
    guard await engine.isAvailable else { return nil }

    // First frame only for a GIF; images pass through.
    let inputURL = fileURL

    let prompt = VLMPrompt(
      imageURL: inputURL,
      system: VLMAnnotationContract.systemPrompt,
      user: VLMAnnotationContract.userPrompt(ocrText: nil)
    )

    let raw = try await engine.generate(prompt)
    guard let structured = VLMAnnotationContract.parse(raw) else {
      throw VLMEngineError.inferenceFailed("model reply was not valid JSON")
    }

    return AIAnnotation(
      title: structured.title,
      summary: structured.summary,
      visualDescription: structured.visualDescription,
      detectedSubject: structured.detectedSubject,
      designStyle: structured.designStyle,
      usefulnessNote: structured.usefulnessNote,
      tags: structured.tags ?? [],
      visualCategories: structured.visualCategories ?? [],
      modelIdentifier: modelIdentifier
    )
  }
}

/// Runs several annotators and merges their results (§6: additive). Used to
/// combine deterministic Vision OCR with the VLM's semantic fields.
struct CompositeAssetAnnotator: AssetAIAnnotator {
  let annotators: [AssetAIAnnotator]

  init(_ annotators: [AssetAIAnnotator]) {
    self.annotators = annotators
  }

  func annotate(assetID: String, fileURL: URL, kind: AssetKind) async throws -> AIAnnotation? {
    var merged: AIAnnotation?
    for annotator in annotators {
      // One annotator failing must not lose another's result.
      let piece = try? await annotator.annotate(assetID: assetID, fileURL: fileURL, kind: kind)
      guard let piece else { continue }
      merged = merged.map { Self.merge($0, piece) } ?? piece
    }
    return merged
  }

  static func merge(_ base: AIAnnotation, _ addition: AIAnnotation) -> AIAnnotation {
    var out = base
    out.title = out.title ?? addition.title
    out.summary = out.summary ?? addition.summary
    out.visualDescription = out.visualDescription ?? addition.visualDescription
    out.detectedSubject = out.detectedSubject ?? addition.detectedSubject
    out.designStyle = out.designStyle ?? addition.designStyle
    out.usefulnessNote = out.usefulnessNote ?? addition.usefulnessNote
    out.ocrRawText = out.ocrRawText ?? addition.ocrRawText
    out.ocrInterpretation = out.ocrInterpretation ?? addition.ocrInterpretation
    if out.tags.isEmpty { out.tags = addition.tags }
    if out.visualCategories.isEmpty { out.visualCategories = addition.visualCategories }
    out.modelIdentifier = out.modelIdentifier ?? addition.modelIdentifier
    return out
  }
}
