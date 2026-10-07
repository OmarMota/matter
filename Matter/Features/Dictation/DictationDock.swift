//
//  DictationDock.swift
//  Matter
//
//  Where the Voice widget sits: one of the four screen edges and a spot
//  along it, kept as a fraction so the same place works on every screen.
//  Pure geometry (no AppKit), so it is tested on its own.
//

import CoreGraphics
import Foundation

enum DictationDock {
  enum Edge: String, CaseIterable {
    case left, right, top, bottom

    /// Left and right edges: the widget stands upright.
    var isVertical: Bool { self == .left || self == .right }
  }

  /// An edge and where along it: 0 = the bottom/left end, 1 = the top/right
  /// end, measured at the widget's centre.
  struct Placement: Equatable {
    var edge: Edge
    var fraction: CGFloat

    init(edge: Edge, fraction: CGFloat) {
      self.edge = edge
      self.fraction = fraction.isFinite ? min(1, max(0, fraction)) : 0.5
    }

    /// The default: left edge, halfway up — within reach, out of the way.
    static let standard = Placement(edge: .left, fraction: 0.5)

    /// "left:0.5" — the format the widget has always saved.
    var stored: String { "\(edge.rawValue):\(Double(fraction))" }

    init?(stored: String) {
      let parts = stored.split(separator: ":")
      guard parts.count == 2, let edge = Edge(rawValue: String(parts[0])), let f = Double(parts[1]) else { return nil }
      self.init(edge: edge, fraction: CGFloat(f))
    }

    /// The nearest edge of `frame` to `point`, and where along it.
    init(nearest point: CGPoint, in frame: CGRect) {
      let distances: [(Edge, CGFloat)] = [
        (.left, point.x - frame.minX), (.right, frame.maxX - point.x),
        (.bottom, point.y - frame.minY), (.top, frame.maxY - point.y),
      ]
      // Ties go to the side edges (the first listed), the default home.
      let edge = distances.min { $0.1 < $1.1 }?.0 ?? .left
      let along = edge.isVertical
        ? (point.y - frame.minY) / max(frame.height, 1)
        : (point.x - frame.minX) / max(frame.width, 1)
      self.init(edge: edge, fraction: along)
    }
  }

  /// The widget's frame on a screen whose usable area is `visible`: flush
  /// against its edge (`margin` away), centred on its spot along the edge,
  /// and never past the screen's ends (`inset` from them).
  static func frame(
    size: CGSize, placement: Placement, in visible: CGRect,
    margin: CGFloat = 2, inset: CGFloat = 4
  ) -> CGRect {
    let along = placement.fraction
    var origin: CGPoint
    switch placement.edge {
    case .left:
      origin = CGPoint(x: visible.minX + margin, y: visible.minY + along * visible.height - size.height / 2)
    case .right:
      origin = CGPoint(x: visible.maxX - margin - size.width, y: visible.minY + along * visible.height - size.height / 2)
    case .top:
      origin = CGPoint(x: visible.minX + along * visible.width - size.width / 2, y: visible.maxY - margin - size.height)
    case .bottom:
      origin = CGPoint(x: visible.minX + along * visible.width - size.width / 2, y: visible.minY + margin)
    }
    origin.x = clamp(origin.x, visible.minX + (placement.edge == .left ? margin : inset),
                     visible.maxX - size.width - (placement.edge == .right ? margin : inset))
    origin.y = clamp(origin.y, visible.minY + (placement.edge == .bottom ? margin : inset),
                     visible.maxY - size.height - (placement.edge == .top ? margin : inset))
    return CGRect(origin: origin, size: size)
  }

  /// The screen (by index into `frames`) holding `point`; off every screen,
  /// the closest one. Nil only when there are no screens.
  static func screenIndex(for point: CGPoint, in frames: [CGRect]) -> Int? {
    if let inside = frames.firstIndex(where: { contains($0, point) }) { return inside }
    return frames.indices.min { distance(point, frames[$0]) < distance(point, frames[$1]) }
  }

  /// Where a widget dropped at `center` docks: the nearest edge of the
  /// screen it was dropped on (`frames` are whole screens, `visibles` their
  /// usable areas, index for index).
  static func drop(at center: CGPoint, frames: [CGRect], visibles: [CGRect]) -> Placement? {
    guard let i = screenIndex(for: center, in: frames), visibles.indices.contains(i) else { return nil }
    return Placement(nearest: center, in: visibles[i])
  }

  /// The older absolute "x,y" position: keep its edge and spot.
  static func migrate(legacy raw: String, frames: [CGRect], visibles: [CGRect]) -> Placement? {
    let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 2 else { return nil }
    let point = CGPoint(x: parts[0], y: parts[1])
    guard let i = frames.firstIndex(where: { contains($0, point) }), visibles.indices.contains(i) else { return nil }
    return Placement(nearest: point, in: visibles[i])
  }

  // MARK: - Helpers

  private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
    // A widget wider than the screen: keep its start on screen.
    high < low ? low : min(max(value, low), high)
  }

  /// Half-open like NSMouseInRect: a point on the shared border of two
  /// side-by-side screens belongs to one of them only.
  private static func contains(_ rect: CGRect, _ point: CGPoint) -> Bool {
    point.x >= rect.minX && point.x < rect.maxX && point.y >= rect.minY && point.y < rect.maxY
  }

  private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
    let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
    let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
    return (dx * dx + dy * dy).squareRoot()
  }
}
