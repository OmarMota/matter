//
//  AIModelManager.swift
//  Matter
//
//  Tracks whether the local vision-language model is present on disk and
//  vends the VLMEngine the Base should use. Everything local: the model lives
//  under Application Support, never bundled, never downloaded silently
//  (docs/MATTER_AI_WORKER.md, §21).
//

import Foundation
import Combine

enum AIModelState: Equatable {
  case disabled            // user turned AI understanding off
  case notInstalled        // enabled, but the model directory is missing/empty
  case installed           // model files present; not necessarily loaded
  case unavailable(String) // present but a backend couldn't use it

  var isUsable: Bool { self == .installed }
}

@MainActor
final class AIModelManager: ObservableObject {
  static let shared = AIModelManager()

  /// HuggingFace repo id, from the project prompt (§4).
  static let modelRepoID = "lmstudio-community/Qwen3-VL-4B-Instruct-MLX-4bit"
  static let modelDirectoryName = "Qwen3-VL-4B-Instruct-MLX-4bit"

  @Published private(set) var state: AIModelState = .disabled

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    refresh()
  }

  var isEnabled: Bool {
    get { defaults.object(forKey: PreferencesKeys.baseAIUnderstandingEnabled) as? Bool ?? true }
    set { defaults.set(newValue, forKey: PreferencesKeys.baseAIUnderstandingEnabled); refresh() }
  }

  /// `<App Support>/Matter/Models/Qwen3-VL-4B-Instruct-MLX-4bit/`
  var modelDirectory: URL {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return appSupport
      .appendingPathComponent("Matter", isDirectory: true)
      .appendingPathComponent("Models", isDirectory: true)
      .appendingPathComponent(Self.modelDirectoryName, isDirectory: true)
  }

  var isModelPresent: Bool {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: modelDirectory.path) else { return false }
    // A converted MLX model dir carries a config.json plus *.safetensors.
    return entries.contains("config.json") && entries.contains { $0.hasSuffix(".safetensors") }
  }

  /// Shown in the Base UI when the model is missing. No auto-download.
  var installationInstructions: String {
    """
    Matter runs image understanding on-device and never downloads models on its \
    own. To enable it, place the converted model at:

    \(modelDirectory.path)

    e.g. with the huggingface CLI:
    huggingface-cli download \(Self.modelRepoID) --local-dir "\(modelDirectory.path)"
    """
  }

  /// 0…1 while the model downloads from the Wall or the onboarding.
  @Published private(set) var downloadProgress: Double?
  @Published private(set) var downloadError: String?

  /// Downloads the vision model into `modelDirectory` (one time, ~3 GB).
  func install() {
    guard downloadProgress == nil, !isModelPresent else { return }
    downloadProgress = 0
    downloadError = nil
    Task {
      do {
        try await HuggingFaceModelDownloader.download(repo: Self.modelRepoID, to: modelDirectory) { [weak self] fraction in
          self?.downloadProgress = fraction
        }
      } catch {
        downloadError = error.localizedDescription
      }
      downloadProgress = nil
      refresh()
    }
  }

  func refresh() {
    if !isEnabled {
      state = .disabled
    } else if isModelPresent {
      state = .installed
    } else {
      state = .notInstalled
    }
  }

  /// The engine the Base annotator should use right now. Real inference happens
  /// out of process in CreativeAIAnnotationService (§19) via `XPCVLMEngine`;
  /// returned only when the model is on disk AND AI understanding is enabled.
  func makeEngine() -> VLMEngine {
    guard case .installed = state else { return UnavailableVLMEngine() }
    return XPCVLMEngine(modelDirectory: modelDirectory)
  }
}
