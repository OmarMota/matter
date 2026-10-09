//
//  VideoEditorDuckingPlanner.swift
//  Matter
//
//  Plans the music bed's dips. Triggers are spans of OUTPUT time where
//  something else is heard: each sound effect from its start to its end, and,
//  when asked, the loud stretches of the recording's own audio. The plan is a
//  gain envelope (1 = full music) the composer turns into volume ramps on the
//  music's mix parameters, so preview and export dip identically.
//

import Foundation

nonisolated enum VideoEditorDuckingPlanner {
  /// Gain multiplier at a time; linear between points, 1 outside.
  struct Point: Equatable {
    let time: TimeInterval
    let gain: Double
  }

  /// The stretches where the music is fully down, after `hold` is added and
  /// dips close enough to touch are merged.
  static func dips(
    triggers: [ClosedRange<TimeInterval>],
    ducking: VideoEditorDucking
  ) -> [ClosedRange<TimeInterval>] {
    let spans = triggers
      .filter { $0.lowerBound.isFinite && $0.upperBound.isFinite }
      .map { $0.lowerBound ... ($0.upperBound + ducking.hold) }
      .sorted { $0.lowerBound < $1.lowerBound }
    var merged: [ClosedRange<TimeInterval>] = []
    for span in spans {
      // The next dip would start (attack early) before this one is back up:
      // stay down instead of pumping.
      if let last = merged.last, span.lowerBound - ducking.attack <= last.upperBound + ducking.release {
        merged[merged.count - 1] = last.lowerBound ... max(last.upperBound, span.upperBound)
      } else {
        merged.append(span)
      }
    }
    return merged
  }

  static func envelope(
    triggers: [ClosedRange<TimeInterval>],
    ducking: VideoEditorDucking
  ) -> [Point] {
    guard ducking.isEnabled else { return [] }
    let low = ducking.gain
    var points: [Point] = []
    for dip in dips(triggers: triggers, ducking: ducking) {
      let downStart = dip.lowerBound - ducking.attack
      if downStart >= 0 {
        points.append(Point(time: downStart, gain: 1))
      } else {
        // A dip at the very start: begin part-way down the attack.
        let progress = min(1, -downStart / max(ducking.attack, 0.0001))
        points.append(Point(time: 0, gain: 1 - (1 - low) * progress))
      }
      points.append(Point(time: max(0, dip.lowerBound), gain: low))
      points.append(Point(time: dip.upperBound, gain: low))
      points.append(Point(time: dip.upperBound + ducking.release, gain: 1))
    }
    return points
  }

  static func gain(at time: TimeInterval, in envelope: [Point]) -> Double {
    guard let firstIndex = envelope.lastIndex(where: { $0.time <= time }) else { return 1 }
    let first = envelope[firstIndex]
    guard firstIndex + 1 < envelope.count else { return first.gain }
    let next = envelope[firstIndex + 1]
    let span = next.time - first.time
    guard span > 0.000_001 else { return next.gain }
    let progress = (time - first.time) / span
    return first.gain + (next.gain - first.gain) * progress
  }

  /// Loud stretches of a waveform (peaks normalised to the loudest moment, one
  /// per 1/`bucketsPerSecond` s), in seconds of that waveform. Short gaps are
  /// bridged (speech has them between words) and blips are ignored.
  static func loudRegions(
    peaks: [Float],
    bucketsPerSecond: Double,
    threshold: Float = 0.15,
    bridge: TimeInterval = 0.3,
    minimumLength: TimeInterval = 0.08
  ) -> [ClosedRange<TimeInterval>] {
    var regions: [ClosedRange<TimeInterval>] = []
    var start: Int?
    for (index, peak) in peaks.enumerated() {
      if peak >= threshold {
        if start == nil { start = index }
      } else if let open = start {
        regions.append(Double(open) / bucketsPerSecond ... Double(index) / bucketsPerSecond)
        start = nil
      }
    }
    if let open = start {
      regions.append(Double(open) / bucketsPerSecond ... Double(peaks.count) / bucketsPerSecond)
    }
    var bridged: [ClosedRange<TimeInterval>] = []
    for region in regions {
      if let last = bridged.last, region.lowerBound - last.upperBound <= bridge {
        bridged[bridged.count - 1] = last.lowerBound ... region.upperBound
      } else {
        bridged.append(region)
      }
    }
    return bridged.filter { $0.upperBound - $0.lowerBound >= minimumLength }
  }
}
