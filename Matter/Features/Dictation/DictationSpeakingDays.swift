//
//  DictationSpeakingDays.swift
//  Matter
//
//  The speaking numbers, one row per day, so the trend shows: pace, fillers,
//  sentence length, repeats, variety. Counted on the raw dictations and your
//  own turns in meetings, and kept in their own file — the history holds
//  only the last 1,000 dictations, the days stay.
//

import Foundation

struct SpeakingDay: Codable, Equatable {
  /// Local calendar day, "2026-10-11".
  var day: String
  var metrics: SpeakingMetrics
  /// Words and seconds of the stretches that were timed; the pace comes from these.
  var timedWords: Int
  var seconds: Double

  var wordsPerMinute: Double { seconds > 0 ? Double(timedWords) / seconds * 60 : 0 }

  /// Something said at a known time. `seconds` is 0 when the length isn't known.
  struct Spoken {
    var date: Date
    var text: String
    var seconds: Double
  }

  /// One row per day that has speech, oldest first.
  static func days(from spoken: [Spoken], calendar: Calendar = .current) -> [SpeakingDay] {
    var byDay: [String: [Spoken]] = [:]
    for item in spoken where !item.text.isEmpty {
      byDay[key(item.date, calendar: calendar), default: []].append(item)
    }
    return byDay.keys.sorted().compactMap { day in
      let items = byDay[day] ?? []
      let metrics = SpeakingMetrics.measure(items.map(\.text))
      guard metrics.words > 0 else { return nil }
      // Under two seconds the length says more about the key than the voice.
      let timed = items.filter { $0.seconds >= 2 }
      return SpeakingDay(
        day: day,
        metrics: metrics,
        timedWords: SpeakingMetrics.measure(timed.map(\.text)).words,
        seconds: timed.reduce(0) { $0 + $1.seconds }
      )
    }
  }

  /// The saved days with the fresh ones on top. A saved day with more words
  /// than its fresh count wins: its dictations have left the history since.
  static func merge(saved: [SpeakingDay], fresh: [SpeakingDay]) -> [SpeakingDay] {
    var byDay = Dictionary(saved.map { ($0.day, $0) }, uniquingKeysWith: { _, new in new })
    for day in fresh where day.metrics.words >= (byDay[day.day]?.metrics.words ?? 0) {
      byDay[day.day] = day
    }
    return byDay.values.sorted { $0.day < $1.day }
  }

  static func key(_ date: Date, calendar: Calendar = .current) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

final class DictationSpeakingDaysStore {
  private(set) var days: [SpeakingDay] = []

  private var fileURL: URL { DictationHistoryStore.directory.appendingPathComponent("speaking-days.json") }

  init() {
    if let data = try? Data(contentsOf: fileURL) {
      days = (try? JSONDecoder().decode([SpeakingDay].self, from: data)) ?? []
    }
  }

  /// Recount the days still covered by the history and the meetings, and save when something moved.
  @MainActor
  @discardableResult
  func refresh(history: DictationHistoryStore) -> [SpeakingDay] {
    var spoken = history.entries.map { SpeakingDay.Spoken(date: $0.date, text: $0.raw, seconds: $0.duration) }
    for meeting in NotetakerController.shared.store.meetings {
      for segment in meeting.segments where segment.speaker == "me" {
        spoken.append(SpeakingDay.Spoken(
          date: meeting.startedAt.addingTimeInterval(segment.start),
          text: segment.text,
          seconds: max(0, segment.end - segment.start)
        ))
      }
    }
    let merged = SpeakingDay.merge(saved: days, fresh: SpeakingDay.days(from: spoken))
    if merged != days {
      days = merged
      try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? JSONEncoder().encode(merged).write(to: fileURL, options: .atomic)
    }
    return days
  }
}
