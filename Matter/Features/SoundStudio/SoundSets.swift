//
//  SoundSets.swift
//  Matter
//
//  A sound set is a whole palette: one sound per Matter event. The sounds
//  you assign in Sound Studio are the working set; saving it keeps a copy
//  under a name (suggested by the on-device model from what the sounds are
//  like), and applying a set makes its sounds Matter's again. Events a set
//  doesn't cover go back to the built-in sounds.
//
//  Application Support/Matter/SoundSets/<id>/set.json + <event>.wav
//

import Foundation

/// What a sound was made from, kept next to it (<event>.json) so a set can
/// be described and named.
nonisolated struct SoundRecipe: Codable, Sendable {
  var variant: String
  var generated: Bool
  var pitchHz: Double
  var duration: Double
  var timbre: Double
  var brightness: Double
  var punch: Double
  var space: Double

  /// "pluck, 820 Hz, 0.12 s, bright, edgy"
  var summary: String {
    var words = [variant, pitchHz > 0 ? "\(Int(pitchHz)) Hz" : "unpitched", String(format: "%.2f s", duration)]
    words.append(brightness > 70 ? "bright" : brightness < 35 ? "dark" : "mid")
    words.append(timbre > 60 ? "edgy" : timbre < 25 ? "pure" : "warm")
    if punch > 40 { words.append("punchy") }
    if space > 15 { words.append("roomy") }
    if generated { words.append("generated") } else { words.append("from a voice") }
    return words.joined(separator: ", ")
  }
}

nonisolated struct SoundSet: Codable, Identifiable, Sendable {
  var id: String
  var name: String
  var created: Date
  var sounds: [String] // MatterSound raw values included
}

@MainActor
enum SoundSets {
  static var folder: URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return support.appendingPathComponent("Matter/SoundSets", isDirectory: true)
  }

  static func list() -> [SoundSet] {
    let fm = FileManager.default
    guard let dirs = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return dirs.compactMap { dir in
      guard let data = try? Data(contentsOf: dir.appendingPathComponent("set.json")) else { return nil }
      return try? decoder.decode(SoundSet.self, from: data)
    }
    .sorted { $0.created > $1.created }
  }

  /// Copies the working set (every event with a sound of yours) under `name`.
  static func saveWorkingSet(named name: String) throws -> SoundSet {
    let fm = FileManager.default
    let included = MatterSound.allCases.filter(\.hasCustom)
    let set = SoundSet(id: UUID().uuidString, name: name, created: Date(), sounds: included.map(\.rawValue))
    let dir = folder.appendingPathComponent(set.id, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    for sound in included {
      try fm.copyItem(at: sound.customURL, to: dir.appendingPathComponent("\(sound.rawValue).wav"))
      let recipe = sound.customURL.deletingPathExtension().appendingPathExtension("json")
      if fm.fileExists(atPath: recipe.path) {
        try? fm.copyItem(at: recipe, to: dir.appendingPathComponent("\(sound.rawValue).json"))
      }
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted]
    try encoder.encode(set).write(to: dir.appendingPathComponent("set.json"))
    return set
  }

  /// Makes the set's sounds Matter's; events it doesn't cover go back to
  /// the built-in ones.
  static func apply(_ set: SoundSet) {
    let dir = folder.appendingPathComponent(set.id, isDirectory: true)
    for sound in MatterSound.allCases {
      sound.resetCustom()
      let file = dir.appendingPathComponent("\(sound.rawValue).wav")
      guard FileManager.default.fileExists(atPath: file.path) else { continue }
      try? sound.setCustom(from: file)
      let recipe = dir.appendingPathComponent("\(sound.rawValue).json")
      try? FileManager.default.copyItem(at: recipe, to: sound.customURL.deletingPathExtension().appendingPathExtension("json"))
    }
  }

  static func delete(_ set: SoundSet) {
    try? FileManager.default.trashItem(at: folder.appendingPathComponent(set.id, isDirectory: true), resultingItemURL: nil)
  }

  /// The working set described line by line, for naming.
  static func describeWorkingSet() -> String {
    MatterSound.allCases.filter(\.hasCustom).map { sound in
      let url = sound.customURL.deletingPathExtension().appendingPathExtension("json")
      let recipe = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SoundRecipe.self, from: $0) }
      return "\(sound.title): \(recipe?.summary ?? "a custom sound")"
    }
    .joined(separator: "\n")
  }

  /// A name for the working set from the on-device model, or a made-up one.
  static func suggestName() async -> String {
    let description = describeWorkingSet()
    if DictationRefiner.isAvailable, !description.isEmpty,
       let reply = await DictationAIClient.shared.generateText(
         system: "You name sound packs for Matter, a sharp, precise Mac app. Reply with the name only: two or three words, evocative and concrete, in English, no quotes, no punctuation.",
         user: "Name this set of interface sounds:\n\(description)"
       ) {
      let name = reply.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        .components(separatedBy: .newlines).first ?? ""
      if (2...40).contains(name.count) { return name }
    }
    let first = ["Hard", "Dry", "Chalk", "Night", "Edge", "Steel", "Glass", "Paper", "Static", "Neon"]
    let second = ["Clicks", "Signals", "Room", "Circuit", "Cuts", "Keys", "Shutter", "Pulse", "Grid", "Wire"]
    return "\(first.randomElement()!) \(second.randomElement()!)"
  }
}
