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
  }

  /// Words per part: about 6–7k tokens, a few seconds of prefill.
  private static let partWords = 4_500

  /// `dictated`: what the note taker dictated and added to the meeting
  /// afterwards, at its offset from the start of the meeting.
  static func summarize(
    _ segments: [Meeting.Segment], dictated: [(offset: Double, text: String)] = [], language: String, app: String?
  ) async -> Result? {
    var timed = segments.map { (start: $0.start, line: "[\(timestamp($0.start))] \($0.speaker == "me" ? "Me" : "Others"): \($0.text)") }
    timed += dictated.map { (start: $0.offset, line: "[\(timestamp(max(0, $0.offset)))] Me (dictated note): \($0.text)") }
    let lines = timed.sorted { $0.start < $1.start }.map(\.line)
    guard !lines.isEmpty else { return nil }
    let languageName = Locale(identifier: "en").localizedString(forLanguageCode: language) ?? "Italian"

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
        if let notes = await DictationAIClient.shared.generateText(system: system, user: part) {
          partNotes.append("Part \(index + 1):\n\(notes)")
        }
      }
      guard !partNotes.isEmpty else { return nil }
      material = partNotes.joined(separator: "\n\n")
    }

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
    guard let reply = await DictationAIClient.shared.generateText(system: system, user: user) else { return nil }
    return parse(reply)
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

  static func transcriptText(_ meeting: Meeting) -> String {
    meeting.segments.map { "[\(timestamp($0.start))] \($0.speaker == "me" ? "Me" : "Others"): \($0.text)" }
      .joined(separator: "\n")
  }

  static func timestamp(_ seconds: Double) -> String {
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
  }

  private static func parse(_ reply: String) -> Result? {
    guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
          let data = String(reply[start...end]).data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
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
