//
//  PDFCompressorView.swift
//  Matter
//
//  Drop a PDF, see the real size of every compression level side by side
//  with a first-page preview, save the one you like.
//

import SwiftUI
import UniformTypeIdentifiers

struct PDFCompressorView: View {
  @ObservedObject var state: PDFCompressorState
  var window: () -> NSWindow?

  @State private var isDropTargeted = false

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if state.sourceURL == nil {
        dropZone
      } else {
        resultsList
      }
      if !state.missingTools.isEmpty {
        Divider()
        missingToolsBanner
      }
    }
    .frame(minWidth: 620, minHeight: 480)
    .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
      guard let provider = providers.first else { return false }
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        guard let url else { return }
        Task { @MainActor in state.load(url) }
      }
      return true
    }
  }

  // MARK: - Header

  private var header: some View {
    HStack(spacing: 12) {
      if let preview = state.originalPreview {
        Image(nsImage: preview)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .frame(width: 34, height: 44)
          .clipShape(RoundedRectangle(cornerRadius: 3))
          .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.separator))
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(state.sourceURL?.lastPathComponent ?? "Compress PDF")
          .font(.system(size: 13, weight: .semibold))
          .lineLimit(1)
          .truncationMode(.middle)
        Text(subtitle)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }
      Spacer()
      HStack(spacing: 6) {
        Text("Target ≤")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
        TextField("MB", text: $state.targetMB)
          .textFieldStyle(.roundedBorder)
          .frame(width: 56)
        Text("MB")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }
      .help("Highlights the highest-quality option that fits this size")
      Button("Choose PDF…", action: choosePDF)
        .buttonStyle(.liquidGlass(emphasis: .secondary, capsule: true))
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  private var subtitle: String {
    guard state.sourceURL != nil else { return "Local, nothing leaves your Mac" }
    let pages = state.pageCount == 1 ? "1 page" : "\(state.pageCount) pages"
    return "\(PDFCompressorState.formatted(state.originalSize)) · \(pages)"
  }

  // MARK: - Empty state

  private var dropZone: some View {
    VStack(spacing: 10) {
      Image(systemName: "doc.zipper")
        .font(.system(size: 34, weight: .light))
        .foregroundStyle(.secondary)
      Text("Drop a PDF here")
        .font(.system(size: 15, weight: .medium))
      Text("You'll see the real size of six compression levels before saving.")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(
      RoundedRectangle(cornerRadius: 14)
        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35))
        .padding(16)
    )
    .contentShape(Rectangle())
    .onTapGesture(perform: choosePDF)
  }

  // MARK: - Results

  private var resultsList: some View {
    ScrollView {
      VStack(spacing: 8) {
        if let message = state.errorMessage {
          Text(message)
            .font(.system(size: 12))
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(state.presets) { preset in
          PDFCompressorRow(
            preset: preset,
            status: state.results[preset.id],
            originalSize: state.originalSize,
            isBestFit: state.bestFitPresetID == preset.id,
            onSave: { state.save(presetID: preset.id, from: window()) }
          )
        }
      }
      .padding(16)
    }
  }

  private var missingToolsBanner: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      Text("Missing \(state.missingTools.joined(separator: " and ")). Install with ")
        + Text("brew install ghostscript qpdf").font(.system(size: 11, design: .monospaced))
      Spacer()
    }
    .font(.system(size: 11))
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }

  private func choosePDF() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf]
    panel.allowsMultipleSelection = false
    let handle: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .OK, let url = panel.url else { return }
      state.load(url)
    }
    if let window = window() { panel.beginSheetModal(for: window, completionHandler: handle) } else { handle(panel.runModal()) }
  }
}

private struct PDFCompressorRow: View {
  let preset: PDFCompressionPreset
  let status: PDFCompressorState.ResultStatus?
  let originalSize: Int64
  let isBestFit: Bool
  let onSave: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      thumbnail
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(preset.name)
            .font(.system(size: 13, weight: .semibold))
          if preset.isRecommended { badge("Recommended", color: .secondary) }
          if isBestFit { badge("Fits target", color: .accentColor) }
        }
        Text(preset.detail)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
      Spacer(minLength: 12)
      trailing
    }
    .padding(10)
    .background(
      RoundedRectangle(cornerRadius: 10)
        .fill(Color.primary.opacity(isBestFit ? 0.07 : 0.035))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(isBestFit ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08))
    )
  }

  @ViewBuilder private var thumbnail: some View {
    Group {
      if case .done(_, _, let preview?) = status {
        Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit)
      } else {
        Color.primary.opacity(0.05)
      }
    }
    .frame(width: 44, height: 56)
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
  }

  @ViewBuilder private var trailing: some View {
    switch status {
    case .done(let size, _, _):
      VStack(alignment: .trailing, spacing: 2) {
        Text(PDFCompressorState.formatted(size))
          .font(.system(size: 13, weight: .semibold).monospacedDigit())
        Text(savingLabel(size))
          .font(.system(size: 11).monospacedDigit())
          .foregroundStyle(size < originalSize ? Color.green : Color.secondary)
      }
      Button("Save…", action: onSave)
        .buttonStyle(.liquidGlass(emphasis: isBestFit || preset.isRecommended ? .primary : .secondary, capsule: true))
    case .failed(let message):
      Text(message)
        .font(.system(size: 11))
        .foregroundStyle(.red)
        .lineLimit(2)
        .frame(maxWidth: 200, alignment: .trailing)
        .help(message)
    case .running, nil:
      ProgressView().controlSize(.small)
    }
  }

  private func savingLabel(_ size: Int64) -> String {
    guard originalSize > 0 else { return "" }
    let change = Double(size - originalSize) / Double(originalSize) * 100
    return change < 0 ? String(format: "−%.0f%%", -change) : "no saving"
  }

  private func badge(_ text: String, color: Color) -> some View {
    Text(text)
      .font(.system(size: 10, weight: .medium))
      .foregroundStyle(color)
      .padding(.horizontal, 6)
      .padding(.vertical, 1.5)
      .background(Capsule().strokeBorder(color.opacity(0.5)))
  }
}
