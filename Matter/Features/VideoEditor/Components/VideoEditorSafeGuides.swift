//
//  VideoEditorSafeGuides.swift
//  Matter
//
//  Title/Action Safe guides over the picture, After Effects style: the action-
//  safe rectangle at 90% of the frame, title-safe at 80%, a centre crosshair
//  with ticks at the middle of each edge, and on request the rule of thirds
//  and the crops the socials will make (9:16, 1:1, 4:5).
//
//  Lines are one device pixel, snapped to the pixel grid so they stay crisp at
//  any preview size, drawn light over a dark one-pixel shadow so they read on
//  any picture. They live in the preview only: nothing here reaches an export.
//  Which layers show, and whether the guides are on, is a user setting.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Layers

struct VideoEditorGuideLayers: OptionSet, Hashable {
  let rawValue: Int

  static let safeAreas = VideoEditorGuideLayers(rawValue: 1 << 0)
  static let thirds = VideoEditorGuideLayers(rawValue: 1 << 1)
  static let centre = VideoEditorGuideLayers(rawValue: 1 << 2)
  static let social9x16 = VideoEditorGuideLayers(rawValue: 1 << 3)
  static let social1x1 = VideoEditorGuideLayers(rawValue: 1 << 4)
  static let social4x5 = VideoEditorGuideLayers(rawValue: 1 << 5)

  static let defaultLayers: VideoEditorGuideLayers = [.safeAreas, .centre]

  /// Social crops: the layer, its label and its width / height.
  static let socialCrops: [(layer: VideoEditorGuideLayers, label: String, aspect: CGFloat)] = [
    (.social9x16, "9:16", 9.0 / 16.0),
    (.social1x1, "1:1", 1),
    (.social4x5, "4:5", 4.0 / 5.0),
  ]
}

/// The user's guide choice, kept in UserDefaults across windows and launches.
@MainActor
final class VideoEditorGuideSettings: ObservableObject {
  static let shared = VideoEditorGuideSettings()

  static let visibleKey = "videoEditor.guides.visible"
  static let layersKey = "videoEditor.guides.layers"

  private let defaults: UserDefaults

  @Published var isVisible: Bool {
    didSet { defaults.set(isVisible, forKey: Self.visibleKey) }
  }

  @Published var layers: VideoEditorGuideLayers {
    didSet { defaults.set(layers.rawValue, forKey: Self.layersKey) }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    isVisible = defaults.bool(forKey: Self.visibleKey)
    if defaults.object(forKey: Self.layersKey) != nil {
      layers = VideoEditorGuideLayers(rawValue: defaults.integer(forKey: Self.layersKey))
    } else {
      layers = .defaultLayers
    }
  }

  /// Turn one layer on or off. Picking a layer shows the guides.
  func toggle(_ layer: VideoEditorGuideLayers) {
    if layers.contains(layer) {
      layers.remove(layer)
    } else {
      layers.insert(layer)
      isVisible = true
    }
  }
}

// MARK: - Geometry

nonisolated enum VideoEditorGuideGeometry {
  /// A rectangle `fraction` of the frame's size, centred (90% action, 80% title).
  static func safeRect(in frame: CGRect, fraction: CGFloat) -> CGRect {
    frame.insetBy(dx: frame.width * (1 - fraction) / 2, dy: frame.height * (1 - fraction) / 2)
  }

  /// The largest rectangle of `aspect` (width / height) centred in the frame.
  static func cropRect(in frame: CGRect, aspect: CGFloat) -> CGRect {
    guard frame.width > 0, frame.height > 0, aspect > 0 else { return frame }
    let size = frame.width / frame.height > aspect
      ? CGSize(width: frame.height * aspect, height: frame.height)
      : CGSize(width: frame.width, height: frame.width / aspect)
    return CGRect(
      x: frame.midX - size.width / 2,
      y: frame.midY - size.height / 2,
      width: size.width,
      height: size.height
    )
  }

  /// Centre of the device pixel nearest `value`, so a one-pixel line covers
  /// exactly one pixel.
  static func pixelCentre(_ value: CGFloat, scale: CGFloat) -> CGFloat {
    ((value * scale).rounded(.down) + 0.5) / scale
  }
}

// MARK: - Overlay

