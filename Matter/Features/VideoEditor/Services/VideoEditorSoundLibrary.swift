//
//  VideoEditorSoundLibrary.swift
//  Matter
//
//  Every sound the editor can add to a project, from three places:
//
//    This project    the files its clips already use
//    Sound Studio    the sounds made in Sound Studio for Matter's events
//                    (Application Support/Matter/Sounds) and the built-in ones
//    Video Producer  studio/library/catalog.json: the sound drive's catalogue
//                    (root on the external disk) plus studio/library/sound/
//                    matter, where Sound Studio sends its sounds; favourites
//                    from favorites.json ({ path: { note, at } })
//
//  Items whose file is not reachable (the drive is not mounted) are left out
//  and counted, so the sheet can say why.
//

import Foundation

nonisolated struct VideoEditorSoundLibraryItem: Identifiable, Hashable {
  enum Source: Int, Hashable {
    case project
    case soundStudio
    case videoProducer
  }

  /// The file's path: stable across reloads.
  var id: String { url.path }
  let name: String
  /// Catalogue category, or the source's own name.
  let category: String
  let source: Source
  let url: URL
  let duration: TimeInterval?
  let isFavorite: Bool
  /// The favourite's note ("drop logo"), the catalogue's pack and licence.
  let detail: String

  func matches(_ query: String) -> Bool {
    guard !query.isEmpty else { return true }
    let needle = query.lowercased()
    return name.lowercased().contains(needle)
      || category.lowercased().contains(needle)
      || detail.lowercased().contains(needle)
  }
}

nonisolated enum VideoEditorSoundLibrary {
  struct Contents {
    var items: [VideoEditorSoundLibraryItem]
    /// Catalogue entries skipped because their file is not reachable.
    var unavailableCount: Int
  }

  static let projectCategory = "This project"
  static let soundStudioCategory = "Sound Studio"

  /// The default Video Producer folder, used when Camera Studio has not been
  /// pointed at one.
  static var defaultVideoProducerRoot: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Documents/LowCoding/Omar/Workbench/Video_Producer", isDirectory: true)
  }

  static func load(
    projectDirectory: URL?,
    projectSounds: [VideoEditorSoundClip],
    soundStudioFolder: URL,
    bundledSounds: [(name: String, url: URL)],
    videoProducerRoot: URL?
  ) -> Contents {
    var items: [VideoEditorSoundLibraryItem] = []
    var seen = Set<String>()
    func add(_ item: VideoEditorSoundLibraryItem) {
      guard seen.insert(item.url.standardizedFileURL.path).inserted else { return }
      items.append(item)
    }

    if let projectDirectory {
      for clip in projectSounds where !clip.isMusic {
        let url = projectDirectory.appendingPathComponent(clip.file)
        guard FileManager.default.fileExists(atPath: url.path) else { continue }
        add(.init(
          name: clip.name, category: projectCategory, source: .project, url: url,
          duration: clip.duration, isFavorite: false, detail: clip.kind
        ))
      }
    }

    let studioFiles = (try? FileManager.default.contentsOfDirectory(
      at: soundStudioFolder, includingPropertiesForKeys: nil
    )) ?? []
    for url in studioFiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
    where ["wav", "aif", "aiff", "m4a", "mp3", "caf"].contains(url.pathExtension.lowercased()) {
      add(.init(
        name: MatterSound(rawValue: url.deletingPathExtension().lastPathComponent)?.title
          ?? prettyName(url.deletingPathExtension().lastPathComponent),
        category: soundStudioCategory,
        source: .soundStudio, url: url, duration: VideoEditorSoundRenderer.fileDuration(url),
        isFavorite: false, detail: "Yours"
      ))
    }
    for sound in bundledSounds {
      add(.init(
        name: sound.name, category: soundStudioCategory, source: .soundStudio, url: sound.url,
        duration: nil, isFavorite: false, detail: "Built-in"
      ))
    }

    var unavailable = 0
    if let videoProducerRoot {
      let catalog = catalogItems(videoProducerRoot: videoProducerRoot)
      catalog.items.forEach(add)
      unavailable = catalog.unavailableCount
    }

    // Favourites first, then this project, Sound Studio, the catalogue.
    items.sort { lhs, rhs in
      if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
      if lhs.source != rhs.source { return lhs.source.rawValue < rhs.source.rawValue }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
    return Contents(items: items, unavailableCount: unavailable)
  }

  /// catalog.json + favorites.json of a Video Producer folder.
  static func catalogItems(videoProducerRoot: URL) -> Contents {
    let library = videoProducerRoot.appendingPathComponent("studio/library", isDirectory: true)
    guard let data = try? Data(contentsOf: library.appendingPathComponent("catalog.json")),
          let catalog = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let entries = catalog["items"] as? [[String: Any]]
    else { return Contents(items: [], unavailableCount: 0) }

    let favorites = (try? Data(contentsOf: library.appendingPathComponent("favorites.json")))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    let root = (catalog["root"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
    let rootIsReachable = root.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    let matterFolder = library.appendingPathComponent("sound", isDirectory: true)

    var items: [VideoEditorSoundLibraryItem] = []
    var unavailable = 0
    for entry in entries {
      guard let path = entry["path"] as? String else { continue }
      // Sounds sent from Sound Studio live next to the catalogue, the rest on the drive.
      let url: URL
      if path.hasPrefix("matter/") {
        url = matterFolder.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { unavailable += 1; continue }
      } else if let root, rootIsReachable {
        url = root.appendingPathComponent(path)
      } else {
        unavailable += 1
        continue
      }
      let favorite = favorites[path] as? [String: Any]
      let pack = entry["pack"] as? String
      let license = entry["license"] as? String
      let note = (favorite?["note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      items.append(.init(
        name: entry["name"] as? String ?? url.deletingPathExtension().lastPathComponent,
        category: (entry["cat"] as? String ?? pack ?? "Other").replacingOccurrences(of: "_", with: " "),
        source: .videoProducer,
        url: url,
        duration: entry["dur"] as? Double,
        isFavorite: favorite != nil,
        detail: [note, pack, license].compactMap { $0 }.joined(separator: " · ")
      ))
    }
    return Contents(items: items, unavailableCount: unavailable)
  }

  /// "card-appear" → "Card appear".
  static func prettyName(_ raw: String) -> String {
    let spaced = raw.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
    return spaced.prefix(1).uppercased() + spaced.dropFirst()
  }
}
