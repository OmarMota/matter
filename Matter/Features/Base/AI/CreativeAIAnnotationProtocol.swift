//
//  CreativeAIAnnotationProtocol.swift
//  Matter  +  MatterAIService  (shared)
//
//  The XPC contract between the app and CreativeAIAnnotationService (§19).
//  The service owns the model and MLX; the app never links either. Kept
//  deliberately tiny — one call, strings only — so the boundary is trivial to
//  reason about and to swap.
//

import Foundation

/// Mach service name of the embedded XPC service (its bundle id).
public let creativeAIAnnotationServiceName = "com.omarmootamri.matter.MatterAIService"

@objc public protocol CreativeAIAnnotationProtocol {
  /// Run the local vision-language model on the image at `imagePath` and return
  /// its raw text reply (JSON, per VLMAnnotationContract). `errorMessage` is
  /// non-nil only on failure; `reply` is otherwise the model output.
  func annotateImage(
    atPath imagePath: String,
    modelDirectoryPath: String,
    systemPrompt: String,
    userPrompt: String,
    withReply reply: @escaping (_ output: String?, _ errorMessage: String?) -> Void
  )

  /// Text in, text out — the same local model with no image. Used to clean
  /// up dictation. Same reply convention as `annotateImage`.
  func generateText(
    modelDirectoryPath: String,
    systemPrompt: String,
    userPrompt: String,
    withReply reply: @escaping (_ output: String?, _ errorMessage: String?) -> Void
  )

  /// Load the model now and keep it resident for `keepAliveSeconds` after the
  /// last request — dictation calls this when Ctrl goes down, so polishing
  /// doesn't pay for the load.
  func prewarm(
    modelDirectoryPath: String,
    keepAliveSeconds: Double,
    withReply reply: @escaping (_ errorMessage: String?) -> Void
  )

  /// Free the model from memory (§19: the worker becomes idle).
  func unloadModel(withReply reply: @escaping () -> Void)
}
