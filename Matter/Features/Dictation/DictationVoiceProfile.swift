//
//  DictationVoiceProfile.swift
//  Matter
//
//  "Your voice": a short portrait of how this person talks, written by the
//  local model from their own dictations — an archetype name, what they use
//  their voice for, a catchphrase, and when they're at their most talkative.
//  Regenerated every few thousand dictated words; never leaves the Mac.
//

import Foundation

struct DictationVoiceProfile: Codable {
  var name: String
  var summary: String
  var catchphrase: String
  var peak: String
  var peakNote: String
  var createdAt: Date
  var wordsAtCreation: Int
}

final class DictationVoiceProfileStore {
  /// Words between portraits. Small enough to evolve while the habit forms.
  static let wordsPerUpdate = 2_000
  static let minimumWords = 150

  private(set) var profile: DictationVoiceProfile?
  private(set) var isGenerating = false
  private(set) var lastError: String?

  private var fileURL: URL { DictationHistoryStore.directory.appendingPathComponent("voice-profile.json") }

  init() {
    if let data = try? Data(contentsOf: fileURL) {
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      profile = try? decoder.decode(DictationVoiceProfile.self, from: data)
    }
  }

  func wordsUntilNextUpdate(totalWords: Int) -> Int {
    let base = profile?.wordsAtCreation ?? 0
    let target = profile == nil ? Self.minimumWords : base + Self.wordsPerUpdate
    return max(0, target - totalWords)
  }

  func refreshIfDue(history: DictationHistoryStore) {
    guard wordsUntilNextUpdate(totalWords: history.totalWords) == 0 else { return }
    refresh(history: history)
  }

  func refresh(history: DictationHistoryStore) {
    guard !isGenerating, DictationRefiner.isAvailable else {
      if !DictationRefiner.isAvailable { lastError = "The local AI model isn't installed." }
      return
    }
    let total = history.totalWords
    guard total >= Self.minimumWords else {
      lastError = "Dictate a little more first."
      return
    }
    isGenerating = true
    lastError = nil
    let (system, user, peak) = Self.prompt(history.entries)
    Task {
      defer { isGenerating = false }
      let engine = XPCVLMEngine(modelDirectory: AIModelManager.shared.modelDirectory)
      do {
        let reply = try await engine.generateText(system: system, user: user)
        guard let parsed = Self.parse(reply) else {
          lastError = "The model's answer couldn't be read. Try again."
          return
        }
        let profile = DictationVoiceProfile(
          name: parsed["name"] ?? "Your voice",
          summary: parsed["summary"] ?? "",
          catchphrase: parsed["catchphrase"] ?? "",
          peak: peak,
          peakNote: parsed["peak_note"] ?? "",
          createdAt: Date(),
          wordsAtCreation: total
        )
        self.profile = profile
        save(profile)
      } catch {
        lastError = error.localizedDescription
      }
    }
  }

  private func save(_ profile: DictationVoiceProfile) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? encoder.encode(profile).write(to: fileURL, options: .atomic)
  }

  // MARK: - Prompt

  private static func prompt(_ entries: [DictationEntry]) -> (system: String, user: String, peak: String) {
    // Peak: the weekday + hour with the most dictated words.
    var buckets: [String: Int] = [:]
    let calendar = Calendar.current
    let weekday = DateFormatter()
    weekday.dateFormat = "EEEE"
    for e in entries {
      let hour = calendar.component(.hour, from: e.date)
      let key = "\(weekday.string(from: e.date)) \(hour)"
      buckets[key, default: 0] += e.text.split(whereSeparator: \.isWhitespace).count
    }
    let peakKey = buckets.max { $0.value < $1.value }?.key ?? ""
    let parts = peakKey.split(separator: " ")
    let peak: String = {
      guard parts.count == 2, let hour = Int(parts[1]) else { return "" }
      var components = DateComponents()
      components.hour = hour
      let time = calendar.date(from: components).map {
        DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short)
      } ?? "\(hour):00"
      return "\(parts[0].capitalized), \(time)"
    }()

    var apps: [String: Int] = [:]
    for e in entries { apps[e.appName ?? "Other", default: 0] += 1 }
    let topApps = apps.sorted { $0.value > $1.value }.prefix(4).map(\.key).joined(separator: ", ")

    var samples: [String] = []
    var budget = 3_500
    for e in entries where e.text.count > 20 {
      let t = String(e.text.prefix(500))
      guard budget - t.count > 0 else { break }
      samples.append(t)
      budget -= t.count
    }

    let system = """
    You write a short, warm, specific "voice profile" of a person from texts they dictated.
    Write in the same language the texts are written in.
    Reply with JSON only, no code fence:
    {"name": "a 2–3 word archetype, title case, e.g. Component Refiner",
     "summary": "one or two sentences on what they use their voice for, citing concrete themes from the texts",
     "catchphrase": "a short phrase they actually repeat, quoted from the texts",
     "peak_note": "one sentence about their peak dictation time and what they tend to do then"}
    """
    let user = """
    Peak dictation time: \(peak.isEmpty ? "unknown" : peak)
    Apps they dictate into most: \(topApps)
    Their texts:
    \(samples.map { "---\n\($0)" }.joined(separator: "\n"))
    """
    return (system, user, peak)
  }

  private static func parse(_ reply: String) -> [String: String]? {
    guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
          let data = String(reply[start...end]).data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    var out: [String: String] = [:]
    for (k, v) in object { if let s = v as? String { out[k] = s.trimmingCharacters(in: .whitespacesAndNewlines) } }
    return out["name"] == nil ? nil : out
  }
}
