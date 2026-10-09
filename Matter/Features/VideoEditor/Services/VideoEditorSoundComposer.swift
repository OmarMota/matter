//
//  VideoEditorSoundComposer.swift
//  Matter
//
//  Lays the sound clips into a composition, after the picture and its own audio
//  have been laid and speed-scaled: every sound sits at its OUTPUT time and
//  plays at 1x. Sounds that do not overlap share a composition track, so a
//  project with a hundred clicks still has only as many tracks as sounds that
//  ever play at once. The preview and every export path use this same code, and
//  the same mix parameters, so what you hear is what you export.
//
//  Volume and fades are mix parameters, not media, so a volume or mute change
//  only rebuilds the audio mix (`mixParameters`), never the composition.
//

import AVFoundation
import Foundation

nonisolated enum VideoEditorSoundComposer {
  /// Where each sound ended up: one entry per composition track.
  struct Layout: Equatable {
    struct Segment: Equatable {
      let clipID: String
      let start: CMTime
      let duration: CMTime
    }

    struct Lane: Equatable {
      let trackID: CMPersistentTrackID
      var segments: [Segment]
    }

    var lanes: [Lane] = []

    var trackIDs: Set<CMPersistentTrackID> {
      Set(lanes.map(\.trackID))
    }

    var isEmpty: Bool {
      lanes.isEmpty
    }
  }

  /// What the mixer applies to one clip: its volume, its fades, and (music)
  /// the ducking envelope in output time.
  struct Gain: Equatable {
    let volume: Float
    let fadeIn: TimeInterval
    let fadeOut: TimeInterval
    var envelope: [VideoEditorDuckingPlanner.Point] = []
  }

  static let timescale: CMTimeScale = 48_000
  /// Shorter than this is not worth a track edit.
  private static let minimumDuration: TimeInterval = 0.001

  /// Add `placements` to `composition` and return where they went. Sounds that
  /// start at or after `outputDuration` are dropped; the rest are cut there, so
  /// the composition never runs past the picture.
  static func addSoundTracks(
    _ placements: [VideoEditorSoundPlacement],
    to composition: AVMutableComposition,
    outputDuration: TimeInterval
  ) async throws -> Layout {
    var layout = Layout()
    guard outputDuration > minimumDuration else { return layout }

    var tracks: [AVMutableCompositionTrack] = []
    var laneEnds: [CMTime] = []
    var assets: [URL: AVURLAsset] = [:]

    for placement in placements.sorted(by: { $0.outputStart < $1.outputStart }) {
      try Task.checkCancellation()
      guard placement.outputStart.isFinite,
            placement.outputStart >= 0,
            placement.outputStart < outputDuration - minimumDuration
      else { continue }

      let asset = assets[placement.url] ?? AVURLAsset(url: placement.url)
      assets[placement.url] = asset
      guard let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first else { continue }
      let sourceRange = try await sourceTrack.load(.timeRange)
      let available = CMTimeGetSeconds(sourceRange.duration)
      let seconds = min(available, outputDuration - placement.outputStart)
      guard seconds.isFinite, seconds > minimumDuration else { continue }

      let start = CMTime(seconds: placement.outputStart, preferredTimescale: timescale)
      let duration = CMTime(seconds: seconds, preferredTimescale: timescale)

      // First lane free by this sound's start; a new track only when none is.
      let laneIndex: Int
      if let free = laneEnds.firstIndex(where: { CMTimeCompare($0, start) <= 0 }) {
        laneIndex = free
      } else {
        guard let track = composition.addMutableTrack(
          withMediaType: .audio,
          preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { continue }
        tracks.append(track)
        laneEnds.append(.zero)
        layout.lanes.append(Layout.Lane(trackID: track.trackID, segments: []))
        laneIndex = tracks.count - 1
      }

      let track = tracks[laneIndex]
      let laneEnd = laneEnds[laneIndex]
      if CMTimeCompare(start, laneEnd) > 0 {
        track.insertEmptyTimeRange(CMTimeRange(start: laneEnd, end: start))
      }
      try track.insertTimeRange(
        CMTimeRange(start: sourceRange.start, duration: duration),
        of: sourceTrack,
        at: start
      )
      laneEnds[laneIndex] = CMTimeAdd(start, duration)
      layout.lanes[laneIndex].segments.append(
        Layout.Segment(clipID: placement.clipID, start: start, duration: duration)
      )
    }
    return layout
  }

  /// One input-parameter set per sound track: each segment's volume from its
  /// start, shaped by its fades and its ducking envelope. The shape is laid as
  /// consecutive linear ramps between its corners (fades are cut into short
  /// steps so fade × duck stays close to the true product).
  static func mixParameters(
    for layout: Layout,
    gains: [String: Gain]
  ) -> [AVMutableAudioMixInputParameters] {
    layout.lanes.map { lane in
      let parameters = AVMutableAudioMixInputParameters()
      parameters.trackID = lane.trackID
      parameters.setVolume(0, at: .zero)
      for segment in lane.segments {
        let gain = gains[segment.clipID] ?? Gain(volume: 1, fadeIn: 0, fadeOut: 0)
        for ramp in volumeRamps(
          start: CMTimeGetSeconds(segment.start),
          length: CMTimeGetSeconds(segment.duration),
          gain: gain
        ) {
          if ramp.from == ramp.to, ramp.isFirst {
            parameters.setVolume(ramp.from, at: CMTime(seconds: ramp.start, preferredTimescale: timescale))
          } else {
            parameters.setVolumeRamp(
              fromStartVolume: ramp.from,
              toEndVolume: ramp.to,
              timeRange: CMTimeRange(
                start: CMTime(seconds: ramp.start, preferredTimescale: timescale),
                end: CMTime(seconds: ramp.end, preferredTimescale: timescale)
              )
            )
          }
        }
      }
      return parameters
    }
  }

  struct Ramp: Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let from: Float
    let to: Float
    let isFirst: Bool
  }

  /// The ramps for one sound occupying `[start, start + length]` of output time.
  static func volumeRamps(start: TimeInterval, length: TimeInterval, gain: Gain) -> [Ramp] {
    guard length > minimumDuration else { return [] }
    let end = start + length
    // Fades never overlap: together they fit inside the sound.
    var fadeIn = max(0, gain.fadeIn)
    var fadeOut = max(0, gain.fadeOut)
    if fadeIn + fadeOut > length, fadeIn + fadeOut > 0 {
      let scale = length / (fadeIn + fadeOut)
      fadeIn *= scale
      fadeOut *= scale
    }

    func value(_ time: TimeInterval) -> Float {
      var factor = 1.0
      if fadeIn > minimumDuration, time < start + fadeIn {
        factor = min(factor, max(0, (time - start) / fadeIn))
      }
      if fadeOut > minimumDuration, time > end - fadeOut {
        factor = min(factor, max(0, (end - time) / fadeOut))
      }
      let duck = VideoEditorDuckingPlanner.gain(at: time, in: gain.envelope)
      return gain.volume * Float(factor * duck)
    }

    var corners: [TimeInterval] = [start, end]
    let step = 0.1
    if fadeIn > minimumDuration {
      corners += stride(from: start, through: start + fadeIn, by: step).map { $0 }
      corners.append(start + fadeIn)
    }
    if fadeOut > minimumDuration {
      corners += stride(from: end - fadeOut, through: end, by: step).map { $0 }
      corners.append(end - fadeOut)
    }
    corners += gain.envelope.map(\.time).filter { $0 > start && $0 < end }
    let sorted = corners.filter { $0 >= start && $0 <= end }.sorted()
    var unique: [TimeInterval] = []
    for corner in sorted where unique.last.map({ corner - $0 > minimumDuration }) ?? true {
      unique.append(corner)
    }
    if let last = unique.last, last < end { unique[unique.count - 1] = end }

    guard unique.count > 1 else { return [] }
    let volumes = unique.map(value)
    if Set(volumes).count == 1 {
      return [Ramp(start: start, end: end, from: volumes[0], to: volumes[0], isFirst: true)]
    }
    return (0 ..< unique.count - 1).map { index in
      Ramp(
        start: unique[index],
        end: unique[index + 1],
        from: volumes[index],
        to: volumes[index + 1],
        isFirst: false
      )
    }
  }

  /// `base` (the recording's own tracks, or nil) with the sound tracks added.
  static func audioMix(
    base: AVMutableAudioMix?,
    layout: Layout,
    gains: [String: Gain]
  ) -> AVMutableAudioMix? {
    guard !layout.isEmpty else { return base }
    let mix = base ?? AVMutableAudioMix()
    let soundTracks = layout.trackIDs
    let kept = mix.inputParameters.filter { !soundTracks.contains($0.trackID) }
    mix.inputParameters = kept + mixParameters(for: layout, gains: gains)
    return mix
  }
}
