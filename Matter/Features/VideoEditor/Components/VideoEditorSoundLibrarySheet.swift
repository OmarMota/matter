//
//  VideoEditorSoundLibrarySheet.swift
//  Matter
//
//  The sound library, as a sheet over the editor. Search, a category filter,
//  favourites first; click a sound to hear it. Two modes:
//
//    Add       "Add at Playhead" (or "Add as Music") copies the file into the
//              project and places it.
//    Replace   the sound being replaced and the candidate side by side, both
//              playable; "Replace N clips" swaps the file of every clip that
//              uses the old sound (or only this clip), keeping each clip's
//              start, volume and preset. One undo step.
//

import AVFoundation
import Combine
import SwiftUI

@MainActor
final class VideoEditorSoundAudition: ObservableObject {
  @Published private(set) var playingURL: URL?
  private var player: AVAudioPlayer?

  func toggle(_ url: URL) {
    if playingURL == url {
      stop()
      return
    }
    player?.stop()
    player = try? AVAudioPlayer(contentsOf: url)
    player?.play()
    playingURL = player == nil ? nil : url
  }

  func stop() {
    player?.stop()
    player = nil
    playingURL = nil
  }
}

struct VideoEditorSoundLibrarySheet: View {
  @ObservedObject var state: VideoEditorState
  let request: VideoEditorSoundLibraryRequest

  @Environment(\.dismiss) private var dismiss
  @StateObject private var audition = VideoEditorSoundAudition()
  @State private var contents = VideoEditorSoundLibrary.Contents(items: [], unavailableCount: 0)
  @State private var isLoading = true
  @State private var query = ""
  @State private var category = Self.allCategory
  @State private var selectedID: String?
  @State private var onlyThisClip = false
  @State private var errorMessage: String?

  private static let allCategory = "All"
  private static let favoritesCategory = "★ Favourites"
  private static let inProjectCategory = L10n.VideoProject.inThisProject

  var body: some View {
    VStack(spacing: 0) {
      header
      Rectangle().fill(EditorBrand.hairline).frame(height: 1)
      filters
      list
      Rectangle().fill(EditorBrand.hairline).frame(height: 1)
      footer
    }
    .frame(width: 680, height: 600)
    .background(EditorBrand.panel)
    .environment(\.colorScheme, .dark)
    .task { await load() }
    .onDisappear { audition.stop() }
  }

  // MARK: - Header

