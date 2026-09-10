//
//  VLMEngine.swift
//  Matter
//
//  The narrow seam a local vision-language backend plugs into. Today Matter
//  ships only `UnavailableVLMEngine`; `MLXVLMEngine` (Qwen3-VL-4B-Instruct-
//  MLX-4bit via MLX Swift) drops in here once the packages + model are present
//  — see docs/MATTER_AI_WORKER.md. Later this call is marshalled over XPC to
//  `CreativeAIAnnotationService.xpc` (§19) without touching callers.
//

import Foundation

struct VLMPrompt {
  var imageURL: URL
  var system: String
  var user: String
}

enum VLMEngineError: LocalizedError {
  case modelNotInstalled
  case modelLoadFailed(String)
  case inferenceFailed(String)
  case disabled

  var errorDescription: String? {
    switch self {
    case .modelNotInstalled:
      return "The local vision model is not installed."
    case let .modelLoadFailed(detail):
      return "Could not load the local vision model: \(detail)"
    case let .inferenceFailed(detail):
      return "Local vision analysis failed: \(detail)"
    case .disabled:
      return "AI understanding is turned off."
    }
  }
}

protocol VLMEngine: Sendable {
  /// True when a real model is loaded and ready. Callers may skip work when false.
  var isAvailable: Bool { get async }

  /// Run the model and return its raw text reply (JSON, per VLMAnnotationContract).
  func generate(_ prompt: VLMPrompt) async throws -> String
}

/// The default: no local model wired in. Keeps the Base fully functional with
/// OCR-only annotation.
struct UnavailableVLMEngine: VLMEngine {
  var isAvailable: Bool { get async { false } }
  func generate(_ prompt: VLMPrompt) async throws -> String {
    throw VLMEngineError.modelNotInstalled
  }
}
