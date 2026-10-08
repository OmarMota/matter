//
//  DictationVoiceProfile.swift
//  Matter
//
//  "Your voice": a short portrait of how this person talks, written by the
//  local model from their own dictations — an archetype name, what they use
//  their voice for, a catchphrase, and when they're at their most talkative.
//  Regenerated every few thousand dictated words; never leaves the Mac.
//  With it comes the coach: honest feedback on how you speak — rambling,
//  vagueness, structure, tone, words — from the raw dictations and your
//  own turns in meetings, with what to work on next.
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
  /// Optional: profiles written before the coach still decode.
  var coach: DictationCoach?
}

struct DictationCoach: Codable {
  struct Point: Codable {
    var area: String
    var observation: String
    var tip: String
  }

  var message: String
  var strengths: [String]
  var improve: [Point]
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

  @MainActor
  func refreshIfDue(history: DictationHistoryStore) {
    guard wordsUntilNextUpdate(totalWords: history.totalWords) == 0 else { return }
    refresh(history: history)
  }

  /// What you said yourself in recent meetings, newest first.
  @MainActor
  static func meetingTurns(limit: Int = 60) -> [String] {
    NotetakerController.shared.store.meetings.lazy
      .flatMap { $0.segments.filter { $0.speaker == "me" }.map(\.text) }
      .prefix(limit).map { $0 }
  }

  @MainActor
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
    let turns = Self.meetingTurns()
    let spoken = history.entries.prefix(300).map(\.raw) + turns
    let metrics = SpeakingMetrics.measure(spoken)
    Task {
      defer { isGenerating = false }
      let engine = XPCVLMEngine(modelDirectory: AIModelManager.shared.modelDirectory)
      do {
        let reply = try await engine.generateText(system: system, user: user)
        guard let parsed = Self.parse(reply) else {
          lastError = "The model's answer couldn't be read. Try again."
          return
        }
        var profile = DictationVoiceProfile(
          name: parsed["name"] ?? "Your voice",
          summary: parsed["summary"] ?? "",
          catchphrase: parsed["catchphrase"] ?? "",
          peak: peak,
          peakNote: parsed["peak_note"] ?? "",
          createdAt: Date(),
          wordsAtCreation: total
        )
        profile.coach = await Self.coach(entries: history.entries, turns: turns, metrics: metrics)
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

  // MARK: - Coach

  private static func coach(entries: [DictationEntry], turns: [String], metrics: SpeakingMetrics) async -> DictationCoach? {
    func sample(_ texts: [String], budget: Int) -> String {
      var out: [String] = [], left = budget
      for t in texts where t.count > 20 {
        let cut = String(t.prefix(400))
        guard left - cut.count > 0 else { break }
        out.append("---\n" + cut)
        left -= cut.count
      }
      return out.joined(separator: "\n")
    }
    let fillers = metrics.topFillers.map { "\"\($0.word)\" ×\($0.count)" }.joined(separator: ", ")
    let system = """
    You are a speaking coach. You read how one person really speaks — raw speech-to-text of their dictations and \
    their own turns in meetings, before any clean-up — plus numbers measured on it. Talk to them directly, in the \
    second person, in the language their texts are in. Be honest and specific, not flattering: if they ramble, \
    repeat themselves, stay vague, jump between ideas, lean on filler words or swear, say so plainly and kindly. \
    Quote short examples of their own words. Cover how they explain, structure ideas, run conversations, their \
    tone and their choice of words.
    Reply with JSON only, no code fence:
    {"message": "2 or 3 conversational sentences: the one thing that would most improve how they come across",
     "strengths": ["2 short things they do well"],
     "improve": [{"area": "one of: Clarity, Structure, Concision, Conversation, Tone, Words",
                  "observation": "what you noticed, quoting them briefly",
                  "tip": "one concrete habit or exercise to try this week"}]}
    Give 3 or 4 items in "improve".
    """
    let user = """
    Measured on \(metrics.words) spoken words:
    - filler words: \(String(format: "%.1f", metrics.fillersPer100)) per 100 words\(fillers.isEmpty ? "" : " (\(fillers))")
    - swear words: \(metrics.swears)
    - average sentence: \(Int(metrics.sentenceWords.rounded())) words; \(Int((metrics.longSentences * 100).rounded()))% of sentences over 30 words
    - the same word twice in a row: \(metrics.repeats) times
    - distinct words: \(Int(metrics.variety.rounded())) per 100

    Their dictations, as spoken:
    \(sample(entries.map(\.raw), budget: 3_000))

    What they said in meetings:
    \(turns.isEmpty ? "(no meetings yet)" : sample(turns, budget: 2_000))
    """
    guard let reply = await DictationAIClient.shared.generateText(system: system, user: user),
          let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
          let data = String(reply[start...end]).data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    func trimmed(_ value: Any?) -> String { ((value as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    let improve: [DictationCoach.Point] = (json["improve"] as? [[String: Any]] ?? []).compactMap {
      let point = DictationCoach.Point(area: trimmed($0["area"]), observation: trimmed($0["observation"]), tip: trimmed($0["tip"]))
      return point.observation.isEmpty && point.tip.isEmpty ? nil : point
    }
    let message = trimmed(json["message"])
    guard !message.isEmpty || !improve.isEmpty else { return nil }
    return DictationCoach(
      message: message,
      strengths: (json["strengths"] as? [Any] ?? []).map(trimmed).filter { !$0.isEmpty },
      improve: improve
    )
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
