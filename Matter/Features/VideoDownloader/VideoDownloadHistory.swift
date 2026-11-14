//
//  VideoDownloadHistory.swift
//  Matter
//
//  What Download Video saved, with the link it came from: kept across
//  launches in Application Support, newest first. A download whose file has
//  left Downloads (deleted, moved) drops out on its own; "Remove from
//  history" drops one by hand and leaves the file where it is.
//

#if MATTER_PERSONAL || DEBUG

import AVFoundation
import AppKit
import Combine
import QuickLookThumbnailing
import SwiftUI

/// What a link is saved as: the video, or only its sound.
enum DownloadFormat: String, Codable, CaseIterable, Identifiable {
  case video, mp3, wav

  var id: String { rawValue }
  var label: String { self == .video ? "Video" : rawValue.uppercased() }
  /// The badge on a saved file.
  var badge: String { self == .video ? "MP4" : rawValue.uppercased() }
  var isAudio: Bool { self != .video }

  var hint: String {
    switch self {
    case .video: "Saved to Downloads as MP4. Public posts need no login."
    case .mp3: "Only the sound, as MP3 at the best quality the site has."
    case .wav: "Only the sound, as WAV: uncompressed, ready for the Video Editor or Sound Studio."
    }
  }
}

struct DownloadRecord: Codable, Identifiable, Equatable {
  var id = UUID()
  let link: String
  let title: String
  let path: String
  let format: DownloadFormat
  let bytes: Int64
  var duration: Double?
  let date: Date

  var file: URL { URL(fileURLWithPath: path) }
  var host: String {
    guard let host = URL(string: link)?.host?.lowercased() else { return "" }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }
}

@MainActor
final class VideoDownloadHistory: ObservableObject {
  @Published private(set) var records: [DownloadRecord] = []
  /// The last one removed by hand, for Undo.
  @Published private(set) var removed: (record: DownloadRecord, index: Int)?
  @Published private(set) var thumbnails: [UUID: NSImage] = [:]

  private let url: URL = {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return support.appendingPathComponent("Matter/download-history.json")
  }()

  init() {
    if let data = try? Data(contentsOf: url) {
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      records = (try? decoder.decode([DownloadRecord].self, from: data)) ?? []
    }
    prune()
  }

  func add(link: String, title: String?, file: URL, format: DownloadFormat) {
    let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    let record = DownloadRecord(
      link: link,
      title: title?.isEmpty == false ? title! : file.deletingPathExtension().lastPathComponent,
      path: file.path, format: format, bytes: bytes, date: Date()
    )
    records.removeAll { $0.path == record.path }
    records.insert(record, at: 0)
    removed = nil
    save()
    Task {
      guard let duration = try? await AVURLAsset(url: file).load(.duration).seconds, duration.isFinite,
            let index = records.firstIndex(where: { $0.id == record.id }) else { return }
      records[index].duration = duration
      save()
    }
  }

  func remove(_ record: DownloadRecord) {
    guard let index = records.firstIndex(of: record) else { return }
    records.remove(at: index)
    removed = (record, index)
    save()
  }

  func undoRemove() {
    guard let removed else { return }
    records.insert(removed.record, at: min(removed.index, records.count))
    self.removed = nil
    save()
  }

  /// Drops the downloads whose file is gone; called when the list shows.
  func prune() {
    let kept = records.filter { FileManager.default.fileExists(atPath: $0.path) }
    guard kept.count != records.count else { return }
    records = kept
    save()
  }

  func loadThumbnail(for record: DownloadRecord) {
    guard !record.format.isAudio, thumbnails[record.id] == nil else { return }
    let request = QLThumbnailGenerator.Request(
      fileAt: record.file, size: CGSize(width: 192, height: 108),
      scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail
    )
    Task {
      guard let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return }
      thumbnails[record.id] = thumbnail.nsImage
    }
  }

  private func save() {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(records) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url, options: .atomic)
  }
}

// MARK: - List

