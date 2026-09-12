//
//  BaseGalleryView.swift
//  Matter
//
//  The Base — a visual-first, Pinterest-style library. Sidebar of collections,
//  a masonry grid, text + kind + source filtering, import via button / drag /
//  ⌘V paste, and a detail sheet with prev/next.
//

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum BaseScope: Hashable {
  case all
  case favorites
  /// Nothing filed away yet: no collection, no AI tags, no manual tags. A
  /// quick way to find what still needs organizing.
  case unorganized
  case collection(String)
}

enum BaseSortOption: String, CaseIterable, Identifiable {
  case newest, oldest, largest, titleAZ
  var id: String { rawValue }

  var label: String {
    switch self {
    case .newest: return "Newest first"
    case .oldest: return "Oldest first"
    case .largest: return "Largest file"
    case .titleAZ: return "Title A–Z"
    }
  }

  var systemImage: String {
    switch self {
    case .newest: return "arrow.down"
    case .oldest: return "arrow.up"
    case .largest: return "arrow.down.to.line"
    case .titleAZ: return "textformat"
    }
  }
}

/// Relative date buckets — simpler and faster to use than a full custom
/// range picker for a personal library.
enum BaseDateFilter: String, CaseIterable, Identifiable {
  case any, today, thisWeek, thisMonth, thisYear
  var id: String { rawValue }

  var label: String {
    switch self {
    case .any: return "Any time"
    case .today: return "Today"
    case .thisWeek: return "This week"
    case .thisMonth: return "This month"
    case .thisYear: return "This year"
    }
  }

  func matches(_ date: Date, calendar: Calendar = .current, now: Date = Date()) -> Bool {
    switch self {
    case .any: return true
    case .today: return calendar.isDate(date, inSameDayAs: now)
    case .thisWeek: return calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear)
    case .thisMonth: return calendar.isDate(date, equalTo: now, toGranularity: .month)
    case .thisYear: return calendar.isDate(date, equalTo: now, toGranularity: .year)
    }
  }
}

struct BaseGalleryView: View {
  @ObservedObject var store: BaseLibraryStore

  @State private var scope: BaseScope = .all
  @State private var query = ""
  @State private var kindFilter: AssetKind?
  @State private var sourceFilter: String?          // sourceDomain
  @State private var showArchived = false
  @State private var selectedID: String?
  @State private var isImporting = false
  @State private var isTargetedForDrop = false
  @State private var renamingCollectionID: String?
  @State private var renameText = ""
  @State private var cardWidth: CGFloat = 200
  @State private var sortOption: BaseSortOption = .newest
  @State private var dateFilter: BaseDateFilter = .any
  // Dark by default — an edge-to-edge visual wall reads better dark; still
  // fully toggleable from the toolbar.
  @AppStorage("base.colorSchemeOverride") private var appearanceOverride = "dark"

  private var visible: [AssetListItem] {
    let inScope: (AssetListItem) -> Bool = { item in
      switch scope {
      case .all: return true
      case .favorites: return item.isFavorite
      case .unorganized: return !item.hasTags && !store.membership.values.contains { $0.contains(item.id) }
      case .collection(let id): return store.membership[id]?.contains(item.id) ?? false
      }
    }
    let filtered = store.items.filter { item in
      inScope(item)
        && (showArchived || !item.isArchived)
        && (kindFilter == nil || item.kind == kindFilter)
        && (sourceFilter == nil || item.sourceDomain == sourceFilter)
        && dateFilter.matches(item.importedAt)
        && item.matches(query)
    }
    return sorted(filtered)
  }

  /// `store.items` already comes back newest-first (the SQL's ORDER BY), so
  /// "oldest" is just that list reversed — no need for a second query.
  private func sorted(_ items: [AssetListItem]) -> [AssetListItem] {
    switch sortOption {
    case .newest: return items
    case .oldest: return items.reversed()
    case .largest: return items.sorted { $0.byteSize > $1.byteSize }
    case .titleAZ: return items.sorted { $0.effectiveTitle.localizedCaseInsensitiveCompare($1.effectiveTitle) == .orderedAscending }
    }
  }

  private var sourceDomains: [String] {
    Array(Set(store.items.compactMap { $0.sourceDomain })).sorted()
  }

  private var appearanceIconName: String {
    switch appearanceOverride {
    case "light": return "sun.max.fill"
    case "dark": return "moon.fill"
    default: return "circle.lefthalf.filled"
    }
  }

