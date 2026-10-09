//
//  VideoEditorProjectStore.swift
//  Matter
//
//  Imported video projects, in Matter's own storage:
//
//    ~/Library/Application Support/Matter/Projects/<uuid>/
//      project.json, video.mp4, sounds/…   the bundle, copied as it was
//      matter.json                         where it came from + the edit recipe
//      matter-thumbnail.jpg                for the Projects list
//      matter-cache/<hash>.wav             sounds rendered with a preset
//
//  The bundle is copied, never referenced: the recorder can overwrite or delete
//  its folder and the project still opens. The edit recipe lives in the project
//  (not in VideoEditorSessions) because that store is keyed by a capture's path
//  and swept with History; a project is kept until the user deletes it.
//

import AppKit
import AVFoundation
import Combine
import Foundation

@MainActor
final class VideoEditorProjectStore: ObservableObject {
  static let shared = VideoEditorProjectStore()

  /// Newest first.
  @Published private(set) var projects: [VideoEditorProject] = []

  nonisolated let rootDirectory: URL

  init(rootDirectory: URL = VideoEditorProjectStore.defaultRootDirectory()) {
    self.rootDirectory = rootDirectory
    reload()
  }

  nonisolated static func defaultRootDirectory() -> URL {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return appSupport
      .appendingPathComponent("Matter", isDirectory: true)
      .appendingPathComponent("Projects", isDirectory: true)
  }

  // MARK: - Listing

  func reload() {
    projects = Self.readProjects(in: rootDirectory)
  }

  nonisolated static func readProjects(in root: URL) -> [VideoEditorProject] {
    let directories = (try? FileManager.default.contentsOfDirectory(
      at: root,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    )) ?? []
    return directories
      .compactMap { directory in
        readRecord(in: directory).map { VideoEditorProject(record: $0, directoryURL: directory) }
      }
      .sorted { $0.record.updatedAt > $1.record.updatedAt }
  }

  func project(id: UUID) -> VideoEditorProject? {
    projects.first { $0.id == id } ?? {
      let directory = rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
      return Self.readRecord(in: directory).map { VideoEditorProject(record: $0, directoryURL: directory) }
    }()
  }

  /// The project a video file belongs to (its own copy in the store), if any.
  func project(forVideoAt url: URL) -> VideoEditorProject? {
    let path = url.standardizedFileURL.path
    guard path.hasPrefix(rootDirectory.standardizedFileURL.path + "/") else { return nil }
    return projects.first { $0.videoURL.standardizedFileURL.path == path }
  }

  /// An earlier import of the same recording: same bundle path, same createdAt.
  func existingProject(forBundleAt bundleURL: URL, manifest: VideoProjectManifest) -> VideoEditorProject? {
    let path = bundleURL.standardizedFileURL.path
    return projects.first { project in
      project.record.sourceBundlePath == path && project.record.createdAt == manifest.createdAt
    }
  }

  // MARK: - Import

  /// Read and check a bundle's manifest without copying anything.
  nonisolated static func readManifest(inBundle bundleURL: URL) throws -> VideoProjectManifest {
    let manifestURL = bundleURL.appendingPathComponent(VideoProjectManifest.fileName)
    guard let data = try? Data(contentsOf: manifestURL) else {
      throw VideoProjectManifest.ManifestError.notAProject
    }
    let manifest = try VideoProjectManifest.decode(data)
    try manifest.validateFiles(in: bundleURL)
    return manifest
  }

  /// Copy the bundle into the store and write its record. The copy happens off
  /// the main actor; the list updates when it is done.
  func importBundle(at bundleURL: URL) async throws -> VideoEditorProject {
    let root = rootDirectory
    let project = try await Task.detached(priority: .userInitiated) {
      try await Self.importBundle(at: bundleURL, into: root)
    }.value
    reload()
    let thumbnailURL = project.thumbnailURL
    let videoURL = project.videoURL
    Task.detached(priority: .utility) {
      await Self.writeThumbnail(for: videoURL, to: thumbnailURL)
      await MainActor.run { [weak self] in self?.reload() }
    }
    DiagnosticLogger.shared.log(.info, .editor, "Video project imported", context: [
      "title": project.record.title,
      "sounds": "\(project.record.importedSounds.count)",
    ])
    return project
  }

