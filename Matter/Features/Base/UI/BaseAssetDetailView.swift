//
//  BaseAssetDetailView.swift
//  Matter
//
//  Detail for one Base asset: large preview + the merged read model on the
//  left, editable user metadata on the right. Editing here only ever writes
//  AssetUserMetadata (§6).
//

import AppKit
import SwiftUI

struct BaseAssetDetailView: View {
  @ObservedObject var store: BaseLibraryStore
  let assetID: String
  var siblings: [String] = []
  var onNavigate: (String) -> Void = { _ in }
  @Environment(\.dismiss) private var dismiss

  @State private var detail: AssetDetail?
  @State private var edit = AssetUserMetadataEdit(from: nil)
  @State private var manualTagText = ""

  private var siblingIndex: Int? { siblings.firstIndex(of: assetID) }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button { step(-1) } label: { Image(systemName: "chevron.left") }
          .disabled((siblingIndex ?? 0) <= 0)
          .keyboardShortcut(.leftArrow, modifiers: [])
        Button { step(1) } label: { Image(systemName: "chevron.right") }
          .disabled(siblingIndex == nil || siblingIndex! >= siblings.count - 1)
          .keyboardShortcut(.rightArrow, modifiers: [])

        Text(detail?.effectiveTitle ?? "…").font(.headline).lineLimit(1)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding(12)
      Divider()

      if let detail {
        HStack(alignment: .top, spacing: 0) {
          preview(detail)
            .frame(maxWidth: .infinity)
          Divider()
          ScrollView { editor(detail) }
            .frame(width: 320)
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onAppear(perform: load)
    .onChange(of: assetID) { load() }
    // Picks up AI annotation finishing while the sheet is already open, so
    // title/summary/tags appear without closing and reopening. Only the
    // read-only detail refreshes here — the in-progress edit form is left
    // alone so a background AI update never clobbers unsaved typing.
    .onChange(of: store.items) { refreshDetail() }
  }

  private func step(_ delta: Int) {
    guard let i = siblingIndex else { return }
    let j = i + delta
    guard siblings.indices.contains(j) else { return }
    onNavigate(siblings[j])
  }

  private func load() {
    detail = try? store.assetDetail(id: assetID) ?? nil
    edit = AssetUserMetadataEdit(from: detail?.user)
    // "Notes" and "Why I saved it" used to be two fields; unify them into one
    // going forward. Fold any legacy whySaved text into notes and stop
    // writing to whySaved from here on.
    if let why = detail?.user?.whySaved, !why.isEmpty {
      edit.notes = [edit.notes, why].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
      edit.whySaved = nil
    }
  }

  private func refreshDetail() {
    detail = try? store.assetDetail(id: assetID) ?? nil
  }

  private func save() {
    try? store.setUserMetadata(id: assetID, edit)
    load()
  }

  // MARK: - Preview + facts

  @ViewBuilder
  private func preview(_ detail: AssetDetail) -> some View {
    let root = store.location?.root
    VStack(alignment: .leading, spacing: 12) {
      ZStack {
        RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .quaternaryLabelColor))
        if let root, let img = NSImage(contentsOf: root.appendingPathComponent(detail.asset.storedRelativePath)) {
          Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(8)
        } else if let root, let rel = detail.asset.thumbnailRelativePath,
                  let img = NSImage(contentsOf: root.appendingPathComponent(rel)) {
          Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(8)
        } else {
          Image(systemName: detail.asset.kind.systemIconName).font(.system(size: 40)).foregroundStyle(.secondary)
        }
      }
      .frame(minHeight: 220)

      if let summary = detail.summary {
        Text(summary).font(.callout).foregroundStyle(.secondary)
      }

      if !detail.effectiveTags.isEmpty {
        FlowTags(tags: detail.effectiveTags)
      }

      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
        factRow("Kind", detail.asset.kind.rawValue.capitalized)
        if let w = detail.asset.pixelWidth, let h = detail.asset.pixelHeight {
          factRow("Dimensions", "\(w) × \(h)")
        }
        if let d = detail.asset.durationSeconds {
          factRow("Duration", String(format: "%.1fs", d))
        }
        factRow("Size", ByteCountFormatter.string(fromByteCount: detail.asset.byteSize, countStyle: .file))
        factRow("Source", detail.asset.sourceKind.rawValue.capitalized)
        if let domain = detail.asset.sourceDomain { factRow("From", domain) }
        factRow("Imported", detail.asset.importedAt.formatted(date: .abbreviated, time: .shortened))
      }
      .font(.caption)