  private var preferredColorScheme: ColorScheme? {
    switch appearanceOverride {
    case "light": return .light
    case "dark": return .dark
    default: return nil
    }
  }

  var body: some View {
    HSplitView {
      sidebar
        .frame(minWidth: 180, idealWidth: 210, maxWidth: 280)
      galleryPane
        .frame(minWidth: 420)
    }
    .frame(minWidth: 720, minHeight: 460)
    .preferredColorScheme(preferredColorScheme)
    // `.preferredColorScheme` only tells SwiftUI how to resolve its own
    // colors — it doesn't touch the hosting NSWindow's `appearance`, which is
    // what the sidebar's AppKit vibrancy material actually follows. Without
    // this, the sidebar can render in the system's light material even while
    // everything else draws dark, which reads as "the sidebar is missing."
    .background(WindowAppearanceSync(scheme: preferredColorScheme))
    .sheet(item: Binding(get: { selectedID.map(Identified.init) }, set: { selectedID = $0?.id })) { sel in
      BaseAssetDetailView(
        store: store,
        assetID: sel.id,
        siblings: visible.map(\.id),
        onNavigate: { selectedID = $0 }
      )
      .frame(minWidth: 760, minHeight: 580)
    }
  }

  // MARK: - Sidebar

  private var sidebar: some View {
    List(selection: Binding(get: { scope }, set: { scope = $0 ?? .all })) {
      Section {
        Label("All", systemImage: "square.grid.2x2").tag(BaseScope.all)
        Label("Favorites", systemImage: "star").tag(BaseScope.favorites)
        Label("Unorganized", systemImage: "tray").tag(BaseScope.unorganized)
      }
      Section("Collections") {
        ForEach(store.collections) { coll in
          collectionRow(coll).tag(BaseScope.collection(coll.id))
        }
        Button {
          let id = (try? store.createCollection(name: "New Collection")) ?? nil
          if let id { renamingCollectionID = id; renameText = "New Collection" }
        } label: {
          Label("New Collection", systemImage: "plus")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
      }
    }
    .listStyle(.sidebar)
  }

  @ViewBuilder
  private func collectionRow(_ coll: CollectionSummary) -> some View {
    HStack {
      Image(systemName: "rectangle.stack")
      if renamingCollectionID == coll.id {
        TextField("Name", text: $renameText, onCommit: {
          try? store.renameCollection(id: coll.id, to: renameText)
          renamingCollectionID = nil
        })
      } else {
        Text(coll.name)
        Spacer()
        Text("\(coll.count)").font(.caption).foregroundStyle(.tertiary)
      }
    }
    .contextMenu {
      Button("Rename") { renamingCollectionID = coll.id; renameText = coll.name }
      Button("Delete Collection", role: .destructive) {
        try? store.deleteCollection(id: coll.id)
        if case .collection(let s) = scope, s == coll.id { scope = .all }
      }
    }
  }

  // MARK: - Gallery pane

  private var galleryPane: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      content
    }
    .frame(minWidth: 520, minHeight: 420)
    .onDrop(of: [.fileURL], isTargeted: $isTargetedForDrop) { providers in
      handleDrop(providers); return true
    }
    .overlay(dropHighlight)
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      Button { importViaPanel() } label: { Image(systemName: "plus") }
        .help("Import files…").disabled(!store.isReady || isImporting)
      Button { pasteFromClipboard() } label: { Image(systemName: "doc.on.clipboard") }
        .help("Paste (⌘V)").keyboardShortcut("v", modifiers: .command)
        .disabled(!store.isReady || isImporting)
      Button { promptForURL() } label: { Image(systemName: "link") }
        .help("Save from a URL…").disabled(!store.isReady || isImporting)
      if isImporting { ProgressView().controlSize(.small) }

      Divider().frame(height: 16)

      Picker("", selection: $kindFilter) {
        Image(systemName: "circle.grid.2x2").tag(AssetKind?.none)
        ForEach(AssetKind.allCases, id: \.self) { Image(systemName: $0.systemIconName).tag(AssetKind?.some($0)) }
      }
      .pickerStyle(.segmented).frame(width: 132).labelsHidden()

      if !sourceDomains.isEmpty {
        Picker("", selection: $sourceFilter) {
          Text("Any source").tag(String?.none)
          ForEach(sourceDomains, id: \.self) { Text($0).tag(String?.some($0)) }
        }
        .frame(maxWidth: 130).labelsHidden()
      }

