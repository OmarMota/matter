//
//  VideoEditorAudioLaneView.swift
//  Matter
//
//  The timeline's audio lane: each piece's waveform under its frames, drawn as
//  thin chalk bars, brighter for the part already played. Spaces are silent and
//  draw nothing.
//

import AVFoundation
import SwiftUI

struct VideoEditorAudioLaneView: View {
  let state: VideoEditorState
  @ObservedObject var waveforms: VideoEditorWaveformCache
  @ObservedObject var playbackState: VideoEditorPlaybackState
  @StateObject private var observation: VideoEditorTimelineObservation
  let timelineWidth: CGFloat
  let height: CGFloat
  let visibleRange: ClosedRange<CGFloat>?

  /// One bar every 3 pt, 2 pt wide (brand/editor.html).
  private static let barPitch: CGFloat = 3
  private static let barWidth: CGFloat = 2

  init(
    state: VideoEditorState,
    timelineWidth: CGFloat,
    height: CGFloat,
    visibleRange: ClosedRange<CGFloat>?
  ) {
    self.state = state
    _waveforms = ObservedObject(wrappedValue: state.waveformCache)
    _playbackState = ObservedObject(wrappedValue: state.playbackState)
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .clips))
    self.timelineWidth = timelineWidth
    self.height = height
    self.visibleRange = visibleRange
  }

  var body: some View {
    let _ = observation.revision
    let placements = state.placements
    let duration = max(0.0001, CMTimeGetSeconds(state.timelineDuration))
    let played = CGFloat(CMTimeGetSeconds(playbackState.currentTime) / duration) * timelineWidth
    let range = visibleRange ?? (0 ... timelineWidth)

    return ZStack(alignment: .topLeading) {
      Rectangle()
        .strokeBorder(EditorBrand.ink(0.08), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))

      Canvas { context, size in
        for placement in placements {
          draw(placement, duration: duration, played: played, range: range, in: &context, height: size.height)
        }
      }
      .allowsHitTesting(false)
    }
    .frame(width: timelineWidth, height: height)
    .onAppear { loadWaveforms() }
    .onChange(of: state.clips) { _ in loadWaveforms() }
  }

  private func draw(
    _ placement: TimelineSequence.Placement,
    duration: TimeInterval,
    played: CGFloat,
    range: ClosedRange<CGFloat>,
    in context: inout GraphicsContext,
    height: CGFloat
  ) {
    guard let values = waveforms.peaks(for: url(for: placement.clip)), !values.isEmpty else { return }
    let startX = CGFloat(placement.start / duration) * timelineWidth + 2
    let endX = CGFloat(placement.end / duration) * timelineWidth - 2
    guard endX > startX, endX >= range.lowerBound, startX <= range.upperBound else { return }

    let secondsPerPoint = TimeInterval(1 / max(0.0001, timelineWidth / CGFloat(duration)))
    var x = max(startX, range.lowerBound - Self.barPitch)
    // Keep bars on a fixed grid relative to the piece so they do not shimmer while scrolling.
    x = startX + ((x - startX) / Self.barPitch).rounded(.down) * Self.barPitch
    var playedPath = Path()
    var restPath = Path()
    let limit = min(endX, range.upperBound + Self.barPitch)
    while x < limit {
      let sourceStart = placement.clip.sourceStart + TimeInterval(x - startX) * secondsPerPoint
      let sourceEnd = sourceStart + TimeInterval(Self.barPitch) * secondsPerPoint
      let peak = CGFloat(VideoEditorWaveformCache.peak(in: values, from: sourceStart, to: sourceEnd))
      let barHeight = max(1, peak * (height - 10))
      let bar = CGRect(x: x, y: (height - barHeight) / 2, width: Self.barWidth, height: barHeight)
      if x < played {
        playedPath.addRect(bar)
      } else {
        restPath.addRect(bar)
      }
      x += Self.barPitch
    }
    context.fill(playedPath, with: .color(EditorBrand.ink(0.85)))
    context.fill(restPath, with: .color(EditorBrand.ink(0.28)))
  }

  private func url(for clip: TimelineClip) -> URL {
    clip.url ?? state.editingSourceURL
  }

  private func loadWaveforms() {
    for clip in state.clips {
      waveforms.ensureLoaded(for: url(for: clip))
    }
  }
}