  @ViewBuilder
  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(isReplacing ? L10n.VideoProject.replaceTitle : L10n.VideoProject.libraryTitle)
        .font(EditorBrand.sans(15, weight: .semibold))
        .foregroundStyle(EditorBrand.chalk)
      if case .replace(let id) = request, let current = state.soundClips.first(where: { $0.id == id }) {
        HStack(spacing: 12) {
          soundChip(
            caption: L10n.VideoProject.currentSound,
            name: current.name,
            url: state.project?.fileURL(for: current)
          )
          Image(systemName: "arrow.right").foregroundStyle(EditorBrand.ink40)
          soundChip(
            caption: L10n.VideoProject.newSound,
            name: selectedItem?.name ?? "—",
            url: selectedItem?.url
          )
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
  }

  private func soundChip(caption: String, name: String, url: URL?) -> some View {
    HStack(spacing: 8) {
      playButton(url)
      VStack(alignment: .leading, spacing: 1) {
        EditorCaption(text: caption)
        Text(name).font(EditorBrand.sans(12.5)).foregroundStyle(EditorBrand.chalk).lineLimit(1)
      }
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(EditorBrand.deep, in: Radius.rect(Radius.tile))
  }

  // MARK: - Filters

  private var filters: some View {
    HStack(spacing: 8) {
      TextField(L10n.VideoProject.searchSounds, text: $query)
        .textFieldStyle(.plain)
        .font(EditorBrand.sans(12.5))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(EditorBrand.deep, in: Radius.controlRect(forHeight: 30))
        .overlay(Radius.controlRect(forHeight: 30).strokeBorder(EditorBrand.hairline, lineWidth: 1))
      Picker("", selection: $category) {
        ForEach(categories, id: \.self) { Text($0).tag($0) }
      }
      .labelsHidden()
      .frame(width: 200)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private var categories: [String] {
    var counts: [String: Int] = [:]
    for item in contents.items { counts[item.category, default: 0] += 1 }
    let jobs = counts.keys.sorted { counts[$0, default: 0] > counts[$1, default: 0] }
    let inProject = contents.items.contains { $0.usageCount > 0 } ? [Self.inProjectCategory] : []
    return [Self.allCategory, Self.favoritesCategory] + inProject + jobs
  }

  private var filteredItems: [VideoEditorSoundLibraryItem] {
    contents.items.filter { item in
      let inCategory = switch category {
      case Self.allCategory: true
      case Self.favoritesCategory: item.isFavorite
      case Self.inProjectCategory: item.usageCount > 0
      default: item.category == category
      }
      return inCategory && item.matches(query)
    }
  }

  // MARK: - List

  @ViewBuilder
  private var list: some View {
    if isLoading {
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      let items = filteredItems
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(items) { item in
            row(item)
          }
        }
      }
      .overlay {
        if items.isEmpty {
          Text(L10n.VideoProject.noSoundsFound)
            .font(EditorBrand.sans(12))
            .foregroundStyle(EditorBrand.ink50)
        }
      }
    }
  }

  private func row(_ item: VideoEditorSoundLibraryItem) -> some View {
    let isSelected = item.id == selectedID
    return HStack(spacing: 10) {
      playButton(item.url)
      Image(systemName: item.isFavorite ? "star.fill" : "star")
        .font(.system(size: 10))
        .foregroundStyle(item.isFavorite ? EditorBrand.chalk : EditorBrand.ink(0.2))
      VStack(alignment: .leading, spacing: 1) {
        Text(item.name)
          .font(EditorBrand.sans(12.5, weight: isSelected ? .semibold : .medium))
          .foregroundStyle(EditorBrand.chalk)
          .lineLimit(1)
        Text(([item.category] + (item.detail.isEmpty ? [] : [item.detail])).joined(separator: " · "))
          .font(EditorBrand.sans(11))
          .foregroundStyle(EditorBrand.quiet)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      if item.usageCount > 0 {
        Text(L10n.VideoProject.usedByClips(item.usageCount))
          .font(EditorBrand.sans(11))
          .foregroundStyle(EditorBrand.ink94)
          .padding(.horizontal, 7)
          .frame(height: 18)
          .background(EditorBrand.ink(0.08), in: Capsule())
      }
      if let duration = item.duration {
        Text(String(format: "%.2f s", duration))
          .font(EditorBrand.mono(11))
          .foregroundStyle(EditorBrand.quiet)
      }
    }
    .padding(.horizontal, 16)
    .frame(height: 38)
    .background(isSelected ? EditorBrand.ink(0.1) : Color.clear)
    .overlay(alignment: .leading) {
      if isSelected { Rectangle().fill(EditorBrand.selection).frame(width: 2) }
    }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) {
      selectedID = item.id
      confirm()
    }
    .onTapGesture {
      selectedID = item.id
      audition.toggle(item.url)
    }
  }

  private func playButton(_ url: URL?) -> some View {
    Button {
      if let url { audition.toggle(url) }
    } label: {
      Image(systemName: audition.playingURL == url && url != nil ? "stop.fill" : "play.fill")
        .font(.system(size: 9, weight: .semibold))
    }
    .buttonStyle(EditorIconButtonStyle(size: 24))
    .disabled(url == nil)
  }

  // MARK: - Footer

  private var footer: some View {
    HStack(spacing: 10) {
      if contents.unavailableCount > 0 {
        Text(L10n.VideoProject.unavailableSounds(contents.unavailableCount))
          .font(EditorBrand.sans(11))
          .foregroundStyle(EditorBrand.ink40)
          .lineLimit(2)
      }
      if let errorMessage {
        Text(errorMessage).font(EditorBrand.sans(11)).foregroundStyle(MenuPanelStyle.rec).lineLimit(2)
      }
      Spacer()
      if case .replace(let id) = request {
        Toggle(L10n.VideoProject.onlyThisClip, isOn: $onlyThisClip)
          .toggleStyle(.checkbox)
          .font(EditorBrand.sans(12))
        Button(L10n.Common.cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(L10n.VideoProject.replaceClips(onlyThisClip ? 1 : state.soundsSharingSound(with: id).count)) {
          confirm()
        }
        .buttonStyle(EditorSlabButtonStyle())
        .keyboardShortcut(.defaultAction)
        .disabled(selectedItem == nil)
      } else {
        Button(L10n.Common.cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(L10n.VideoProject.addAsMusic) { confirm(asMusic: true) }
          .disabled(selectedItem == nil)
        Button(L10n.VideoProject.addAtPlayhead) { confirm() }
          .buttonStyle(EditorSlabButtonStyle())
          .keyboardShortcut(.defaultAction)
          .disabled(selectedItem == nil)
      }
    }
    .padding(14)
  }

  // MARK: - Actions

  private var isReplacing: Bool {
    if case .replace = request { return true }
    return false
  }

  private var selectedItem: VideoEditorSoundLibraryItem? {
    contents.items.first { $0.id == selectedID }
  }

  private func confirm(asMusic: Bool = false) {
    guard let item = selectedItem else { return }
    audition.stop()
    do {
      switch request {
      case .add(let time, let track):
        if asMusic {
          try state.addMusic(from: item.url)
        } else {
          try state.addSound(from: item.url, atSequence: time, name: item.name, track: track)
        }
      case .replace(let id):
        try state.replaceSound(id: id, with: item.url, onlyThisClip: onlyThisClip, name: item.name)
      }
      dismiss()
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func load() async {
    let projectDirectory = state.project?.directoryURL
    let projectSounds = state.soundClips
    let studioFolder = MatterSound.folder
    let bundled = MatterSound.allCases.compactMap { sound in sound.bundledURL.map { (sound, $0) } }
    let root = VideoProducerLocation.url ?? {
      let fallback = VideoEditorSoundLibrary.defaultVideoProducerRoot
      return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }()
    let loaded = await Task.detached(priority: .userInitiated) {
      VideoEditorSoundLibrary.load(
        projectDirectory: projectDirectory,
        projectSounds: projectSounds,
        soundStudioFolder: studioFolder,
        bundledSounds: bundled,
        videoProducerRoot: root
      )
    }.value
    contents = loaded
    isLoading = false
  }
}