      Menu {
        Picker("Sort", selection: $sortOption) {
          ForEach(BaseSortOption.allCases) { option in
            Label(option.label, systemImage: option.systemImage).tag(option)
          }
        }
      } label: { Image(systemName: "arrow.up.arrow.down") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Sort: \(sortOption.label)")

      Menu {
        Picker("Date", selection: $dateFilter) {
          ForEach(BaseDateFilter.allCases) { filter in
            Text(filter.label).tag(filter)
          }
        }
      } label: { Image(systemName: dateFilter == .any ? "calendar" : "calendar.badge.clock") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Date: \(dateFilter.label)")

      Toggle(isOn: $showArchived) { Image(systemName: "archivebox") }
        .toggleStyle(.button).help("Show archived")

      Divider().frame(height: 16)

      Image(systemName: "square.grid.3x3").font(.caption).foregroundStyle(.secondary)
      Slider(value: $cardWidth, in: 120...340).frame(width: 90).help("Card size")
      Image(systemName: "square").font(.caption).foregroundStyle(.secondary)

      Spacer(minLength: 8)

      Button {
        appearanceOverride = appearanceOverride == "system" ? "light" : appearanceOverride == "light" ? "dark" : "system"
      } label: {
        Image(systemName: appearanceIconName)
      }
      .help("Appearance: \(appearanceOverride.capitalized) (click to change)")

      Menu {
        Toggle("Send new captures to the Base", isOn: Binding(
          get: { CaptureToBaseBridge.shared.isEnabled },
          set: { CaptureToBaseBridge.shared.isEnabled = $0 }
        ))
      } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).fixedSize()

      BaseAIStatusPill()

      TextField("Search", text: $query)
        .textFieldStyle(.roundedBorder).frame(width: 160)
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
  }

  @ViewBuilder
  private var content: some View {
    if let error = store.loadError {
      emptyState("exclamationmark.triangle", "The Base couldn't open", error)
    } else if store.items.isEmpty {
      emptyState("square.grid.2x2", "Your Base is empty", "Drag images or videos here, or use Import.")
    } else if visible.isEmpty {
      emptyState("line.3.horizontal.decrease.circle", "Nothing matches", "Adjust the filter, search, or collection.")
    } else {
      ScrollView {
        MasonryGrid(items: visible, spacing: 8, minColumnWidth: cardWidth) { item in
          BaseAssetCard(item: item, root: store.location?.root, onShowDetail: { selectedID = item.id })
            .onTapGesture { openCard(item) }
            .contextMenu { cardMenu(for: item) }
        }
        .padding(12)
      }
    }
  }

  @ViewBuilder
  private func cardMenu(for item: AssetListItem) -> some View {
    Button(item.isFavorite ? "Remove Favorite" : "Favorite") {
      try? store.setFavorite(id: item.id, !item.isFavorite)
    }
    if !store.collections.isEmpty {
      Menu("Collections") {
        ForEach(store.collections) { coll in
          let inIt = store.membership[coll.id]?.contains(item.id) ?? false
          Button {
            try? store.setAsset(item.id, inCollection: coll.id, !inIt)
          } label: {
            Label(coll.name, systemImage: inIt ? "checkmark" : "")
          }
        }
      }
    }
    Button(item.isArchived ? "Unarchive" : "Archive") {
      try? store.setArchived(id: item.id, !item.isArchived)
    }
    Divider()
    Button("Reveal Original in Finder") {
      if let url = try? store.fileURL(for: item) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    Button("Delete from Base", role: .destructive) {
      try? store.delete(id: item.id, hard: true)
    }
  }

  /// A link-preview card only holds a stand-in thumbnail, not real media —
  /// clicking it opens the original page instead of the (mostly empty)
  /// detail sheet. Everything else opens the detail sheet, as before.
  private func openCard(_ item: AssetListItem) {
    if item.isLinkPreview, let s = item.sourceURLString, let url = URL(string: s) {
      NSWorkspace.shared.open(url)
    } else {
      selectedID = item.id
    }
  }

  private func emptyState(_ icon: String, _ title: String, _ subtitle: String) -> some View {
    VStack(spacing: 10) {
      Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.secondary)
      Text(title).font(.headline)
      Text(subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
  }

  @ViewBuilder
  private var dropHighlight: some View {
    if isTargetedForDrop {
      RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
        .padding(4).allowsHitTesting(false)
    }
  }

  // MARK: - Import

  private func importViaPanel() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.png, .jpeg, .heic, .gif, .webP, .mpeg4Movie, .quickTimeMovie, .movie, .image]
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
    runImport { await store.importFiles(panel.urls) }
  }

