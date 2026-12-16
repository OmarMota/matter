//
//  CameraStudioBackgroundPanel.swift
//  Matter
//
//  The Background popover of Camera Studio: off, blur (with its amount),
//  color, image or a looping video, and what cuts you out (the AI or a
//  green screen). Colors come from a Figma-style picker — saturation and
//  brightness square, hue strip, hex field — with a considered palette and
//  the last colors used, instead of the system color panel.
//

import SwiftUI

// MARK: - Color math

enum CameraStudioColor {
  /// "#rrggbb", "rrggbb" or "#rgb" → "#RRGGBB"; nil when it isn't a color.
  static func normalize(_ text: String) -> String? {
    var hex = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    if hex.hasPrefix("#") { hex.removeFirst() }
    if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
    guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
    return "#" + hex
  }

  static func rgb(_ hex: String) -> (Double, Double, Double)? {
    guard let normalized = normalize(hex), let value = UInt32(normalized.dropFirst(), radix: 16) else { return nil }
    return (Double(value >> 16 & 0xFF) / 255, Double(value >> 8 & 0xFF) / 255, Double(value & 0xFF) / 255)
  }

  static func hex(r: Double, g: Double, b: Double) -> String {
    func byte(_ v: Double) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
  }

  static func hsb(_ hex: String) -> (h: Double, s: Double, b: Double) {
    guard let (r, g, b) = rgb(hex) else { return (0, 0, 0) }
    let maxV = max(r, g, b), minV = min(r, g, b), delta = maxV - minV
    var h = 0.0
    if delta > 0 {
      if maxV == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
      else if maxV == g { h = (b - r) / delta + 2 }
      else { h = (r - g) / delta + 4 }
      h /= 6
      if h < 0 { h += 1 }
    }
    return (h, maxV == 0 ? 0 : delta / maxV, maxV)
  }

  static func hex(h: Double, s: Double, b: Double) -> String {
    let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6))
    let p = b * (1 - s), q = b * (1 - f * s), t = b * (1 - (1 - f) * s)
    let (r, g, bl): (Double, Double, Double) = switch i {
    case 0: (b, t, p)
    case 1: (q, b, p)
    case 2: (p, b, t)
    case 3: (p, q, b)
    case 4: (t, p, b)
    default: (b, p, q)
    }
    return hex(r: r, g: g, b: bl)
  }

  static func color(_ hex: String) -> Color {
    let (r, g, b) = rgb(hex) ?? (0, 0, 0)
    return Color(.sRGB, red: r, green: g, blue: b)
  }

  /// Studio backdrops: deep neutrals first, then muted colors that sit
  /// well behind skin, then a few brighter ones.
  static let palette = [
    "#0F0F12", "#1C1C1F", "#3A3A3F", "#8A8A8F", "#E6E4DF", "#F4F8E9",
    "#1E2A44", "#24415E", "#0E5A5A", "#1F3A2E", "#5E7D5A", "#C9B79C",
    "#7A2E2E", "#C2553A", "#E8A23A", "#E8C4B8", "#4B2E6B", "#2D8BFF",
  ]
}

// MARK: - Popover

struct CameraStudioBackgroundPanel: View {
  @ObservedObject var state: CameraStudioState

  private let ink = Color.white
  private let hairline = Color.white.opacity(0.1)

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      label("BACKGROUND")
      modes
      detail
      Rectangle().fill(hairline).frame(height: 1)
      label("CUT OUT WITH")
      cutouts
    }
    .padding(16)
    .frame(width: 300)
    .background(Color(red: 0.04, green: 0.04, blue: 0.04))
    .preferredColorScheme(.dark)
  }

  private func label(_ text: String) -> some View {
    Text(text).font(.system(size: 10.5, design: .monospaced)).tracking(1).foregroundStyle(ink.opacity(0.4))
  }

  private var modes: some View {
    segmented(CameraStudioState.BackgroundMode.allCases, selected: state.backgroundMode, title: \.label) { mode in
      switch mode {
      case .image where state.backgroundImageURL == nil: state.chooseBackgroundImage()
      case .video where state.backgroundVideoURL == nil: state.chooseBackgroundVideo()
      default: state.backgroundMode = mode
      }
    }
  }

  private var cutouts: some View {
    segmented(CameraStudioState.Cutout.allCases, selected: state.cutout, title: \.label) { state.cutout = $0 }
  }

  private func segmented<T: Identifiable & Equatable>(
    _ items: [T], selected: T, title: KeyPath<T, String>, pick: @escaping (T) -> Void
  ) -> some View {
    HStack(spacing: 2) {
      ForEach(items) { item in
        let on = item == selected
        Button { pick(item) } label: {
          Text(item[keyPath: title])
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .foregroundStyle(on ? Color.black : ink.opacity(0.6))
            .background(Capsule().fill(on ? ink : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(3)
    .background(Capsule().fill(Color.black.opacity(0.4)))
    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15)))
  }

  @ViewBuilder private var detail: some View {
    switch state.backgroundMode {
    case .none:
      note("The room as the camera sees it.")
    case .blur:
      MatterSlider(label: "Amount", value: $state.blurAmount, range: 8...60, height: 34, rounded: true)
      note("The room stays, softly out of focus. Uses the AI cutout.")
    case .color:
      FigmaColorPicker(
        hex: state.backgroundHex, recent: state.recentColors,
        preview: { state.backgroundHex = $0 }, commit: { state.commitColor($0) }
      )
    case .image:
      fileRow(name: state.backgroundImageURL == nil ? "No image yet" : "Image", action: "Choose Image…") {
        state.chooseBackgroundImage()
      }
    case .video:
      fileRow(name: state.backgroundVideoURL == nil ? "No video yet" : "Video · loops, no sound", action: "Choose Video…") {
        state.chooseBackgroundVideo()
      }
    }
  }

  private func note(_ text: String) -> some View {
    Text(text).font(.system(size: 11.5)).foregroundStyle(ink.opacity(0.5)).fixedSize(horizontal: false, vertical: true)
  }

  private func fileRow(name: String, action: String, perform: @escaping () -> Void) -> some View {
    HStack {
      Text(name).font(.system(size: 12)).foregroundStyle(ink.opacity(0.7))
      Spacer()
      Button(action, action: perform)
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12).frame(height: 26)
        .foregroundStyle(Color.black)
        .background(Capsule().fill(ink))
    }
  }
}