struct VideoEditorSafeGuidesOverlay: View {
  let layers: VideoEditorGuideLayers
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    Canvas { context, size in
      draw(in: &context, frame: CGRect(origin: .zero, size: size))
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func draw(in context: inout GraphicsContext, frame: CGRect) {
    let scale = max(1, displayScale)
    var solid = Path()
    var dashed = Path()
    var labels: [(String, CGPoint)] = []

    if layers.contains(.thirds) {
      for fraction in [1.0 / 3.0, 2.0 / 3.0] {
        addLine(&solid, from: CGPoint(x: frame.width * fraction, y: 0), to: CGPoint(x: frame.width * fraction, y: frame.height), scale: scale)
        addLine(&solid, from: CGPoint(x: 0, y: frame.height * fraction), to: CGPoint(x: frame.width, y: frame.height * fraction), scale: scale)
      }
    }

    if layers.contains(.safeAreas) {
      for (fraction, label) in [(CGFloat(0.9), "ACTION SAFE"), (CGFloat(0.8), "TITLE SAFE")] {
        let rect = VideoEditorGuideGeometry.safeRect(in: frame, fraction: fraction)
        addRect(&solid, rect, scale: scale)
        labels.append((label, CGPoint(x: rect.minX + 4, y: rect.minY + 3)))
      }
    }

    if layers.contains(.centre) {
      let centre = CGPoint(x: frame.midX, y: frame.midY)
      let arm = min(14, min(frame.width, frame.height) * 0.04)
      addLine(&solid, from: CGPoint(x: centre.x - arm, y: centre.y), to: CGPoint(x: centre.x + arm, y: centre.y), scale: scale)
      addLine(&solid, from: CGPoint(x: centre.x, y: centre.y - arm), to: CGPoint(x: centre.x, y: centre.y + arm), scale: scale)
      // Ticks at each edge's midpoint, pointing in.
      let tick = min(10, min(frame.width, frame.height) * 0.03)
      addLine(&solid, from: CGPoint(x: centre.x, y: 0), to: CGPoint(x: centre.x, y: tick), scale: scale)
      addLine(&solid, from: CGPoint(x: centre.x, y: frame.height - tick), to: CGPoint(x: centre.x, y: frame.height), scale: scale)
      addLine(&solid, from: CGPoint(x: 0, y: centre.y), to: CGPoint(x: tick, y: centre.y), scale: scale)
      addLine(&solid, from: CGPoint(x: frame.width - tick, y: centre.y), to: CGPoint(x: frame.width, y: centre.y), scale: scale)
    }

    for crop in VideoEditorGuideLayers.socialCrops where layers.contains(crop.layer) {
      let rect = VideoEditorGuideGeometry.cropRect(in: frame, aspect: crop.aspect)
      guard abs(rect.width - frame.width) > 1 || abs(rect.height - frame.height) > 1 else { continue }
      addRect(&dashed, rect, scale: scale)
      labels.append((crop.label, CGPoint(x: rect.minX + 4, y: rect.maxY - 13)))
    }

    let pixel = 1 / scale
    let shadow = GraphicsContext.Shading.color(Color.black.opacity(0.6))
    let light = GraphicsContext.Shading.color(Color.white.opacity(0.85))
    let dash = StrokeStyle(lineWidth: pixel, dash: [4, 3])
    // Dark first, one pixel down-right, then the light line on top.
    var shadowContext = context
    shadowContext.translateBy(x: pixel, y: pixel)
    shadowContext.stroke(solid, with: shadow, lineWidth: pixel)
    shadowContext.stroke(dashed, with: shadow, style: dash)
    context.stroke(solid, with: light, lineWidth: pixel)
    context.stroke(dashed, with: light, style: dash)

    for (text, point) in labels {
      let shadowText = context.resolve(Text(text).font(EditorBrand.mono(8)).foregroundColor(Color.black.opacity(0.7)))
      context.draw(shadowText, at: CGPoint(x: point.x + pixel, y: point.y + pixel), anchor: .topLeading)
      let label = context.resolve(Text(text).font(EditorBrand.mono(8)).foregroundColor(Color.white.opacity(0.85)))
      context.draw(label, at: point, anchor: .topLeading)
    }
  }

  private func addLine(_ path: inout Path, from: CGPoint, to: CGPoint, scale: CGFloat) {
    let snap = { (value: CGFloat) in VideoEditorGuideGeometry.pixelCentre(value, scale: scale) }
    // Snap the axis the line is thin in.
    if abs(from.x - to.x) < 0.001 {
      path.move(to: CGPoint(x: snap(from.x), y: from.y))
      path.addLine(to: CGPoint(x: snap(to.x), y: to.y))
    } else {
      path.move(to: CGPoint(x: from.x, y: snap(from.y)))
      path.addLine(to: CGPoint(x: to.x, y: snap(to.y)))
    }
  }

  private func addRect(_ path: inout Path, _ rect: CGRect, scale: CGFloat) {
    let snap = { (value: CGFloat) in VideoEditorGuideGeometry.pixelCentre(value, scale: scale) }
    path.addRect(CGRect(
      x: snap(rect.minX),
      y: snap(rect.minY),
      width: snap(rect.maxX) - snap(rect.minX),
      height: snap(rect.maxY) - snap(rect.minY)
    ))
  }
}

// MARK: - Control

/// The # button under the picture: click shows or hides the guides, the arrow
/// (or a right-click) picks the layers.
struct VideoEditorGuidesControl: View {
  @ObservedObject var settings: VideoEditorGuideSettings = .shared

  var body: some View {
    HStack(spacing: 0) {
      Button {
        settings.isVisible.toggle()
      } label: {
        Image(systemName: "grid")
          .font(.system(size: 12, weight: .medium))
      }
      .buttonStyle(EditorIconButtonStyle(size: VideoControlsView.buttonSize, isOn: settings.isVisible))
      .help(L10n.VideoProject.guidesHint)
      .contextMenu { layerItems }

      Menu {
        layerItems
      } label: {
        Image(systemName: "chevron.down")
          .font(.system(size: 9, weight: .semibold))
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .frame(width: 16, height: VideoControlsView.buttonSize)
      .help(L10n.VideoProject.guideLayersHint)
    }
  }

  @ViewBuilder
  private var layerItems: some View {
    Toggle(L10n.VideoProject.guideSafeAreas, isOn: binding(.safeAreas))
    Toggle(L10n.VideoProject.guideCentre, isOn: binding(.centre))
    Toggle(L10n.VideoProject.guideThirds, isOn: binding(.thirds))
    Divider()
    ForEach(VideoEditorGuideLayers.socialCrops, id: \.label) { crop in
      Toggle(L10n.VideoProject.guideSocialCrop(crop.label), isOn: binding(crop.layer))
    }
  }

  private func binding(_ layer: VideoEditorGuideLayers) -> Binding<Bool> {
    Binding(
      get: { settings.layers.contains(layer) },
      set: { isOn in
        if isOn != settings.layers.contains(layer) { settings.toggle(layer) }
      }
    )
  }
}