  private func handleDrop(_ providers: [NSItemProvider]) {
    Task {
      var urls: [URL] = []
      for provider in providers {
        if let url = try? await provider.loadFileURL() { urls.append(url) }
      }
      guard !urls.isEmpty else { return }
      runImport { await store.importFiles(urls) }
    }
  }

  private func pasteFromClipboard() {
    runImport { _ = await store.importFromPasteboard() }
  }

  private func promptForURL() {
    let alert = NSAlert()
    alert.messageText = "Save from a URL"
    alert.informativeText = "Paste a link to an image, a video, or a page — Matter downloads it into the Base."
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 22))
    field.placeholderString = "https://…"
    if let clip = NSPasteboard.general.string(forType: .string),
       clip.hasPrefix("http") { field.stringValue = clip.trimmingCharacters(in: .whitespacesAndNewlines) }
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn,
          let url = URL(string: field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
          url.scheme?.hasPrefix("http") == true
    else { return }
    runImport {
      let result = await store.importURL(url)
      if case .failure(let error) = result {
        await MainActor.run {
          let e = NSAlert(); e.messageText = "Couldn't save that link"
          e.informativeText = error.localizedDescription; e.runModal()
        }
      }
    }
  }

  private func runImport(_ work: @escaping () async -> Void) {
    isImporting = true
    Task {
      await work()
      addImportsToActiveCollection()
      isImporting = false
    }
  }

  /// If the user is looking at a collection, newly imported assets join it.
  private func addImportsToActiveCollection() {
    guard case .collection(let id) = scope else { return }
    let existing = store.membership[id] ?? []
    for item in store.items where !existing.contains(item.id) {
      try? store.setAsset(item.id, inCollection: id, true)
    }
  }
}

// MARK: - Masonry

/// Shortest-column-first masonry. Recomputes column assignment when the item
/// set or width changes.
struct MasonryGrid<Item: Identifiable, Cell: View>: View {
  let items: [Item]
  let spacing: CGFloat
  let minColumnWidth: CGFloat
  let cell: (Item) -> Cell

  init(items: [Item], spacing: CGFloat, minColumnWidth: CGFloat, @ViewBuilder cell: @escaping (Item) -> Cell) {
    self.items = items
    self.spacing = spacing
    self.minColumnWidth = minColumnWidth
    self.cell = cell
  }

  var body: some View {
    GeometryReader { geo in
      let count = max(1, Int((geo.size.width + spacing) / (minColumnWidth + spacing)))
      let columns = distribute(into: count)
      HStack(alignment: .top, spacing: spacing) {
        ForEach(0..<columns.count, id: \.self) { c in
          LazyVStack(spacing: spacing) {
            ForEach(columns[c]) { item in cell(item) }
          }
        }
      }
    }
    .frame(height: nil)
    .fixedSize(horizontal: false, vertical: true)
  }

  /// Round-robin is good enough visually and avoids needing measured heights.
  private func distribute(into columns: Int) -> [[Item]] {
    var buckets = Array(repeating: [Item](), count: columns)
    for (i, item) in items.enumerated() { buckets[i % columns].append(item) }
    return buckets
  }
}

// MARK: - Card

private struct BaseAssetCard: View {
  let item: AssetListItem
  let root: URL?
  /// The card's own tap opens the source link for a link preview (see
  /// `openCard`); this is the escape hatch back to the detail sheet for it.
  let onShowDetail: () -> Void

