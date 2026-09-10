//
//  BaseAIStatusPill.swift
//  Matter
//
//  Small toolbar control for the Base: shows whether on-device image
//  understanding is running, and lets the user toggle it or get the model
//  install steps. Deterministic OCR always runs regardless of this setting.
//

import AppKit
import SwiftUI

struct BaseAIStatusPill: View {
  @ObservedObject private var manager = AIModelManager.shared

  var body: some View {
    Menu {
      Toggle("Image understanding", isOn: Binding(
        get: { manager.isEnabled },
        set: { manager.isEnabled = $0 }
      ))

      Divider()

      switch manager.state {
      case .disabled:
        Text("Turned off — OCR still runs on import.")
      case .installed:
        Text("Model installed.")
        Button("Reveal model folder") {
          NSWorkspace.shared.activateFileViewerSelecting([manager.modelDirectory])
        }
      case .notInstalled:
        Text("Model not installed.")
        Button("Copy install command") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(
            "huggingface-cli download \(AIModelManager.modelRepoID) --local-dir \"\(manager.modelDirectory.path)\"",
            forType: .string
          )
        }
        Button("Reveal target folder") {
          try? FileManager.default.createDirectory(at: manager.modelDirectory, withIntermediateDirectories: true)
          NSWorkspace.shared.activateFileViewerSelecting([manager.modelDirectory])
        }
      case let .unavailable(reason):
        Text(reason)
      }
    } label: {
      Label(label, systemImage: icon)
        .foregroundStyle(tint)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .help("On-device image understanding (Vision OCR always runs)")
  }

  private var label: String {
    switch manager.state {
    case .disabled: return "AI off"
    case .installed: return "AI ready"
    case .notInstalled: return "AI: no model"
    case .unavailable: return "AI error"
    }
  }

  private var icon: String {
    switch manager.state {
    case .disabled: return "sparkles.slash"
    case .installed: return "sparkles"
    case .notInstalled: return "arrow.down.circle"
    case .unavailable: return "exclamationmark.triangle"
    }
  }

  private var tint: Color {
    switch manager.state {
    case .installed: return .accentColor
    case .unavailable: return .orange
    default: return .secondary
    }
  }
}
