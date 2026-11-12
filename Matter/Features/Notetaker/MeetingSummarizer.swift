//
//  MeetingSummarizer.swift
//  Matter
//
//  Meeting notes from a transcript, written by the local text model: a
//  title, an overview, decisions, action items and key points, in the
//  meeting's language. Long meetings are read in parts — notes per part,
//  then the final notes from those — so the prompt stays small and fast.
//

import Foundation

enum MeetingSummarizer {
  struct Result {
    var title: String
    var notes: Meeting.Notes
    var prompt: String?
  }

  /// Words per part: about 6–7k tokens, a few seconds of prefill.
  private static let partWords = 4_500

  /// `dictated`: what the note taker dictated and added to the meeting
  /// afterwards, at its offset from the start of the meeting.
  static func summarize(
    _ segments: [Meeting.Segment], dictated: [(offset: Double, text: String)] = [], language: String, app: String?
  ) async -> Result? {
    let languageName = Self.languageName(language)
    guard let material = await material(segments, dictated: dictated, languageName: languageName) else { return nil }
    let system = """
    You write meeting notes from a meeting transcript (or from notes taken on its parts). "Me" is the person \
    taking notes; "Others" is everyone else on the call — you cannot tell them apart unless they are named. \
    "Me (dictated note)" lines are notes the person dictated about this meeting. Parts of the transcript may be \
    in another language; understand them, but write the notes in one language.
    Write everything in \(languageName). Use only what is in the material; never invent names, dates or numbers.
    Reply with JSON only, no code fence:
    {"title": "specific title, at most 8 words",
     "overview": "3 to 5 sentences: what the meeting was about, what was presented or discussed, how it ended",
     "decisions": ["each decision taken"],
     "action_items": [{"owner": "who, if said (Me, a name) or null", "task": "what to do"}],
     "topics": ["key points worth remembering"]}
    Use empty arrays when there is nothing for a field.
    """
    let user = (app.map { "Meeting app: \($0)\n" } ?? "") + material
    guard let reply = await DictationAIClient.shared.generateText(system: system, user: user) else {
      DiagnosticLogger.shared.log(.error, .recording, "Meeting notes: the text model gave no reply", context: ["words": "\(material.split(whereSeparator: \.isWhitespace).count)"])
      return nil
    }
    guard var result = parse(reply) else {
      DiagnosticLogger.shared.log(.error, .recording, "Meeting notes: the reply isn't JSON", context: ["reply": String(reply.prefix(400)), "tail": String(reply.suffix(200))])
      return nil
    }
    result.prompt = await actionPrompt(title: result.title, notes: result.notes, material: user, languageName: languageName)
    return result
  }

  private static func languageName(_ language: String) -> String {
    Locale(identifier: "en").localizedString(forLanguageCode: language) ?? "Italian"
  }

  /// A few words that say what one part of the call was about, so the
  /// topics show while the meeting still runs.
  static func partTitle(_ segments: [Meeting.Segment], language: String) async -> String? {
    let system = """
    You title one part of a meeting transcript. "Me" is the note taker; "Others" is everyone else on the call. \
    Reply with the title only: at most 6 words, in \(languageName(language)), naming the topic discussed — \
    no quotes, no final period.
    """
    let transcript = segments.map { "\($0.speaker == "me" ? "Me" : "Others"): \($0.text)" }.joined(separator: "\n")
    guard let reply = await DictationAIClient.shared.generateText(system: system, user: String(transcript.prefix(12_000))) else { return nil }
    let title = reply.split(whereSeparator: \.isNewline).first.map(String.init)?
      .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”«»*#.").union(.whitespaces)) ?? ""
    return title.isEmpty || title.count > 80 ? nil : title
  }

  /// The prompt alone, for a meeting that already has its notes.
  static func prompt(for meeting: Meeting, dictated: [(offset: Double, text: String)] = [], language: String) async -> String? {
    let languageName = Self.languageName(language)
    guard let material = await material(meeting.segments, dictated: dictated, languageName: languageName) else { return nil }
    let notes = meeting.notes ?? Meeting.Notes(overview: "", decisions: [], actionItems: [], topics: [])
    return await actionPrompt(title: meeting.title, notes: notes, material: material, languageName: languageName)
  }

  /// The transcript with the dictated notes in place, or — for a long
  /// meeting — the notes taken on each of its parts.
  private static func material(
    _ segments: [Meeting.Segment], dictated: [(offset: Double, text: String)], languageName: String
  ) async -> String? {
    var timed = segments.map { (start: $0.start, line: "[\(timestamp($0.start))] \($0.speaker == "me" ? "Me" : "Others"): \($0.text)") }
    timed += dictated.map { (start: $0.offset, line: "[\(timestamp(max(0, $0.offset)))] Me (dictated note): \($0.text)") }
    let lines = timed.sorted { $0.start < $1.start }.map(\.line)
    guard !lines.isEmpty else { return nil }

    var material = lines.joined(separator: "\n")
    if material.split(whereSeparator: \.isWhitespace).count > partWords {
      var parts: [String] = []
      var current: [String] = []
      var words = 0
      for line in lines {
        current.append(line)
        words += line.split(whereSeparator: \.isWhitespace).count
        if words >= partWords {
          parts.append(current.joined(separator: "\n"))
          current = []
          words = 0
        }
      }
      if !current.isEmpty { parts.append(current.joined(separator: "\n")) }

      var partNotes: [String] = []
      for (index, part) in parts.enumerated() {
        let system = """
        You take notes on part \(index + 1) of \(parts.count) of a meeting transcript. "Me" is the note taker; \
        "Others" is everyone else on the call. Write concise bullet notes in \(languageName): facts, what was \
        presented, open questions, decisions, tasks and who owns them, names and numbers. Notes only, no preamble.
        """
        // A part that fails is tried once more: skipped, its decisions and
        // tasks were missing from the notes.
        var notes = await DictationAIClient.shared.generateText(system: system, user: part)
        if notes == nil { notes = await DictationAIClient.shared.generateText(system: system, user: part) }
        if let notes {
          partNotes.append("Part \(index + 1):\n\(notes)")
        }
      }
      guard !partNotes.isEmpty else { return nil }
      material = partNotes.joined(separator: "\n\n")
    }
    return material
  }

