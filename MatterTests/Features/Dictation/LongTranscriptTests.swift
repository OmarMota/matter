//
//  LongTranscriptTests.swift
//  MatterTests
//
//  Nothing said in a long dictation or meeting may go missing: the polish
//  works on parts that together hold every word, and the echo filter only
//  drops a "Me" line that really repeats the other side.
//

import XCTest
@testable import Matter

final class LongTranscriptTests: XCTestCase {
  // MARK: Polish in parts

  func testShortTextIsOnePart() {
    let text = "Una frase breve. Un'altra."
    XCTAssertEqual(DictationRefiner.parts(of: text), [text])
  }

  func testLongTextKeepsEveryWordInOrder() {
    let sentences = (1...80).map { "Questa è la frase numero \($0) del discorso." }
    let text = sentences.joined(separator: " ")
    let parts = DictationRefiner.parts(of: text)

    XCTAssertGreaterThan(parts.count, 1)
    XCTAssertEqual(parts.joined(separator: " "), text)
    XCTAssertTrue(parts.allSatisfy { $0.count <= DictationRefiner.partLength })
  }

  func testOneEndlessSentenceIsCutBetweenWords() {
    let text = Array(repeating: "parola", count: 600).joined(separator: " ")
    let parts = DictationRefiner.parts(of: text)

    XCTAssertGreaterThan(parts.count, 1)
    XCTAssertEqual(parts.joined(separator: " "), text)
  }

  // MARK: Echo

  private func me(_ text: String, at start: Double) -> Meeting.Segment {
    Meeting.Segment(speaker: "me", start: start, end: start + 4, text: text)
  }

  private func others(_ text: String, at start: Double) -> Meeting.Segment {
    Meeting.Segment(speaker: "others", start: start, end: start + 4, text: text)
  }

  @MainActor
  func testRealEchoIsRemoved() {
    let kept = NotetakerController.removingEcho([
      others("Domani presentiamo il prototipo al cliente di Milano", at: 10),
      me("presentiamo il prototipo al cliente di Milano", at: 10.5),
    ])
    XCTAssertEqual(kept.map(\.speaker), ["others"])
  }

  @MainActor
  func testReplyOnTheSameTopicIsKept() {
    let kept = NotetakerController.removingEcho([
      others("Allora questo progetto quando lo chiudiamo, entro venerdì?", at: 10),
      me("Questo progetto lo chiudiamo martedì, venerdì sono fuori", at: 13),
    ])
    XCTAssertEqual(kept.count, 2)
  }

  @MainActor
  func testEchoInFragmentsIsRemoved() {
    let turns = NotetakerController.turns([
      others("Nel corso degli ultimi due anni le piccole organizzazioni con pochi avvocati hanno spostato il focus", at: 60),
      me("nel corso degli anni", at: 60.5),
      me("le piccole organizzazioni", at: 62),
      me("con pochi avvocati", at: 63.5),
    ])
    XCTAssertEqual(turns.map(\.speaker), ["others"])
  }

  @MainActor
  func testShortReplyIsKept() {
    let kept = NotetakerController.removingEcho([
      others("Ok, perfetto", at: 10),
      me("Ok, perfetto", at: 10.2),
    ])
    XCTAssertEqual(kept.count, 2)
  }
}

final class ClosingPhraseTests: XCTestCase {
  private let speech = (0..<16_000).map { Float(sin(Double($0) / 8)) * 0.1 }
  private let silence = [Float](repeating: 0.001, count: 16_000)

  func testGrazieOverSilenceIsInvented() {
    XCTAssertTrue(DictationTranscriber.isInventedClosing(" Grazie.", from: 1, to: 2, in: speech + silence))
  }

  func testGrazieSaidForRealIsKept() {
    XCTAssertFalse(DictationTranscriber.isInventedClosing("Grazie.", from: 0, to: 1, in: speech + silence))
  }

  func testOtherWordsOverSilenceAreKept() {
    XCTAssertFalse(DictationTranscriber.isInventedClosing("Va bene.", from: 1, to: 2, in: speech + silence))
  }

  func testGrazieInThePaddingIsInvented() {
    XCTAssertTrue(DictationTranscriber.isInventedClosing("Grazie.", from: 2, to: 3, in: speech + silence))
  }
}

final class MeetingPartTests: XCTestCase {
  private let talk: Float = 0.08

  @MainActor
  func testPartEndsInTheFirstPause() {
    var levels = [Float](repeating: talk, count: 600)
    for i in 200..<210 { levels[i] = 0.002 }
    let cut = NotetakerController.cutPoint(levels: levels, start: 180, mustCut: false)
    XCTAssertEqual(cut ?? 0, 180 + 20.3, accuracy: 0.05)
  }

  @MainActor
  func testWithoutAPauseThePartWaits() {
    XCTAssertNil(NotetakerController.cutPoint(levels: [Float](repeating: talk, count: 600), start: 180, mustCut: false))
  }

  @MainActor
  func testWithoutAPauseByFiveMinutesTheQuietestMomentEndsIt() {
    var levels = [Float](repeating: talk, count: 1_200)
    for i in 700..<706 { levels[i] = 0.04 }
    let cut = NotetakerController.cutPoint(levels: levels, start: 180, mustCut: true)
    XCTAssertEqual(cut ?? 0, 180 + 70.3, accuracy: 0.05)
  }

  @MainActor
  func testRoomHumCountsAsQuiet() {
    var levels = [Float](repeating: talk, count: 600)
    for i in 0..<100 { levels[i] = 0.02 } // the room, louder than digital silence
    for i in 300..<310 { levels[i] = 0.02 }
    levels[0..<100].indices.forEach { if $0 % 2 == 0 { levels[$0] = talk } }
    let cut = NotetakerController.cutPoint(levels: levels, start: 0, mustCut: false)
    XCTAssertEqual(cut ?? 0, 30.3, accuracy: 0.05)
  }

  func testReadsAStretchOfAWAVBeingWritten() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let writer = try StreamingWAVWriter(url: url)
    writer.append([Float](repeating: 0, count: 16_000))
    writer.append([Float](repeating: 0.5, count: 16_000))
    let stretch = StreamingWAVWriter.samples(url, from: 0.5, to: 1.5)
    XCTAssertEqual(stretch.count, 16_000)
    XCTAssertEqual(stretch.first ?? 1, 0, accuracy: 0.001)
    XCTAssertEqual(stretch.last ?? 0, 0.5, accuracy: 0.001)
    writer.close()
  }
}

final class MeetingNotesReplyTests: XCTestCase {
  func testReplyWithAnExtraBraceIsRead() {
    let reply = """
    {"title": "Brand Aptos", "overview": "Rifacimento.", "decisions": [], "action_items": [], "topics": ["Sito"]}}
    """
    XCTAssertEqual(MeetingSummarizer.parse(reply)?.title, "Brand Aptos")
    XCTAssertEqual(MeetingSummarizer.parse(reply)?.notes.topics, ["Sito"])
  }
}
