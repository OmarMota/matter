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
  func testShortReplyIsKept() {
    let kept = NotetakerController.removingEcho([
      others("Ok, perfetto", at: 10),
      me("Ok, perfetto", at: 10.2),
    ])
    XCTAssertEqual(kept.count, 2)
  }
}