/// The history under the link field: one row per download, the one running on top.
struct DownloadHistoryList: View {
  @ObservedObject var history: VideoDownloadHistory
  @ObservedObject var model: VideoDownloadModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
      HStack(spacing: 10) {
        Text("DOWNLOADED")
          .font(.system(size: 11, weight: .medium, design: .monospaced))
          .foregroundStyle(.white.opacity(0.45))
        Text("\(history.records.count + (model.isWorking ? 1 : 0))")
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.white.opacity(0.35))
      }

      if let removed = history.removed {
        HStack(spacing: 10) {
          Text("Removed “\(removed.record.title)” from the history. The file stays in Downloads.")
            .lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 8)
          rowButton("Undo", icon: "arrow.uturn.backward") { history.undoRemove() }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.06)))
      }

      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if model.isWorking { runningRow }
          ForEach(history.records) { record in
            DownloadRow(record: record, history: history, model: model)
          }
          if history.records.isEmpty && !model.isWorking {
            Text("What you download shows up here, with its link, for as long as the file is in Downloads.")
              .font(.system(size: 12.5))
              .foregroundStyle(.white.opacity(0.4))
              .padding(.vertical, 6)
          }
        }
      }
    }
    .onAppear { history.prune() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in history.prune() }
  }

  private var runningRow: some View {
    HStack(spacing: 14) {
      Thumb(image: nil, audio: model.runningFormat.isAudio, duration: nil)
      VStack(alignment: .leading, spacing: 4) {
        Text(model.title ?? model.runningHost)
          .font(.system(size: 13.5)).foregroundStyle(.white).lineLimit(1)
        HStack(spacing: 6) {
          Badge(text: model.runningFormat.badge)
          Text(model.statusLine)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.white.opacity(0.55))
        Group {
          if let progress = model.progress { ProgressView(value: progress) } else { ProgressView().progressViewStyle(.linear) }
        }
        .tint(Color(red: 0.24, green: 0.52, blue: 1))
        .frame(maxWidth: 320)
      }
      Spacer(minLength: 8)
      rowButton("Cancel", icon: "xmark") { model.cancel() }
    }
    .padding(.vertical, 10).padding(.horizontal, 8)
  }
}

private struct DownloadRow: View {
  let record: DownloadRecord
  @ObservedObject var history: VideoDownloadHistory
  @ObservedObject var model: VideoDownloadModel
  @State private var hovering = false

  private static let size = ByteCountFormatter()

  var body: some View {
    HStack(spacing: 14) {
      Thumb(image: history.thumbnails[record.id], audio: record.format.isAudio, duration: record.duration)
        .onAppear { history.loadThumbnail(for: record) }
      VStack(alignment: .leading, spacing: 4) {
        Text(record.title)
          .font(.system(size: 13.5)).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
        HStack(spacing: 6) {
          Badge(text: record.format.badge)
          Text([record.host, Self.size.string(fromByteCount: record.bytes), Self.when(record.date)]
            .filter { !$0.isEmpty }.joined(separator: " · "))
            .lineLimit(2)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.white.opacity(0.42))
      }
      .layoutPriority(1)
      Spacer(minLength: 8)
      rowButton("Show in Finder", icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([record.file]) }
      rowButton("Copy link", icon: "doc.on.doc") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.link, forType: .string)
      }
      Menu {
        Button("Open the original post") { if let url = URL(string: record.link) { NSWorkspace.shared.open(url) } }
        ForEach(DownloadFormat.allCases.filter { $0 != record.format }) { format in
          Button("Download again as \(format.badge)") { model.download(record.link, as: format) }
            .disabled(model.isWorking)
        }
        Divider()
        Button("Remove from history") { history.remove(record) }
      } label: {
        Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .foregroundStyle(.white.opacity(0.7))
      .accessibilityLabel("More for “\(record.title)”")
    }
    .padding(.vertical, 10).padding(.horizontal, 8)
    .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(hovering ? 0.04 : 0)))
    .onHover { hovering = $0 }
    .contextMenu {
      Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([record.file]) }
      Button("Open the original post") { if let url = URL(string: record.link) { NSWorkspace.shared.open(url) } }
    }
  }

  /// "Today 14:02", "Yesterday 18:44", then "Wed 12 Nov".
  private static func when(_ date: Date) -> String {
    let calendar = Calendar.current
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDateInToday(date) { return "Today \(time)" }
    if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
    return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
  }
}

/// 16:9 preview: the video's first frame, or a waveform for sound only.
private struct Thumb: View {
  let image: NSImage?
  let audio: Bool
  let duration: Double?

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.09))
      if let image {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
      } else if audio {
        Image(systemName: "waveform").font(.system(size: 22)).foregroundStyle(.white.opacity(0.7))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      if let duration {
        Text(Self.clock(duration))
          .font(.system(size: 10, weight: .medium, design: .monospaced))
          .padding(.horizontal, 4).padding(.vertical, 1)
          .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.7)))
          .padding(4)
      }
    }
    .frame(width: 96, height: 54)
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  private static func clock(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
  }
}

private struct Badge: View {
  let text: String
  var body: some View {
    Text(text)
      .foregroundStyle(.white.opacity(0.7))
      .padding(.horizontal, 4)
      .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.18)))
  }
}

private func rowButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
  Button(action: action) {
    Label(title, systemImage: icon)
      .font(.system(size: 12, weight: .medium))
      .padding(.horizontal, 10)
      .frame(height: 28)
      .contentShape(Capsule())
  }
  .buttonStyle(.plain)
  .foregroundStyle(.white.opacity(0.7))
  .fixedSize()
}

#endif
