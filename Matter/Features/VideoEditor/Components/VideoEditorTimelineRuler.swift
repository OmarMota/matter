//
//  VideoEditorTimelineRuler.swift
//  Matter
//
//  Time ruler along the top of the timeline (brand/editor.html): a tick every
//  second standing on a baseline, a taller labelled tick every 10 s — every 5 s
//  once zoomed in — with the label in mono above it. The step widens on long
//  timelines so labels never collide.
//

import AVFoundation
import SwiftUI

/// Time ruler rendered at the top of the timeline content.
struct TimelineRulerView: View {
  let duration: CMTime
  let timelineWidth: CGFloat
  var visibleRange: ClosedRange<CGFloat>? = nil

  /// Lane height, shared with the timeline container so the playhead spans it exactly.
  static let height: CGFloat = 34

  private static let baselineInset: CGFloat = 6
  private static let majorTickHeight: CGFloat = 12
  private static let minorTickHeight: CGFloat = 6
  /// Labels sit 20 pt above the bottom edge.
  private static let labelCenterY: CGFloat = 34 - 20 - 6

  /// Minimum pixel spacing between labelled ticks, and between plain ticks.
  private static let minMajorSpacing: CGFloat = 56
  private static let minMinorSpacing: CGFloat = 6
  private static let minLabelHalfWidth: CGFloat = 16

  /// 10 s by default, 5 s when zoomed in; longer steps only when 10 s would crowd.
  private static let majorSteps: [TimeInterval] = [5, 10, 30, 60, 120, 300, 600, 1800]
  private static let majorTickColor = EditorBrand.ink(0.5)
  private static let minorTickColor = EditorBrand.ink(0.22)

  var body: some View {
    let range = visibleRange ?? (0 ... max(0, timelineWidth))
    return ZStack(alignment: .leading) {
      Canvas { context, size in
        var translatedContext = context
        translatedContext.translateBy(x: -range.lowerBound, y: 0)
        drawRuler(in: translatedContext, size: CGSize(width: timelineWidth, height: size.height))
      }
      .frame(width: max(0, range.upperBound - range.lowerBound), height: Self.height)
      .offset(x: range.lowerBound)
    }
    .frame(width: timelineWidth, height: Self.height, alignment: .leading)
  }

  /// The labelled step for a density: 5 s when it fits comfortably, else 10 s and up.
  static func majorStep(pixelsPerSecond: CGFloat) -> TimeInterval {
    // 5 s only once there is room for twice the minimum spacing (zoomed in).
    if 5 * pixelsPerSecond >= minMajorSpacing * 2 { return 5 }
    return majorSteps.dropFirst().first { $0 * pixelsPerSecond >= minMajorSpacing } ?? majorSteps.last!
  }

  // MARK: - Ticks

  private func drawRuler(in context: GraphicsContext, size: CGSize) {
    let durationSeconds = max(0, CMTimeGetSeconds(duration))
    guard durationSeconds > 0, timelineWidth > 0, size.width > 0 else { return }

    let pixelsPerSecond = timelineWidth / durationSeconds
    let majorStep = Self.majorStep(pixelsPerSecond: pixelsPerSecond)
    // A plain tick per second while they stay apart; per fifth of a step past that.
    let minorStep: TimeInterval = pixelsPerSecond >= Self.minMinorSpacing ? 1 : majorStep / 5
    let showsMinor = minorStep * pixelsPerSecond >= Self.minMinorSpacing

    let range = visibleRange ?? (0 ... timelineWidth)
    let firstIndex = max(0, Int(floor(Double(range.lowerBound / pixelsPerSecond) / minorStep)) - 1)
    let lastIndex = min(
      Int((durationSeconds / minorStep).rounded(.up)),
      Int(ceil(Double(range.upperBound / pixelsPerSecond) / minorStep)) + 1
    )
    guard firstIndex <= lastIndex else { return }
    let ticksPerMajor = max(1, Int((majorStep / minorStep).rounded()))
    for index in firstIndex ... lastIndex {
      let time = TimeInterval(index) * minorStep
      guard time <= durationSeconds + 1e-6 else { break }
      let x = CGFloat(time / durationSeconds) * timelineWidth
      if index % ticksPerMajor == 0 {
        drawTick(in: context, x: x, size: size, height: Self.majorTickHeight, color: Self.majorTickColor)
        drawLabel(in: context, x: x, size: size, text: EditorBrand.clock(time))
      } else if showsMinor {
        drawTick(in: context, x: x, size: size, height: Self.minorTickHeight, color: Self.minorTickColor)
      }
    }
  }

  private func drawTick(in context: GraphicsContext, x: CGFloat, size: CGSize, height: CGFloat, color: Color) {
    var tick = Path()
    // Ticks stand on a baseline near the bottom; clamp so a tick landing exactly on
    // the trailing edge stays visible.
    let bottom = size.height - Self.baselineInset
    tick.addRect(CGRect(x: min(x, size.width - 1), y: bottom - height, width: 1, height: height))
    context.fill(tick, with: .color(color))
  }

  private func drawLabel(in context: GraphicsContext, x: CGFloat, size: CGSize, text: String) {
    let halfWidth = max(Self.minLabelHalfWidth, CGFloat(text.count) * 3.3)
    guard size.width >= halfWidth * 2 else { return }
    let centerX = max(halfWidth, min(x, size.width - halfWidth))
    let label = Text(text)
      .font(EditorBrand.mono(10.5))
      .foregroundColor(EditorBrand.ink50)
    context.draw(label, at: CGPoint(x: centerX, y: Self.labelCenterY), anchor: .center)
  }
}

// MARK: - Preview

#Preview {
  VStack(spacing: 12) {
    TimelineRulerView(
      duration: CMTime(seconds: 35, preferredTimescale: 600),
      timelineWidth: 400
    )
    TimelineRulerView(
      duration: CMTime(seconds: 90, preferredTimescale: 600),
      timelineWidth: 400
    )
    TimelineRulerView(
      duration: CMTime(seconds: 630, preferredTimescale: 600),
      timelineWidth: 400
    )
  }
  .padding()
  .background(Color.black)
}