  @State private var isHovering = false

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      ZStack {
        RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .quaternaryLabelColor))
        if item.kind == .video, isHovering, let videoURL {
          HoverVideoPreview(url: videoURL)
        } else if let image = thumbnail {
          Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
          Image(systemName: item.kind.systemIconName).font(.system(size: 26)).foregroundStyle(.secondary)
        }
        if item.isFavorite {
          Image(systemName: "star.fill").foregroundStyle(.yellow).shadow(radius: 1)
            .padding(7).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        if item.kind == .video {
          videoBadge
        } else if item.isLinkPreview {
          linkProviderBadge
          infoButton
        }
      }
      .aspectRatio(1 / item.aspectRatio, contentMode: .fit)
      .clipShape(RoundedRectangle(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.05)))
      .onHover { isHovering = $0 }

      Text(item.effectiveTitle).font(.caption).lineLimit(2)
        .foregroundStyle(item.isArchived ? .secondary : .primary)
      if let d = item.sourceDomain {
        Text(d).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
      }
    }
  }

  private var videoBadge: some View {
    ZStack {
      Circle().fill(.black.opacity(0.55))
      Image(systemName: "play.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
    }
    .frame(width: 20, height: 20)
    .padding(7)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    .opacity(isHovering ? 0 : 1)   // hovering already previews playback
  }

  /// Distinct from `videoBadge` on purpose: this is just a *preview* of a
  /// page, so it never claims to be playable — a provider glyph, not a play
  /// button (YouTube's own red pill is the one exception; it mirrors what
  /// the source page itself uses to mean "this opens a video elsewhere").
  @ViewBuilder
  private var linkProviderBadge: some View {
    let provider = LinkProvider.detect(domain: item.sourceDomain)
    Group {
      switch provider {
      case .youtube:
        ZStack {
          RoundedRectangle(cornerRadius: 4).fill(Color(red: 0.9, green: 0.13, blue: 0.13))
          Image(systemName: "play.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 22, height: 16)
      case .x:
        ZStack {
          RoundedRectangle(cornerRadius: 4).fill(.black)
          Text("X").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 18, height: 18)
      case .generic:
        ZStack {
          Circle().fill(.black.opacity(0.55))
          Image(systemName: "link").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 20, height: 20)
      }
    }
    .padding(7)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
  }

  private var infoButton: some View {
    Button(action: onShowDetail) {
      Image(systemName: "info.circle.fill")
        .font(.system(size: 15))
        .foregroundStyle(.white, .black.opacity(0.45))
    }
    .buttonStyle(.plain)
    .padding(6)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .help("Notes, tags, and details")
  }

  private var thumbnail: NSImage? {
    guard let root, let rel = item.thumbnailRelativePath else { return nil }
    return NSImage(contentsOf: root.appendingPathComponent(rel))
  }

  private var videoURL: URL? {
    guard let root else { return nil }
    return root.appendingPathComponent(item.storedRelativePath)
  }
}

/// Coarse provider recognition by domain, purely cosmetic (a badge glyph) —
/// no network calls, no brand assets, just a handful of known hosts.
private enum LinkProvider {
  case youtube, x, generic

  static func detect(domain: String?) -> LinkProvider {
    guard let d = domain?.lowercased() else { return .generic }
    if d.contains("youtube.com") || d.contains("youtu.be") { return .youtube }
    if d.contains("x.com") || d.contains("twitter.com") { return .x }
    return .generic
  }
}

/// Silent, looping preview used while hovering a video card — mirrors the
/// FigJam/Pinterest hover-to-play convention. Playback controls live in the
/// detail view; this is preview-only.
private struct HoverVideoPreview: NSViewRepresentable {
  let url: URL

  final class Coordinator {
    var looper: AVPlayerLooper?
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> PlayerLayerView {
    let view = PlayerLayerView()
    let item = AVPlayerItem(url: url)
    let player = AVQueuePlayer()
    player.isMuted = true
    context.coordinator.looper = AVPlayerLooper(player: player, templateItem: item)
    view.player = player
    player.play()
    return view
  }

  func updateNSView(_ nsView: PlayerLayerView, context: Context) {}
}

private final class PlayerLayerView: NSView {
  private let playerLayer = AVPlayerLayer()

  var player: AVQueuePlayer? {
    get { playerLayer.player as? AVQueuePlayer }
    set { playerLayer.player = newValue }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer = playerLayer
    playerLayer.videoGravity = .resizeAspectFill
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - Helpers

/// Bridges the toolbar's light/dark choice to the actual NSWindow, since
/// SwiftUI's `.preferredColorScheme` doesn't do that on its own (see the call
/// site in `body`).
private struct WindowAppearanceSync: NSViewRepresentable {
  let scheme: ColorScheme?

  func makeNSView(context: Context) -> NSView {
    let view = NSView(frame: .zero)
    DispatchQueue.main.async { apply(to: view) }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    apply(to: nsView)
  }

  private func apply(to view: NSView) {
    guard let window = view.window else { return }
    switch scheme {
    case .dark: window.appearance = NSAppearance(named: .darkAqua)
    case .light: window.appearance = NSAppearance(named: .aqua)
    case nil: window.appearance = nil   // follow the system
    }
  }
}

private struct Identified: Identifiable { let id: String }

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