  nonisolated static func importBundle(at bundleURL: URL, into root: URL) async throws -> VideoEditorProject {
    let manifest = try readManifest(inBundle: bundleURL)
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

    let id = UUID()
    let staging = root.appendingPathComponent(".\(id.uuidString).importing", isDirectory: true)
    let destination = root.appendingPathComponent(id.uuidString, isDirectory: true)
    do {
      try fileManager.copyItem(at: bundleURL, to: staging)

      var durations: [String: TimeInterval] = [:]
      for file in Set((manifest.sounds ?? []).map(\.file) + [manifest.music?.file].compactMap { $0 }) {
        let url = staging.appendingPathComponent(file)
        if let duration = VideoEditorSoundRenderer.fileDuration(url) {
          durations[file] = duration
        } else {
          durations[file] = await mediaDuration(url)
        }
      }
      var videoDuration = manifest.duration ?? 0
      if videoDuration <= 0 {
        videoDuration = await mediaDuration(staging.appendingPathComponent(manifest.video)) ?? 0
      }

      let record = VideoProjectRecord(
        id: id,
        manifest: manifest,
        sourceBundlePath: bundleURL.standardizedFileURL.path,
        duration: videoDuration,
        importedSounds: manifest.soundClips(durations: durations)
      )
      try writeRecord(record, in: staging)
      try fileManager.moveItem(at: staging, to: destination)
      return VideoEditorProject(record: record, directoryURL: destination)
    } catch {
      try? fileManager.removeItem(at: staging)
      throw error
    }
  }

  // MARK: - Saving

  /// Save the edit recipe into the project. Returns false when the write failed.
  @discardableResult
  func saveEditState(_ editState: PersistedVideoEditorEditState, for projectID: UUID) -> Bool {
    guard let project = project(id: projectID) else { return false }
    var record = project.record
    guard record.editState != editState else { return true }
    record.editState = editState
    record.updatedAt = Date()
    do {
      try Self.writeRecord(record, in: project.directoryURL)
      if let index = projects.firstIndex(where: { $0.id == projectID }) {
        projects[index].record = record
        projects.sort { $0.record.updatedAt > $1.record.updatedAt }
      } else {
        reload()
      }
      return true
    } catch {
      DiagnosticLogger.shared.logError(.editor, error, "Video project save failed")
      return false
    }
  }

  /// Move a project to the Trash (recoverable from Finder).
  func delete(_ project: VideoEditorProject) {
    do {
      try FileManager.default.trashItem(at: project.directoryURL, resultingItemURL: nil)
    } catch {
      DiagnosticLogger.shared.logError(.editor, error, "Video project delete failed")
    }
    reload()
  }

  func revealInFinder(_ project: VideoEditorProject) {
    NSWorkspace.shared.activateFileViewerSelecting([project.directoryURL])
  }

  // MARK: - Records

  nonisolated static func readRecord(in directory: URL) -> VideoProjectRecord? {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent(VideoProjectRecord.fileName)) else {
      return nil
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let record = try? decoder.decode(VideoProjectRecord.self, from: data),
          record.schemaVersion <= VideoProjectRecord.currentSchemaVersion
    else { return nil }
    return record
  }

  nonisolated static func writeRecord(_ record: VideoProjectRecord, in directory: URL) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    try encoder.encode(record).write(
      to: directory.appendingPathComponent(VideoProjectRecord.fileName),
      options: .atomic
    )
  }

  // MARK: - Media

  nonisolated static func mediaDuration(_ url: URL) async -> TimeInterval? {
    guard let duration = try? await AVURLAsset(url: url).load(.duration) else { return nil }
    let seconds = CMTimeGetSeconds(duration)
    return seconds.isFinite && seconds > 0 ? seconds : nil
  }

  nonisolated static func writeThumbnail(for videoURL: URL, to outputURL: URL) async {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: videoURL))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 480, height: 480)
    let time = CMTime(seconds: 1, preferredTimescale: 600)
    guard let image = try? await generator.image(at: time).image else { return }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return }
    try? data.write(to: outputURL, options: .atomic)
  }
}
