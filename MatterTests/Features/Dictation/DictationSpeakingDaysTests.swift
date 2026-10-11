//
//  DictationSpeakingDaysTests.swift
//  MatterTests
//
//  The speaking numbers by day: what lands on which day, the pace from the
//  timed stretches only, and a saved day that outlives its dictations.
//

import XCTest
@testable import Matter

final class DictationSpeakingDaysTests: XCTestCase {
  private var calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
    return calendar
  }()

  private func date(_ day: Int, _ hour: Int) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
  }

  private func spoken(_ day: Int, _ hour: Int, _ text: String, _ seconds: Double) -> SpeakingDay.Spoken {
    SpeakingDay.Spoken(date: date(day, hour), text: text, seconds: seconds)
  }

  func testOneRowPerLocalDayOldestFirst() {
    let days = SpeakingDay.days(from: [
      spoken(11, 9, "oggi parlo di questo", 4),
      spoken(10, 23, "ieri sera tardi", 3),
      spoken(11, 18, "ehm cioè ancora oggi", 4),
    ], calendar: calendar)

    XCTAssertEqual(days.map(\.day), ["2026-10-10", "2026-10-11"])
    XCTAssertEqual(days[0].metrics.words, 3)
    XCTAssertEqual(days[1].metrics.words, 8)
    XCTAssertEqual(days[1].metrics.fillers, 2)
  }

  func testPaceCountsOnlyTimedStretches() {
    let days = SpeakingDay.days(from: [
      spoken(11, 9, "uno due tre quattro cinque sei", 3),
      spoken(11, 10, "senza durata", 0),
    ], calendar: calendar)

    XCTAssertEqual(days[0].metrics.words, 8)
    XCTAssertEqual(days[0].timedWords, 6)
    XCTAssertEqual(days[0].wordsPerMinute, 120, accuracy: 0.001)
  }

  func testEmptyTextMakesNoDay() {
    XCTAssertTrue(SpeakingDay.days(from: [spoken(11, 9, "", 5), spoken(11, 9, "…", 5)], calendar: calendar).isEmpty)
  }

  func testSavedDayOutlivesItsDictations() {
    let full = SpeakingDay.days(from: [spoken(9, 9, "uno due tre quattro", 4), spoken(9, 10, "cinque sei", 2)], calendar: calendar)
    let trimmed = SpeakingDay.days(from: [spoken(9, 10, "cinque sei", 2), spoken(11, 9, "oggi", 2)], calendar: calendar)

    let merged = SpeakingDay.merge(saved: full, fresh: trimmed)

    XCTAssertEqual(merged.map(\.day), ["2026-10-09", "2026-10-11"])
    XCTAssertEqual(merged[0].metrics.words, 6)
  }

  func testFreshDayReplacesSavedWhenItGrew() {
    let morning = SpeakingDay.days(from: [spoken(11, 9, "uno due", 2)], calendar: calendar)
    let evening = SpeakingDay.days(from: [spoken(11, 9, "uno due", 2), spoken(11, 18, "tre quattro cinque", 3)], calendar: calendar)

    XCTAssertEqual(SpeakingDay.merge(saved: morning, fresh: evening).first?.metrics.words, 5)
  }
}