// MARK: - Picker

/// Saturation × brightness square, hue strip, hex field, palette and the
/// recent colors. Dragging previews live; the color is kept (and goes to
/// the recent ones) on release, on Return in the field, or on a swatch.
struct FigmaColorPicker: View {
  let hex: String
  let recent: [String]
  /// While dragging: shown, not kept.
  let preview: (String) -> Void
  let commit: (String) -> Void

  @State private var hue = 0.0
  @State private var saturation = 0.0
  @State private var brightness = 0.0
  @State private var field = ""
  @State private var loaded = ""

  private var current: String { CameraStudioColor.hex(h: hue, s: saturation, b: brightness) }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      square
      hueStrip
      HStack(spacing: 8) {
        RoundedRectangle(cornerRadius: 4).fill(CameraStudioColor.color(current))
          .frame(width: 26, height: 26)
          .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.2)))
        Text("#").font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.white.opacity(0.4))
        TextField("RRGGBB", text: $field)
          .textFieldStyle(.plain)
          .font(.system(size: 12.5, design: .monospaced))
          .frame(height: 26)
          .padding(.horizontal, 8)
          .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06)))
          .onSubmit { applyField() }
      }
      swatches(CameraStudioColor.palette)
      if !recent.isEmpty {
        Text("RECENT").font(.system(size: 10, design: .monospaced)).tracking(1).foregroundStyle(Color.white.opacity(0.35))
        swatches(recent)
      }
    }
    .onAppear(perform: load)
    .onChange(of: hex) { load() }
  }

  private func load() {
    guard hex != loaded else { return }
    loaded = hex
    (hue, saturation, brightness) = CameraStudioColor.hsb(hex)
    field = String(hex.dropFirst())
  }

  /// Live while dragging, kept on release.
  private func update(final: Bool) {
    field = String(current.dropFirst())
    loaded = current
    if final { commit(current) } else { preview(current) }
  }

  private func applyField() {
    guard let normalized = CameraStudioColor.normalize(field) else {
      field = String(current.dropFirst())
      return
    }
    (hue, saturation, brightness) = CameraStudioColor.hsb(normalized)
    loaded = normalized
    commit(normalized)
  }

  private var square: some View {
    GeometryReader { geometry in
      let size = geometry.size
      ZStack(alignment: .topLeading) {
        Rectangle().fill(Color(hue: hue, saturation: 1, brightness: 1))
        LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
        LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
        Circle()
          .strokeBorder(Color.white, lineWidth: 2)
          .background(Circle().fill(CameraStudioColor.color(current)))
          .frame(width: 14, height: 14)
          .shadow(color: .black.opacity(0.4), radius: 2)
          .offset(x: saturation * size.width - 7, y: (1 - brightness) * size.height - 7)
      }
      .clipShape(RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0)
        .onChanged { value in
          saturation = max(0, min(1, value.location.x / size.width))
          brightness = 1 - max(0, min(1, value.location.y / size.height))
          update(final: false)
        }
        .onEnded { _ in update(final: true) })
    }
    .frame(height: 150)
  }

  private var hueStrip: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      ZStack(alignment: .leading) {
        LinearGradient(
          colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { Color(hue: $0, saturation: 1, brightness: 1) },
          startPoint: .leading, endPoint: .trailing
        )
        .clipShape(Capsule())
        Circle()
          .strokeBorder(Color.white, lineWidth: 2)
          .background(Circle().fill(Color(hue: hue, saturation: 1, brightness: 1)))
          .frame(width: 14, height: 14)
          .shadow(color: .black.opacity(0.4), radius: 2)
          .offset(x: hue * width - 7)
      }
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0)
        .onChanged { value in
          hue = max(0, min(0.999, value.location.x / width))
          update(final: false)
        }
        .onEnded { _ in update(final: true) })
    }
    .frame(height: 12)
  }

  private func swatches(_ colors: [String]) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 6), count: 9), alignment: .leading, spacing: 6) {
      ForEach(colors, id: \.self) { color in
        Button {
          (hue, saturation, brightness) = CameraStudioColor.hsb(color)
          field = String(color.dropFirst())
          loaded = color
          commit(color)
        } label: {
          RoundedRectangle(cornerRadius: 4).fill(CameraStudioColor.color(color))
            .frame(width: 26, height: 26)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(
              color == current ? Color.white : Color.white.opacity(0.15), lineWidth: color == current ? 2 : 1))
        }
        .buttonStyle(.plain)
        .help(color)
      }
    }
  }
}