  /// The follow-up as a prompt to paste into an AI assistant: every action
  /// that came out of the conversation, with what is needed to carry it out.
  private static func actionPrompt(title: String, notes: Meeting.Notes, material: String, languageName: String) async -> String? {
    let system = """
    You write a prompt that the note taker will paste into an AI assistant to get the work that came out of a \
    meeting done. You get the meeting notes and the transcript (or notes taken on its parts). "Me" is the note taker.
    Find every action to carry out: the tasks agreed, the follow-ups promised, what has to be prepared, sent, \
    checked or decided — also the ones said in passing that the notes missed.
    Write in \(languageName), addressed to the assistant. First two or three sentences of context: what the \
    meeting was about and who was involved. Then a numbered list of the actions; for each one what to do, who \
    owns it, the deadline if one was said, and the details needed to do it (names, numbers, tools, files mentioned). \
    Close with the open questions to clear up before starting, if there are any.
    Use only what is in the material; never invent names, dates or numbers. Plain text only: no preamble, no code fence.
    """
    var summary = "Meeting: \(title)\n"
    if !notes.overview.isEmpty { summary += "Overview: \(notes.overview)\n" }
    if !notes.decisions.isEmpty { summary += "Decisions:\n" + notes.decisions.map { "- \($0)" }.joined(separator: "\n") + "\n" }
    if !notes.actionItems.isEmpty {
      summary += "Action items:\n" + notes.actionItems.map { "- \($0.task)\($0.owner.map { " — \($0)" } ?? "")" }.joined(separator: "\n") + "\n"
    }
    let reply = await DictationAIClient.shared.generateText(system: system, user: "\(summary)\nTranscript:\n\(material)")
    let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return text.isEmpty ? nil : text
  }

  static func markdown(_ meeting: Meeting) -> String {
    var out = "# \(meeting.title)\n\n"
    out += DateFormatter.localizedString(from: meeting.startedAt, dateStyle: .medium, timeStyle: .short)
    out += " · \(Int(meeting.duration / 60)) min\n\n"
    guard let notes = meeting.notes else { return out }
    if !notes.overview.isEmpty { out += "## Overview\n\n\(notes.overview)\n\n" }
    if !notes.decisions.isEmpty { out += "## Decisions\n\n" + notes.decisions.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
    if !notes.actionItems.isEmpty {
      out += "## Action items\n\n" + notes.actionItems.map { "- [ ] \($0.task)\($0.owner.map { " — \($0)" } ?? "")" }.joined(separator: "\n") + "\n\n"
    }
    if !notes.topics.isEmpty { out += "## Key points\n\n" + notes.topics.map { "- \($0)" }.joined(separator: "\n") + "\n" }
    return out
  }

  /// Every turn with its time; a meeting in parts gets each part's title
  /// as a heading.
  static func transcriptText(_ meeting: Meeting) -> String {
    let line = { (s: Meeting.Segment) in "[\(timestamp(s.start))] \(s.speaker == "me" ? "Me" : "Others"): \(s.text)" }
    guard let parts = meeting.parts, !parts.isEmpty else { return meeting.segments.map(line).joined(separator: "\n") }
    return parts.enumerated().compactMap { i, part in
      let turns = meeting.segments.filter { $0.start >= part.start && $0.start < part.end }
      guard !turns.isEmpty else { return nil }
      return "## \(part.title ?? "Part \(i + 1)") (\(timestamp(part.start))–\(timestamp(part.end)))\n" + turns.map(line).joined(separator: "\n")
    }.joined(separator: "\n\n")
  }

  static func timestamp(_ seconds: Double) -> String {
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
  }

  /// The JSON object in a reply. The model sometimes closes it with one
  /// brace too many (`]}}`): each closing brace from the last one back is
  /// tried as the end.
  private static func jsonObject(in reply: String) -> [String: Any]? {
    guard let start = reply.firstIndex(of: "{") else { return nil }
    var end = reply.endIndex
    while let close = reply[start..<end].lastIndex(of: "}"), close > start {
      if let data = String(reply[start...close]).data(using: .utf8),
         let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        return json
      }
      end = close
    }
    return nil
  }

  static func parse(_ reply: String) -> Result? {
    guard let json = jsonObject(in: reply) else { return nil }
    func strings(_ key: String) -> [String] {
      (json[key] as? [Any] ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    let actions: [Meeting.ActionItem] = (json["action_items"] as? [Any] ?? []).compactMap { item in
      if let dict = item as? [String: Any], let task = dict["task"] as? String, !task.isEmpty {
        let owner = (dict["owner"] as? String).flatMap { $0.isEmpty || $0.lowercased() == "null" ? nil : $0 }
        return Meeting.ActionItem(owner: owner, task: task)
      }
      if let task = item as? String, !task.isEmpty { return Meeting.ActionItem(owner: nil, task: task) }
      return nil
    }
    let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return Result(
      title: title.isEmpty ? "Meeting" : title,
      notes: Meeting.Notes(
        overview: (json["overview"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        decisions: strings("decisions"),
        actionItems: actions,
        topics: strings("topics")
      )
    )
  }
}
