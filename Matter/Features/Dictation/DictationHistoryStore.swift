//
//  DictationHistoryStore.swift
//  Matter
//
//  Every dictation, kept as a small JSON file in Application Support. The
//  history is also the style source for the refiner: recent texts — the ones
//  edited by hand first — show the model how this person writes.
//

import Foundation

struct DictationEntry: Codable, Identifiable, Equatable {
  var id: String
  var date: Date
  var raw: String
  var text: String
  var refined: Bool
  var edited: Bool
  var inserted: Bool
  var appName: String?
  var duration: Double
  /// How long each stage took — to see where the wait goes.
  var transcribeSeconds: Double?
  var polishSeconds: Double?
  /// Esc'd: saved here instead of pasted. Optional, like everything added
  /// after the first release, so older history files still decode.
  var cancelled: Bool?
  /// The meeting or discussion this dictation was added to.
  var meetingID: String?
}

final class DictationHistoryStore {
  private static let maxEntries = 1000

  private(set) var entries: [DictationEntry] = []

  nonisolated static var directory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Matter/Dictation", isDirectory: true)
  }

  private var fileURL: URL { Self.directory.appendingPathComponent("history.json") }

  /// What was actually said, kept so an entry can be played back.
  nonisolated static func audioURL(for id: String) -> URL {
    directory.appendingPathComponent("Audio/\(id).wav")
  }

  var totalWords: Int { entries.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }

  init() {
    guard let data = try? Data(contentsOf: fileURL) else { return }
    if let decoded = try? Self.decoder.decode([DictationEntry].self, from: data) {
      entries = decoded
    } else {
      // Never let the next save overwrite a history this build can't read.
      let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
      try? FileManager.default.copyItem(at: fileURL, to: Self.directory.appendingPathComponent("history-unreadable-\(stamp).json"))
    }
  }

  func add(_ entry: DictationEntry) {
    entries.insert(entry, at: 0)
    if entries.count > Self.maxEntries {
      for dropped in entries[Self.maxEntries...] { try? FileManager.default.removeItem(at: Self.audioURL(for: dropped.id)) }
      entries.removeLast(entries.count - Self.maxEntries)
    }
    save()
  }

  func update(id: String, text: String) {
    guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
    entries[i].text = text
    entries[i].edited = true
    save()
  }

  /// `meetingID` nil takes the dictation out of its meeting.
  func assign(id: String, to meetingID: String?) {
    guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
    entries[i].meetingID = meetingID
    save()
  }

  /// A meeting's added dictations, oldest first.
  func entries(inMeeting meetingID: String) -> [DictationEntry] {
    entries.filter { $0.meetingID == meetingID }.sorted { $0.date < $1.date }
  }

  /// The meeting is gone; its dictations stay, back on their own.
  func detachAll(fromMeeting meetingID: String) {
    guard entries.contains(where: { $0.meetingID == meetingID }) else { return }
    for i in entries.indices where entries[i].meetingID == meetingID { entries[i].meetingID = nil }
    save()
  }

  func delete(id: String) {
    entries.removeAll { $0.id == id }
    try? FileManager.default.removeItem(at: Self.audioURL(for: id))
    save()
  }

  func clear() {
    entries.removeAll()
    try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent("Audio"))
    save()
  }

  /// 16 kHz mono, 16-bit WAV: about 2 MB per minute of speech.
  nonisolated static func writeAudio(_ samples: [Float], id: String) {
    let url = audioURL(for: id)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var data = Data()
    func put<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
    let rate = UInt32(DictationAudioRecorder.sampleRate)
    let byteCount = UInt32(samples.count * 2)
    data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + byteCount).littleEndian)
    data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16).littleEndian)
    put(UInt16(1).littleEndian); put(UInt16(1).littleEndian)
    put(rate.littleEndian); put((rate * 2).littleEndian)
    put(UInt16(2).littleEndian); put(UInt16(16).littleEndian)
    data.append(contentsOf: Array("data".utf8)); put(byteCount.littleEndian)
    data.reserveCapacity(data.count + samples.count * 2)
    for s in samples { put(Int16(max(-1, min(1, s)) * 32_767).littleEndian) }
    try? data.write(to: url, options: .atomic)
  }

  /// A handful of recent, substantial texts (hand-edited ones first), capped
  /// so the prompt stays short.
  func styleSamples(limit: Int = 6, characterBudget: Int = 1400) -> [String] {
    let candidates = entries.filter { $0.text.count >= 40 }
    let ordered = candidates.filter(\.edited) + candidates.filter { !$0.edited }
    var picked: [String] = []
    var used = 0
    for entry in ordered where picked.count < limit {
      let text = String(entry.text.prefix(400))
      guard used + text.count <= characterBudget else { break }
      picked.append(text)
      used += text.count
    }
    return picked
  }

  private func save() {
    do {
      try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Self.encoder.encode(entries).write(to: fileURL, options: .atomic)
    } catch {
      DiagnosticLogger.shared.log(.error, .lifecycle, "Dictation history save failed", context: ["error": error.localizedDescription])
    }
  }

  private static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    return e
  }()

  private static let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()
}
