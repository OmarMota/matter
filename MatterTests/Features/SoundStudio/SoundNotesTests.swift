//
//  SoundNotesTests.swift
//  MatterTests
//

import XCTest
@testable import Matter

final class SoundNotesTests: XCTestCase {
  /// Sine bursts with silence between them, like hummed notes.
  private func take(_ notes: [(hz: Double, seconds: Double)], gap: Double = 0.12) -> [Float] {
    var out: [Float] = []
    for note in notes {
      let count = Int(note.seconds * SoundDSP.rate)
      out += (0..<count).map { i in
        let t = Double(i) / SoundDSP.rate
        let fade = min(1, t / 0.01) * min(1, (note.seconds - t) / 0.02)
        return Float(sin(2 * .pi * note.hz * t) * fade * 0.6)
      }
      out += [Float](repeating: 0, count: Int(gap * SoundDSP.rate))
    }
    return out
  }

  func testATakeIsCutIntoItsNotesWithTheirPitch() {
    let analysis = SoundDSP.analyse(take([(220, 0.2), (330, 0.2), (440, 0.3)]))
    let notes = SoundDSP.notes(analysis)
    XCTAssertEqual(notes.count, 3)
    for (note, hz) in zip(notes, [220.0, 330, 440]) {
      XCTAssertEqual(Double(note.pitch), hz, accuracy: hz * 0.03)
    }
    XCTAssertEqual(notes[1].start, 0.32, accuracy: 0.04)
    XCTAssertGreaterThan(notes[2].length, notes[0].length)
  }

  func testOneSoundIsOneNote() {
    XCTAssertEqual(SoundDSP.notes(SoundDSP.analyse(take([(300, 0.25)]))).count, 1)
  }

  func testALowSpeakingVoiceStillHasAPitch() {
    let analysis = SoundDSP.analyse(take([(85, 0.4)]))
    XCTAssertEqual(Double(analysis.medianPitch), 85, accuracy: 3)
  }

  func testInstrumentsPlayEveryNoteOfTheTake() {
    let one = SoundDSP.analyse(take([(220, 0.2)]))
    let three = SoundDSP.analyse(take([(220, 0.2), (330, 0.2), (440, 0.2)]))
    for variant in [SoundDSP.Variant.pluck, .chime, .marimba, .glass, .blip, .pop, .click] {
      let short = SoundDSP.render(variant, take: [], analysis: one, mix: SoundDSP.Mix())
      let long = SoundDSP.render(variant, take: [], analysis: three, mix: SoundDSP.Mix())
      // The third note starts 0.64 s in: the phrase is about that much longer
      // (a little more where its slightly longer last note rings on).
      XCTAssertEqual(Double(long.count - short.count) / SoundDSP.rate, 0.68, accuracy: 0.1, "\(variant)")
    }
  }
}
