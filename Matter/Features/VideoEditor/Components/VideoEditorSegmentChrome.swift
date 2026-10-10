//
//  VideoEditorSegmentChrome.swift
//  Matter
//
//  Shared studio-style chrome for timeline segment blocks (zoom + speed tracks)
//

import SwiftUI

/// Matte chip chrome used by zoom and speed timeline segment blocks.
///
/// One fill, one soft top-light, one hairline border, one state overlay —
/// every layer is drawn inside the block bounds so the rendered footprint
/// always matches the segment it represents: no glow, halo, or sheen can
/// bleed past the chip edge and read as a second, larger block.
struct TimelineSegmentChrome: View {
  let height: CGFloat
  let baseColor: Color
  let isHovered: Bool
  let isSelected: Bool
  let isDragging: Bool
  let borderColor: Color
  var borderStyle: StrokeStyle

  init(
    height: CGFloat,
    baseColor: Color,
    isHovered: Bool = false,
    isSelected: Bool = false,
    isDragging: Bool = false,
    borderColor: Color = .clear,
    borderStyle: StrokeStyle = StrokeStyle(lineWidth: 1),
    cornerRadius: CGFloat? = nil
  ) {
    self.height = height
    self.baseColor = baseColor
    self.isHovered = isHovered
    self.isSelected = isSelected
    self.isDragging = isDragging
    self.borderColor = borderColor
    self.borderStyle = borderStyle
    self.cornerRadius = cornerRadius ?? Radius.control(forHeight: height)
  }

  private let cornerRadius: CGFloat

  var body: some View {
    // Hard edges, one flat fill, one border (brand/editor.html `.zseg`).
    let shape = Rectangle()

    shape
      .fill(baseColor)
      .overlay(
        shape.fill(EditorBrand.ink(isHovered ? 0.05 : 0))
      )
      .overlay(
        shape.fill(Color.black.opacity(isDragging ? 0.14 : 0))
      )
      .overlay(
        shape.strokeBorder(borderColor, style: borderStyle)
      )
  }
}

/// Rounded grip indicator drawn inside the resize zone of a segment block.
/// Grip only — no zone highlight, so block ends stay clean while the bar
/// still reads as the resize affordance.
struct TimelineSegmentHandleIndicator: View {
  let height: CGFloat
  let gripOpacity: Double

  var body: some View {
    Rectangle()
      .fill(EditorBrand.ink(gripOpacity * 0.6))
      .frame(width: 2, height: height * 0.5)
  }
}

/// Lane background shared by the zoom and speed timeline tracks.
struct TimelineTrackLaneWell: View {
  var body: some View {
    // A row of the timeline: a faint band and a hairline under it.
    Rectangle()
      .fill(EditorBrand.ink(0.015))
      .overlay(alignment: .bottom) { Rectangle().fill(EditorBrand.ink(0.06)).frame(height: 1) }
  }
}
