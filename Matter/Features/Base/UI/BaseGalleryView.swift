//
//  BaseGalleryView.swift
//  Matter
//
//  The Base — a visual-first grid of everything captured or imported.
//  V1: import (button + drag/drop), text + kind filter, favorite/archive,
//  open detail. No semantic search yet (docs/MATTER_ARCHITECTURE.md Step 3).
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BaseGalleryView: View {
  @ObservedObject var store: BaseLibraryStore

  @State private var query = ""
  @State private var kindFilter: AssetKind?
  @State private var showArchived = false
  @State private var selection: SelectedAsset?
  @State private var isImporting = false
  @State private var isTargetedForDrop = false

  private let columns = [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 16)]

  private var filtered: [AssetListItem] {
    store.items.filter { item in
      (showArchived || !item.isArchived)
        && (kindFilter == nil || item.kind == kindFilter)
        && (query.isEmpty || item.effectiveTitle.localizedCaseInsensitiveContains(query))
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      content
    }
    .frame(minWidth: 640, minHeight: 420)
    .onDrop(of: [.fileURL], isTargeted: $isTargetedForDrop) { providers in
      handleDrop(providers)
      return true
    }
    .overlay(dropHighlight)
    .sheet(item: $selection) { sel in
      BaseAssetDetailView(store: store, assetID: sel.id)
        .frame(minWidth: 720, minHeight: 560)
    }
  }

  // MARK: - Toolbar

  private var toolbar: some View {
    HStack(spacing: 12) {
      Button {
        importViaPanel()
      } label: {
        Label("Import…", systemImage: "plus")
      }
      .disabled(!store.isReady || isImporting)

      Button {
        pasteFromClipboard()
      } label: {
        Label("Paste", systemImage: "doc.on.clipboard")
      }
      .keyboardShortcut("v", modifiers: .command)
      .disabled(!store.isReady || isImporting)

      if isImporting {
        ProgressView().controlSize(.small)
      }

      Picker("", selection: $kindFilter) {
        Text("All").tag(AssetKind?.none)
        ForEach(AssetKind.allCases, id: \.self) { kind in
          Image(systemName: kind.systemIconName).tag(AssetKind?.some(kind))
        }
      }
      .pickerStyle(.segmented)
      .frame(width: 160)
      .labelsHidden()

      Toggle("Archived", isOn: $showArchived)
        .toggleStyle(.checkbox)

      Spacer()

      BaseAIStatusPill()

      TextField("Search title", text: $query)
        .textFieldStyle(.roundedBorder)
        .frame(width: 220)
    }
    .padding(12)
  }

  // MARK: - Content

  @ViewBuilder
  private var content: some View {
    if let error = store.loadError {
      emptyState(icon: "exclamationmark.triangle", title: "The Base couldn't open", subtitle: error)
    } else if store.items.isEmpty {
      emptyState(
        icon: "square.grid.2x2",
        title: "Your Base is empty",
        subtitle: "Drag images or videos here, or use Import."
      )
    } else if filtered.isEmpty {
      emptyState(icon: "line.3.horizontal.decrease.circle", title: "Nothing matches", subtitle: "Adjust the filter or search.")
    } else {
      ScrollView {
        LazyVGrid(columns: columns, spacing: 16) {
          ForEach(filtered) { item in
            BaseAssetCard(item: item, root: store.location?.root)
              .onTapGesture { selection = SelectedAsset(id: item.id) }
              .contextMenu { cardMenu(for: item) }
          }
        }
        .padding(16)
      }
    }
  }

  @ViewBuilder
  private func cardMenu(for item: AssetListItem) -> some View {
    Button(item.isFavorite ? "Remove Favorite" : "Favorite") {
      try? store.setFavorite(id: item.id, !item.isFavorite)
    }
    Button(item.isArchived ? "Unarchive" : "Archive") {
      try? store.setArchived(id: item.id, !item.isArchived)
    }
    Divider()
    Button("Reveal Original in Finder") {
      if let url = try? store.fileURL(for: item) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
    }
    Button("Delete from Base", role: .destructive) {
      try? store.delete(id: item.id, hard: true)
    }
  }

  private func emptyState(icon: String, title: String, subtitle: String) -> some View {
    VStack(spacing: 10) {
      Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.secondary)
      Text(title).font(.headline)
      Text(subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(40)
  }

  @ViewBuilder
  private var dropHighlight: some View {
    if isTargetedForDrop {
      RoundedRectangle(cornerRadius: 8)
        .strokeBorder(Color.accentColor, lineWidth: 3)
        .padding(4)
        .allowsHitTesting(false)
    }
  }

  // MARK: - Import

  private func importViaPanel() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.png, .jpeg, .heic, .gif, .webP, .mpeg4Movie, .quickTimeMovie, .movie, .image]
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
    runImport(panel.urls)
  }

  private func handleDrop(_ providers: [NSItemProvider]) {
    Task {
      var urls: [URL] = []
      for provider in providers {
        if let url = try? await provider.loadFileURL() { urls.append(url) }
      }
      guard !urls.isEmpty else { return }
      runImport(urls)
    }
  }

  private func runImport(_ urls: [URL]) {
    isImporting = true
    Task {
      _ = await store.importFiles(urls)
      isImporting = false
    }
  }

  private func pasteFromClipboard() {
    isImporting = true
    Task {
      _ = await store.importFromPasteboard()
      isImporting = false
    }
  }
}

// MARK: - Card

private struct BaseAssetCard: View {
  let item: AssetListItem
  let root: URL?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ZStack {
        RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .quaternaryLabelColor))
        if let image = thumbnail {
          Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
        } else {
          Image(systemName: item.kind.systemIconName)
            .font(.system(size: 28))
            .foregroundStyle(.secondary)
        }
        if item.isFavorite {
          Image(systemName: "star.fill")
            .foregroundStyle(.yellow)
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
      }
      .frame(height: 150)
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))

      Text(item.effectiveTitle)
        .font(.callout)
        .lineLimit(2)
        .foregroundStyle(item.isArchived ? .secondary : .primary)
    }
  }

  private var thumbnail: NSImage? {
    guard let root, let rel = item.thumbnailRelativePath else { return nil }
    let url = root.appendingPathComponent(rel)
    return NSImage(contentsOf: url)
  }
}

// MARK: - Helpers

private struct SelectedAsset: Identifiable { let id: String }

private extension NSItemProvider {
  func loadFileURL() async throws -> URL? {
    try await withCheckedThrowingContinuation { continuation in
      _ = loadObject(ofClass: URL.self) { url, error in
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume(returning: url) }
      }
    }
  }
}
