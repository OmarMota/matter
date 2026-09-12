//
//  BaseAssetDetailView.swift
//  Matter
//
//  An immersive, always-dark lightbox for one Base asset: big media on the
//  left, a fixed metadata panel on the right. Deliberately personal — no
//  comments, no sharing, no like/bookmark counts, just the content and a
//  handful of icon actions. Editing here only ever writes AssetUserMetadata
//  (§6); the read-only half (title/summary/tags) reflects AI + system
//  metadata merged by AssetDetail.
//

import AppKit
import AVKit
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
  @State private var player: AVPlayer?
  @State private var paletteCount = 4
  @State private var isAnalyzing = false

  private var siblingIndex: Int? { siblings.firstIndex(of: assetID) }

  var body: some View {
    ZStack(alignment: .top) {
      Color.black.ignoresSafeArea()

      if let detail {
        HStack(spacing: 0) {
          mediaPane(detail)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          Divider().background(Color.white.opacity(0.08))
          ScrollView { sidePanel(detail).padding(20) }
            .frame(width: 360)
            .background(Color(red: 0.09, green: 0.09, blue: 0.1))
        }
        .padding(.top, 44)   // clears the floating top bar below
      } else {
        ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
      }

      topBar
    }
    // An immersive viewer reads best dark regardless of the Wall's own
    // light/dark setting — mirrors how a full-bleed lightbox usually works.
    .preferredColorScheme(.dark)
    .onAppear(perform: load)
    .onChange(of: assetID) { load() }
    // Picks up AI annotation finishing while the sheet is already open, so
    // title/summary/tags appear without closing and reopening. Only the
    // read-only detail refreshes here — the in-progress edit form is left
    // alone so a background AI update never clobbers unsaved typing.
    .onChange(of: store.items) { refreshDetail(); isAnalyzing = false }
  }

  private var topBar: some View {
    HStack {
      Button { dismiss() } label: { Image(systemName: "xmark") }
        .keyboardShortcut(.cancelAction)
      Spacer()
      Button { step(-1) } label: { Image(systemName: "chevron.left") }
        .disabled((siblingIndex ?? 0) <= 0)
        .keyboardShortcut(.leftArrow, modifiers: [])
      Button { step(1) } label: { Image(systemName: "chevron.right") }
        .disabled(siblingIndex == nil || siblingIndex! >= siblings.count - 1)
        .keyboardShortcut(.rightArrow, modifiers: [])
    }
    .buttonStyle(.plain)
    .font(.system(size: 14, weight: .semibold))
    .foregroundStyle(.white.opacity(0.75))
    .padding(14)
  }

  private func step(_ delta: Int) {
    guard let i = siblingIndex else { return }
    let j = i + delta
    guard siblings.indices.contains(j) else { return }
    onNavigate(siblings[j])
  }

  private func load() {
    player = nil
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

  private func ensurePlayer(url: URL) {
    guard player == nil else { return }
    player = AVPlayer(url: url)
  }

  private func save() {
    try? store.setUserMetadata(id: assetID, edit)
    load()
  }

  // MARK: - Media (left pane)

  @ViewBuilder
  private func mediaPane(_ detail: AssetDetail) -> some View {
    let root = store.location?.root
    Group {
      if detail.asset.kind == .video, let root {
        // VideoPlayer's control bar already gives play/pause, a volume
        // slider (mute included), and a fullscreen button — no custom
        // transport controls needed.
        VideoPlayer(player: player)
          .onAppear { ensurePlayer(url: root.appendingPathComponent(detail.asset.storedRelativePath)) }
      } else if let root, let img = NSImage(contentsOf: root.appendingPathComponent(detail.asset.storedRelativePath)) {
        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(40)
      } else if let root, let rel = detail.asset.thumbnailRelativePath,
                let img = NSImage(contentsOf: root.appendingPathComponent(rel)) {
        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(40)
      } else {
        Image(systemName: detail.asset.kind.systemIconName).font(.system(size: 48)).foregroundStyle(.white.opacity(0.3))
      }
    }
  }

  // MARK: - Side panel (right pane) — read-only summary, then the editor

  @ViewBuilder
  private func sidePanel(_ detail: AssetDetail) -> some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 6) {
        Text(detail.effectiveTitle).font(.title3.bold()).foregroundStyle(.white)
        if let summary = detail.summary, !summary.isEmpty {
          Text(summary).font(.callout).foregroundStyle(.white.opacity(0.6))
        }
        Text(detail.asset.importedAt.formatted(date: .abbreviated, time: .omitted))
          .font(.caption).foregroundStyle(.white.opacity(0.35))
      }

      aiAnalysisRow(detail)

      if !detail.effectiveTags.isEmpty {
        FlowTags(tags: detail.effectiveTags)
      }

      iconRow(detail)

      Divider().background(Color.white.opacity(0.08))
      editableSection(detail)

      if !detail.asset.dominantColors.isEmpty {
        Divider().background(Color.white.opacity(0.08))
        paletteSection(detail)
      }

      Divider().background(Color.white.opacity(0.08))
      factsSection(detail)

      if let ocr = detail.ocrText, !ocr.isEmpty {
        DisclosureGroup("Recognised text") {
          Text(ocr).font(.caption).foregroundStyle(.white.opacity(0.6)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(.white.opacity(0.8))
      }
    }
  }

  /// A manual re-run for content imported before the AI worker existed, or
  /// whose previous pass failed/never finished. Hidden once a result exists.
  @ViewBuilder
  private func aiAnalysisRow(_ detail: AssetDetail) -> some View {
    if isAnalyzing || detail.ai?.status == .running {
      HStack(spacing: 6) {
        ProgressView().controlSize(.small).tint(.white)
        Text("Analyzing…").font(.caption).foregroundStyle(.white.opacity(0.5))
      }
    } else if detail.ai?.status != .succeeded {
      Button {
        isAnalyzing = true
        try? store.runAIAnnotation(id: assetID)
      } label: {
        Label("Analyze with AI", systemImage: "sparkles")
          .font(.caption.weight(.medium))
      }
      .buttonStyle(.plain)
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(Capsule().fill(Color.white.opacity(0.1)))
      .foregroundStyle(.white.opacity(0.85))
    }
  }

  /// Personal actions only — no share, no comments, no like/bookmark counts.
  private func iconRow(_ detail: AssetDetail) -> some View {
    HStack(spacing: 16) {
      Button { edit.isFavorite.toggle(); save() } label: {
        Image(systemName: edit.isFavorite ? "heart.fill" : "heart")
      }
      .foregroundStyle(edit.isFavorite ? Color.red : Color.white.opacity(0.75))
      .help(edit.isFavorite ? "Remove favorite" : "Favorite")

      Button { copyToClipboard(detail) } label: { Image(systemName: "doc.on.doc") }
        .help("Copy")

      if let root = store.location?.root {
        Button {
          NSWorkspace.shared.open(root.appendingPathComponent(detail.asset.storedRelativePath))
        } label: { Image(systemName: "arrow.up.forward.square") }
          .help("Open Original")

        Button {
          NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(detail.asset.storedRelativePath)])
        } label: { Image(systemName: "folder") }
          .help("Reveal in Finder")
      }

      Spacer()

      Button(role: .destructive) {
        try? store.delete(id: assetID, hard: true)
        dismiss()
      } label: { Image(systemName: "trash") }
        .help("Delete")
    }
    .buttonStyle(.plain)
    .font(.system(size: 15))
    .foregroundStyle(.white.opacity(0.75))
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

  // MARK: - Editor (user-owned)

  @ViewBuilder
  private func editableSection(_ detail: AssetDetail) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      labeled("Title") {
        TextField(detail.asset.originalFileName, text: Binding(
          get: { edit.customTitle ?? "" },
          set: { edit.customTitle = $0.isEmpty ? nil : $0 }
        ))
        .textFieldStyle(.plain)
        .padding(8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
      }

      labeled("Notes — why I saved it") {
        TextEditor(text: Binding(get: { edit.notes ?? "" }, set: { edit.notes = $0.isEmpty ? nil : $0 }))
          .frame(height: 110).font(.body).scrollContentBackground(.hidden)
          .padding(6)
          .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
      }

      labeled("My tags") {
        VStack(alignment: .leading, spacing: 6) {
          if !edit.manualTags.isEmpty { FlowTags(tags: edit.manualTags) }
          HStack {
            TextField("Add tag", text: $manualTagText)
              .textFieldStyle(.plain)
              .padding(8)
              .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
              .onSubmit { addTag() }
            Button("Add") { addTag() }.disabled(manualTagText.trimmingCharacters(in: .whitespaces).isEmpty)
          }
        }
      }

      Toggle("Archived", isOn: $edit.isArchived)

      Button("Save", action: save).buttonStyle(.borderedProminent)
    }
  }

  private func addTag() {
    let tag = manualTagText.trimmingCharacters(in: .whitespaces)
    guard !tag.isEmpty, !edit.manualTags.contains(tag) else { return }
    edit.manualTags.append(tag)
    manualTagText = ""
  }

  // MARK: - Palette

  /// A counter starting at 4 (per the request) reveals more of the already
  /// computed, most-to-least-dominant colors; click a swatch to copy its hex,
  /// or "Copy for Figma" to copy a small labeled-swatch image that pastes in
  /// as an actual image node.
  @ViewBuilder
  private func paletteSection(_ detail: AssetDetail) -> some View {
    let all = detail.asset.dominantColors
    let lower = min(4, all.count)
    let shown = Array(all.prefix(max(lower, min(paletteCount, all.count))))
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Palette").font(.caption).foregroundStyle(.white.opacity(0.4))
        Spacer()
        Stepper(value: $paletteCount, in: lower...max(lower, all.count)) {
          Text("\(shown.count)").font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.7))
        }
        .labelsHidden()
      }
      HStack(spacing: 6) {
        ForEach(shown, id: \.self) { hex in
          RoundedRectangle(cornerRadius: 5)
            .fill(Color(hex: hex) ?? .clear)
            .frame(width: 30, height: 30)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.15)))
            .onTapGesture { copyHexToClipboard(hex) }
            .help("Click to copy \(hex)")
        }
        Spacer()
        Button("Copy for Figma") { copyPaletteImageToClipboard(shown) }
          .font(.caption)
          .foregroundStyle(.white.opacity(0.7))
      }
    }
  }

  private func copyHexToClipboard(_ hex: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(hex, forType: .string)
  }

  /// Renders N rounded, hex-labeled squares into one image and copies that
  /// image — pasting into Figma (or anywhere else) drops it in as an image.
  private func copyPaletteImageToClipboard(_ hexes: [String]) {
    guard !hexes.isEmpty else { return }
    let swatch: CGFloat = 96
    let labelHeight: CGFloat = 22
    let spacing: CGFloat = 12
    let width = CGFloat(hexes.count) * swatch + CGFloat(hexes.count - 1) * spacing
    let height = swatch + labelHeight
    let image = NSImage(size: NSSize(width: width, height: height))
    image.lockFocus()
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    for (i, hex) in hexes.enumerated() {
      let x = CGFloat(i) * (swatch + spacing)
      let rect = NSRect(x: x, y: labelHeight, width: swatch, height: swatch)
      nsColor(fromHex: hex).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
      let text = hex as NSString
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor,
      ]
      let size = text.size(withAttributes: attrs)
      text.draw(at: NSPoint(x: x + (swatch - size.width) / 2, y: (labelHeight - size.height) / 2), withAttributes: attrs)
    }
    image.unlockFocus()
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.writeObjects([image])
  }

  private func nsColor(fromHex hex: String) -> NSColor {
    let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard s.count == 6, let v = UInt64(s, radix: 16) else { return .gray }
    return NSColor(
      red: CGFloat((v >> 16) & 0xFF) / 255,
      green: CGFloat((v >> 8) & 0xFF) / 255,
      blue: CGFloat(v & 0xFF) / 255,
      alpha: 1
    )
  }

  // MARK: - Facts

  @ViewBuilder
  private func factsSection(_ detail: AssetDetail) -> some View {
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
    }
    .font(.caption)
  }

  private func factRow(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label).foregroundStyle(.white.opacity(0.35)).gridColumnAlignment(.leading)
      Text(value).foregroundStyle(.white.opacity(0.75)).textSelection(.enabled)
    }
  }

  private func labeled(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.white.opacity(0.4))
      content()
    }
  }
}

// MARK: - Small helpers

/// A soft teal "glow" pill — tinted background, matching-hue border ring, a
/// small glyph, bold-ish colored text. Same treatment for every tag; nothing
/// here encodes status the way the reference badges' colors did.
private struct FlowTags: View {
  let tags: [String]

  private static let tint = Color(red: 0.36, green: 0.94, blue: 0.82)

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
      ForEach(tags, id: \.self) { tag in
        HStack(spacing: 4) {
          Image(systemName: "number").font(.system(size: 9, weight: .bold))
          Text(tag).font(.caption.weight(.medium))
        }
        .foregroundStyle(Self.tint)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Self.tint.opacity(0.14)))
        .overlay(Capsule().strokeBorder(Self.tint.opacity(0.4), lineWidth: 1))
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
