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
//  Each distinct sound is listed once: a project's clips are grouped by kind
//  and name (the recorder writes a fresh variation per click, all "Click"),
//  Sound Studio shows each event's sound once (yours, else the built-in), and
//  the catalogue drops the same sound in a second format. Categories are the
//  sound's job — Click, Key, Copy, Delete, Whoosh… — and every item says how
//  many clips of this project use it.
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
  /// The sound's job: Click, Key, Copy, Delete, Whoosh…
  let category: String
  let source: Source
  let url: URL
  let duration: TimeInterval?
  let isFavorite: Bool
  /// The favourite's note ("drop logo"), the catalogue's pack and licence.
  let detail: String
  /// Clips of the open project using this sound.
  var usageCount: Int = 0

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

  static let soundStudioCategory = "Sound Studio"

  /// Sounds picked for product demos (the recorder's clicks, typing, the
  /// send): three clicks of one file — buttons, tags and choices, fields
  /// (played lower) — a continuous typing cut per typed run, a data load.
  static let demoSounds: [(file: String, name: String, category: String)] = [
    ("click-button", "Click · button", "Click"),
    ("click-tag", "Click · tag", "Click"),
    ("click-field", "Click · field", "Click"),
    ("typing-keyboard", "Typing", "Key"),
    ("data-load", "Data load", "Confirm"),
  ]

  /// The job a recorder kind does ("tap" → Click).
  static func job(forKind kind: String) -> String {
    switch kind.lowercased() {
    case "click", "tap", "press", "tag", "field", "softclick": "Click"
    case "key", "keys", "type", "typing", "keyboard", "softkey": "Key"
    case "whoosh", "swoosh", "swipe", "slide", "transition": "Whoosh"
    case "copy", "paste", "copied": "Copy"
    case "delete", "trash", "remove": "Delete"
    case "chime", "bell", "notify", "notification", "success", "done", "save", "confirm", "dataload": "Confirm"
    case "error", "fail", "failure": "Error"
    case "pop", "bubble": "Pop"
    case "music": "Music"
    case "", "sound": "Other"
    default: kind.prefix(1).uppercased() + kind.dropFirst().lowercased()
    }
  }

  /// The job of one of Matter's own event sounds.
  static func job(for sound: MatterSound) -> String {
    switch sound {
    case .capture: "Capture"
    case .cardAppear, .cardDismiss: "Whoosh"
    case .copy, .paste: "Copy"
    case .delete: "Delete"
    case .save, .done, .compressDone: "Confirm"
    case .recordStart, .recordPause, .recordResume, .recordStop: "Record"
    case .dictationStart, .dictationDone, .dictationCancel, .notesStart, .notesReady: "Voice"
    case .error: "Error"
    }
  }

  /// The catalogue's "use" (Italian, from STUDIO_SUONI.md) as a job.
  static func job(forCatalogUse use: String?, category: String?) -> String {
    switch use?.lowercased() {
    case "interfaccia": "Click"
    case "whoosh": "Whoosh"
    case "impatto": "Impact"
    case "glitch": "Glitch"
    case "drop": "Drop"
    case "riser": "Riser"
    case "atmosfera": "Atmosphere"
    case "musica": "Music"
    case "meccanico", "materia", "meccanico, materia": "Mechanical"
    default: category.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "Other"
    }
  }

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
    bundledSounds: [(event: MatterSound, url: URL)],
    videoProducerRoot: URL?
  ) -> Contents {
    var items: [VideoEditorSoundLibraryItem] = []
    var seen = Set<String>()
    func add(_ item: VideoEditorSoundLibraryItem) {
      guard seen.insert(item.url.standardizedFileURL.path).inserted else { return }
      items.append(item)
    }

    // This project: one entry per kind + name, however many clips use it.
    if let projectDirectory {
      var groups: [String: [VideoEditorSoundClip]] = [:]
      var order: [String] = []
      for clip in projectSounds where !clip.isMusic {
        let key = "\(clip.kind.lowercased())|\(clip.name)"
        if groups[key] == nil { order.append(key) }
        groups[key, default: []].append(clip)
      }
      for key in order {
        guard let clips = groups[key],
              let clip = clips.first(where: {
                FileManager.default.fileExists(atPath: projectDirectory.appendingPathComponent($0.file).path)
              })
        else { continue }
        var item = VideoEditorSoundLibraryItem(
          name: clip.name, category: job(forKind: clip.kind), source: .project,
          url: projectDirectory.appendingPathComponent(clip.file),
          duration: clip.duration, isFavorite: false, detail: L10n.VideoProject.inThisProject
        )
        item.usageCount = clips.count
        add(item)
      }
    }

    // Sound Studio: each event once — yours if you made one, else the built-in.
    var studioEvents = Set<String>()
    let studioFiles = (try? FileManager.default.contentsOfDirectory(
      at: soundStudioFolder, includingPropertiesForKeys: nil
    )) ?? []
    for url in studioFiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
    where ["wav", "aif", "aiff", "m4a", "mp3", "caf"].contains(url.pathExtension.lowercased()) {
      let base = url.deletingPathExtension().lastPathComponent
      let event = MatterSound(rawValue: base)
      if let event { studioEvents.insert(event.rawValue) }
      add(.init(
        name: event?.title ?? prettyName(base),
        category: event.map(job(for:)) ?? soundStudioCategory,
        source: .soundStudio, url: url, duration: VideoEditorSoundRenderer.fileDuration(url),
        isFavorite: false, detail: "Sound Studio · yours"
      ))
    }
    for sound in bundledSounds where !studioEvents.contains(sound.event.rawValue) {
      add(.init(
        name: sound.event.title, category: job(for: sound.event), source: .soundStudio, url: sound.url,
        duration: nil, isFavorite: false, detail: "Sound Studio · built-in"
      ))
    }

    // Demo sounds: the ones chosen for product videos, shipped with Matter.
    for sound in demoSounds {
      guard let url = Bundle.main.url(forResource: "Demo-\(sound.file)", withExtension: "wav", subdirectory: "Sounds")
        ?? Bundle.main.url(forResource: "Demo-\(sound.file)", withExtension: "wav")
      else { continue }
      add(.init(
        name: sound.name, category: sound.category, source: .soundStudio, url: url,
        duration: VideoEditorSoundRenderer.fileDuration(url), isFavorite: false, detail: "Matter · demo sounds"
      ))
    }

    var unavailable = 0
    if let videoProducerRoot {
      let catalog = catalogItems(videoProducerRoot: videoProducerRoot)
      catalog.items.forEach(add)
      unavailable = catalog.unavailableCount
    }

    // How many clips use each sound: sounds added from here are named after it.
    var usage: [String: Int] = [:]
    for clip in projectSounds where !clip.isMusic { usage[clip.name, default: 0] += 1 }
    for index in items.indices where items[index].source != .project {
      items[index].usageCount = usage[items[index].name] ?? 0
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
    // The same sound in two formats (a .wav and its .mp3) is listed once.
    var seenSounds = Set<String>()
    let ranked = entries.sorted { lhs, rhs in
      ((lhs["path"] as? String)?.lowercased().hasSuffix(".wav") ?? false)
        && !((rhs["path"] as? String)?.lowercased().hasSuffix(".wav") ?? false)
    }
    for entry in ranked {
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
      let name = entry["name"] as? String ?? url.deletingPathExtension().lastPathComponent
      let catalogCategory = (entry["cat"] as? String ?? pack ?? "Other").replacingOccurrences(of: "_", with: " ")
      guard seenSounds.insert("\(name.lowercased())|\(pack ?? "")|\(catalogCategory)").inserted else { continue }
      items.append(.init(
        name: name,
        category: job(forCatalogUse: entry["use"] as? String, category: entry["cat"] as? String ?? pack),
        source: .videoProducer,
        url: url,
        duration: entry["dur"] as? Double,
        isFavorite: favorite != nil,
        detail: [note, catalogCategory, pack, license].compactMap { $0 }.joined(separator: " · ")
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