      if !detail.asset.dominantColors.isEmpty {
        HStack(spacing: 4) {
          ForEach(detail.asset.dominantColors, id: \.self) { hex in
            RoundedRectangle(cornerRadius: 3)
              .fill(Color(hex: hex) ?? .clear)
              .frame(width: 22, height: 22)
          }
        }
      }

      if let ocr = detail.ocrText, !ocr.isEmpty {
        DisclosureGroup("Recognised text") {
          Text(ocr).font(.caption).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }

      HStack {
        Button("Open Original") {
          if let root { NSWorkspace.shared.open(root.appendingPathComponent(detail.asset.storedRelativePath)) }
        }
        Button("Reveal in Finder") {
          if let root { NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(detail.asset.storedRelativePath)]) }
        }
        Button("Copy") { copyToClipboard(detail) }
      }
      Spacer(minLength: 0)
    }
    .padding(16)
  }

  /// Images copy as real image data so they can be pasted anywhere; videos
  /// (no universal "copy as data" convention) copy as a file reference.
  private func copyToClipboard(_ detail: AssetDetail) {
    guard let root = store.location?.root else { return }
    let url = root.appendingPathComponent(detail.asset.storedRelativePath)
    let pb = NSPasteboard.general
    pb.clearContents()
    if detail.asset.kind != .video, let image = NSImage(contentsOf: url) {
      pb.writeObjects([image])
    } else {
      pb.writeObjects([url as NSURL])
    }
  }

  private func factRow(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label).foregroundStyle(.secondary).gridColumnAlignment(.leading)
      Text(value).textSelection(.enabled)
    }
  }

  // MARK: - Editor (user-owned)

  @ViewBuilder
  private func editor(_ detail: AssetDetail) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      labeled("Title") {
        TextField(detail.asset.originalFileName, text: Binding(
          get: { edit.customTitle ?? "" },
          set: { edit.customTitle = $0.isEmpty ? nil : $0 }
        ))
      }

      labeled("Notes — why I saved it") {
        TextEditor(text: Binding(get: { edit.notes ?? "" }, set: { edit.notes = $0.isEmpty ? nil : $0 }))
          .frame(height: 120).font(.body)
      }

      labeled("My tags") {
        VStack(alignment: .leading, spacing: 6) {
          if !edit.manualTags.isEmpty { FlowTags(tags: edit.manualTags) }
          HStack {
            TextField("Add tag", text: $manualTagText)
              .onSubmit { addTag() }
            Button("Add") { addTag() }.disabled(manualTagText.trimmingCharacters(in: .whitespaces).isEmpty)
          }
        }
      }

      Toggle("Favorite", isOn: $edit.isFavorite)
      Toggle("Archived", isOn: $edit.isArchived)

      HStack {
        Button("Save", action: save).buttonStyle(.borderedProminent)
        Button("Delete", role: .destructive) {
          try? store.delete(id: assetID, hard: true)
          dismiss()
        }
      }
      Spacer(minLength: 0)
    }
    .padding(16)
    .textFieldStyle(.roundedBorder)
  }

  private func addTag() {
    let tag = manualTagText.trimmingCharacters(in: .whitespaces)
    guard !tag.isEmpty, !edit.manualTags.contains(tag) else { return }
    edit.manualTags.append(tag)
    manualTagText = ""
  }

  private func labeled(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      content()
    }
  }
}

// MARK: - Small helpers

private struct FlowTags: View {
  let tags: [String]
  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 4, alignment: .leading)], alignment: .leading, spacing: 4) {
      ForEach(tags, id: \.self) { tag in
        Text(tag)
          .font(.caption)
          .padding(.horizontal, 7).padding(.vertical, 2)
          .background(Capsule().fill(Color.secondary.opacity(0.15)))
      }
    }
  }
}

private extension Color {
  init?(hex: String) {
    let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard s.count == 6, let v = UInt64(s, radix: 16) else { return nil }
    self.init(
      red: Double((v >> 16) & 0xFF) / 255,
      green: Double((v >> 8) & 0xFF) / 255,
      blue: Double(v & 0xFF) / 255
    )
  }
}
