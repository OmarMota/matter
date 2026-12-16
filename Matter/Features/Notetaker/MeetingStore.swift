//
//  MeetingStore.swift
//  Matter
//
//  Meeting notes on disk: one folder per meeting under Application
//  Support/Matter/Meetings, holding meeting.json (transcript + notes) and the
//  two tracks — me.wav (microphone) and others.wav (what the Mac played).
//

import Foundation

struct Meeting: Codable, Identifiable {
  enum Status: String, Codable {
    case recording, transcribing, summarizing, ready, failed
  }

  struct Segment: Codable {
    var speaker: String // "me" | "others"
    var start: Double
    var end: Double
    var text: String
  }

  /// A stretch of the call transcribed on its own, cut at a pause: written
  /// while the meeting still runs, titled by the local model.
  struct Part: Codable {
    var start: Double
    var end: Double
    var title: String?
    var language: String?
  }

  struct ActionItem: Codable {
    var owner: String?
    var task: String
  }

  struct Notes: Codable {
    var overview: String
    var decisions: [String]
    var actionItems: [ActionItem]
    var topics: [String]
  }

  var id: String
  var title: String
  /// Renamed in the Wall: the summary no longer replaces the title.
  var titleIsCustom: Bool?
  var app: String?
  var startedAt: Date
  var endedAt: Date?
  var status: Status
  var error: String?
  var language: String?
  var segments: [Segment]
  var notes: Notes?
  /// Everything to do after the meeting, written as a prompt for an AI assistant.
  var prompt: String?
  /// nil for meetings transcribed whole, before parts existed.
  var parts: [Part]?
  /// Seconds each track started after the other, to line them up.
  var micOffset: Double?
  var systemOffset: Double?

  var transcribedUntil: Double { parts?.last?.end ?? 0 }

  var duration: Double { (endedAt ?? Date()).timeIntervalSince(startedAt) }
  var wordCount: Int { segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }
}

final class MeetingStore {
  private(set) var meetings: [Meeting] = []

  static var root: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Matter/Meetings", isDirectory: true)
  }

  static func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
  static func micURL(_ id: String) -> URL { folder(id).appendingPathComponent("me.wav") }
  static func systemURL(_ id: String) -> URL { folder(id).appendingPathComponent("others.wav") }

  init() {
    let fm = FileManager.default
    let folders = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
    meetings = folders.compactMap { folder in
      guard let data = try? Data(contentsOf: folder.appendingPathComponent("meeting.json")) else { return nil }
      return try? Self.decoder.decode(Meeting.self, from: data)
    }.sorted { $0.startedAt > $1.startedAt }

    // A meeting left mid-way by a quit or crash: the audio is on disk, so it
    // can still be processed.
    for i in meetings.indices where [.recording, .transcribing, .summarizing].contains(meetings[i].status) {
      meetings[i].status = .failed
      meetings[i].error = "Interrupted — process it again to get the notes."
      if meetings[i].endedAt == nil { meetings[i].endedAt = meetings[i].startedAt.addingTimeInterval(fileDuration(meetings[i].id)) }
      save(meetings[i])
    }
  }

  func meeting(_ id: String) -> Meeting? { meetings.first { $0.id == id } }

  func upsert(_ meeting: Meeting) {
    if let i = meetings.firstIndex(where: { $0.id == meeting.id }) {
      meetings[i] = meeting
    } else {
      meetings.insert(meeting, at: 0)
    }
    save(meeting)
  }

  func update(_ id: String, _ change: (inout Meeting) -> Void) {
    guard var meeting = meeting(id) else { return }
    change(&meeting)
    upsert(meeting)
  }

  func delete(_ id: String) {
    meetings.removeAll { $0.id == id }
    try? FileManager.default.removeItem(at: Self.folder(id))
  }

  private func fileDuration(_ id: String) -> Double {
    let size = (try? FileManager.default.attributesOfItem(atPath: Self.micURL(id).path)[.size] as? Int) ?? 0
    return Double(max(0, size - 44)) / 32_000
  }

  private func save(_ meeting: Meeting) {
    let folder = Self.folder(meeting.id)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? Self.encoder.encode(meeting).write(to: folder.appendingPathComponent("meeting.json"), options: .atomic)
  }

  private static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.prettyPrinted]
    return e
  }()

  private static let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()
}
