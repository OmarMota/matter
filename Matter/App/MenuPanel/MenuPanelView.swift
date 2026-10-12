//
//  MenuPanelView.swift
//  Matter
//
//  The menu bar panel (the "Final" tab of brand/menu-panel.html): the mark
//  and what Matter keeps, the captures as rows with Capture Area first and
//  biggest, Record (a red row with the mic while recording), Studios as
//  tiles, Library as buttons, Settings and Quit at the foot. Black and
//  chalk, hard edges, icons drawn in dots.
//

import CoreText
import SwiftUI

// MARK: - Tokens

/// brand/brand.css: one chalk ink at a few opacities, hairlines, rec red.
enum MenuPanelStyle {
  static let chalk = Color(red: 0xF4 / 255, green: 0xF8 / 255, blue: 0xE9 / 255)
  static let rec = Color(red: 0xFF / 255, green: 0x45 / 255, blue: 0x3A / 255)
  static let background = Color(red: 8 / 255, green: 8 / 255, blue: 9 / 255).opacity(0.92)

  static func ink(_ opacity: Double) -> Color { chalk.opacity(opacity) }

  static let width: CGFloat = 372
  static let padding: CGFloat = 10
  static let rowHeight: CGFloat = 44
  static let subRowHeight: CGFloat = 36

  static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }

  /// The wordmark face: Archivo (bundled for the Wall as ArchivoMark) at
  /// weight 800, width 112; the system's heavy expanded face if it is missing.
  static func wordmark(size: CGFloat) -> Font {
    archivo(size: size, weight: 800, width: 112)
  }

  /// Archivo at any weight and width (brand titles are 600 at 110–125); the
  /// system's expanded face if the bundled font is missing.
  static func archivo(size: CGFloat, weight: CGFloat, width: CGFloat) -> Font {
    guard let descriptor = archivoDescriptor else {
      return .system(size: size, weight: weight >= 700 ? .heavy : .semibold).width(.expanded)
    }
    let weightAxis = NSNumber(value: 0x7767_6874)  // 'wght'
    let widthAxis = NSNumber(value: 0x7764_7468)  // 'wdth'
    let varied = CTFontDescriptorCreateCopyWithAttributes(
      descriptor,
      [kCTFontVariationAttribute: [weightAxis: weight, widthAxis: width]] as CFDictionary
    )
    return Font(CTFontCreateWithFontDescriptor(varied, size, nil))
  }

  private static let archivoDescriptor: CTFontDescriptor? = {
    let url = Bundle.main.url(forResource: "ArchivoMark", withExtension: "woff2", subdirectory: "WebUI/fonts")
      ?? Bundle.main.url(forResource: "ArchivoMark", withExtension: "woff2", subdirectory: "WebUI")
      ?? Bundle.main.url(forResource: "ArchivoMark", withExtension: "woff2")
    guard let url, let data = try? Data(contentsOf: url),
          let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor]
    else { return nil }
    return descriptors.first
  }()
}

// MARK: - Panel

struct MenuPanelView: View {
  @ObservedObject var model: MenuPanelModel

  private typealias S = MenuPanelStyle

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header

      ForEach(model.content.captures) { item in
        PanelRow(model: model, item: item, isPrimary: item.action == .captureArea)
      }
      if !model.content.moreCaptures.isEmpty {
        PanelRow(
          model: model,
          item: MenuPanelItem(action: .toggleMoreCaptures, icon: .more, title: L10n.MenuPanel.moreCaptures),
          trailing: .chevron(open: model.isMoreExpanded)
        )
        .accessibilityValue(model.isMoreExpanded ? L10n.MenuPanel.expanded : L10n.MenuPanel.collapsed)
        if model.isMoreExpanded {
          VStack(spacing: 0) {
            ForEach(model.content.moreCaptures) { item in
              PanelRow(model: model, item: item, height: S.subRowHeight)
            }
          }
          .padding(.leading, 28)
        }
      }

      recordSection

      if !model.content.studios.isEmpty {
        SectionLabel(title: L10n.MenuPanel.studiosSection)
        HStack(spacing: 6) {
          ForEach(model.content.studios) { item in
            PanelTile(model: model, item: item)
          }
        }
      }

      if !model.content.video.isEmpty || model.content.browserStudio != nil {
        SectionLabel(title: L10n.MenuPanel.videoSection)
        VStack(spacing: 6) {
          if !model.content.video.isEmpty {
            HStack(spacing: 6) {
              ForEach(model.content.video) { item in
                PanelTile(model: model, item: item)
              }
            }
          }
          if let item = model.content.browserStudio {
            PanelButton(model: model, item: item, keysOnHover: false)
          }
        }
      }

      if !model.content.library.isEmpty {
        SectionLabel(title: L10n.MenuPanel.librarySection)
        HStack(spacing: 6) {
          ForEach(model.content.library) { item in
            PanelButton(model: model, item: item, keysOnHover: true)
          }
        }
      }

      if !model.content.extras.isEmpty {
        VStack(spacing: 0) {
          ForEach(model.content.extras) { item in
            PanelRow(model: model, item: item, height: S.subRowHeight)
          }
        }
        .padding(.top, 10)
      }

      hint
      foot
    }
    .padding(S.padding)
    .frame(width: S.width)
    .background(S.background)
    .overlay(Rectangle().strokeBorder(S.ink(0.12), lineWidth: 1))
    .foregroundStyle(S.chalk)
    .environment(\.colorScheme, .dark)
  }

  // MARK: Header

  @State private var isHeaderHovered = false

  private var header: some View {
    Button { model.perform(.openBase) } label: {
      HStack(spacing: 10) {
        MatterMarkShape()
          .fill(S.chalk)
          .frame(width: 30, height: 15)
        Text(verbatim: "MATTER")
          .font(S.wordmark(size: 15))
          .tracking(0.3)
          .foregroundStyle(S.chalk)
        Spacer(minLength: 8)
        if let storage = model.storageSummary {
          Text(storage)
            .font(S.mono(11))
            .textCase(.uppercase)
            .foregroundStyle(isHeaderHovered ? S.chalk : S.ink(0.5))
            .lineLimit(1)
        }
      }
      .padding(EdgeInsets(top: 4, leading: 4, bottom: 10, trailing: 4))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHeaderHovered = $0 }
    .help(L10n.MenuPanel.openMatter)
    .accessibilityLabel(L10n.MenuPanel.openMatter)
  }

  // MARK: Record

  @ViewBuilder
  private var recordSection: some View {
    let recording = model.live.recording
    if recording.isActive || model.content.recordScreen != nil || model.content.recordApplication != nil || model.content.recordMeeting != nil {
      SectionLabel(title: L10n.MenuPanel.recordSection)
      if recording.isActive {
        RecordingRow(model: model, recording: recording)
        MicRow(
          levels: model.micHistory,
          decibels: recording.isPaused ? nil : model.live.microphoneDecibels,
          isMicOn: model.live.microphoneDecibels != nil
        )
        .padding(.top, 4)
      } else {
        if let item = model.content.recordScreen {
          PanelRow(model: model, item: item)
        }
        if let item = model.content.recordApplication {
          PanelRow(model: model, item: item)
        }
        if let item = model.content.recordMeeting {
          PanelRow(model: model, item: item)
        }
      }
    }
  }

  // MARK: Hint

  /// What the hovered item does, in a sentence; two lines kept free so the
  /// panel doesn't jump while the pointer moves.
  private var hint: some View {
    let detail = model.highlightedDetail
    return Text(detail ?? L10n.MenuPanelHelp.hoverHint)
      .font(.system(size: 11.5))
      .foregroundStyle(S.ink(detail == nil ? 0.3 : 0.7))
      .lineLimit(2, reservesSpace: true)
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .padding(EdgeInsets(top: 12, leading: 4, bottom: 0, trailing: 4))
      .accessibilityHidden(true)
  }

  // MARK: Foot

  private var foot: some View {
    VStack(spacing: 0) {
      Rectangle().fill(S.ink(0.08)).frame(height: 1)
      HStack(spacing: 6) {
        PanelButton(model: model, item: model.content.settings, keysOnHover: false)
        PanelButton(model: model, item: model.content.quit, keysOnHover: false)
      }
      .padding(.top, 10)
    }
    .padding(.top, 10)
  }
}

// MARK: - Pieces

private struct SectionLabel: View {
  let title: String

  var body: some View {
    Text(title.uppercased())
      .font(MenuPanelStyle.mono(10))
      .tracking(1)
      .foregroundStyle(MenuPanelStyle.ink(0.4))
      .padding(EdgeInsets(top: 12, leading: 4, bottom: 6, trailing: 4))
      .accessibilityAddTraits(.isHeader)
  }
}

/// Pressed rows, tiles and buttons give a little, like the design's :active.
private struct PanelPressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
  }
}

private extension View {
  /// Hover and keyboard share one highlight: the row under the pointer is
  /// the row Return activates.
  func panelHover(_ model: MenuPanelModel, _ action: MenuPanelAction) -> some View {
    onHover { hovering in
      if hovering {
        model.highlighted = action
      } else if model.highlighted == action {
        model.highlighted = nil
      }
    }
  }
}

/// A 44 pt list row: dot icon, label, keycaps (or a chevron) at the end.
private struct PanelRow: View {
  enum Trailing: Equatable {
    case keys
    case chevron(open: Bool)
  }

  @ObservedObject var model: MenuPanelModel
  let item: MenuPanelItem
  var height: CGFloat = MenuPanelStyle.rowHeight
  var isPrimary = false
  var trailing: Trailing = .keys

  private typealias S = MenuPanelStyle

  var body: some View {
    let highlighted = model.highlighted == item.action && item.isEnabled
    Button { model.perform(item.action) } label: {
      HStack(spacing: 12) {
        DotIcon(name: item.icon, size: 18, lit: highlighted)
          .foregroundStyle(isPrimary ? Color.black : S.chalk)
        Text(item.title)
          .font(.system(size: 13, weight: isPrimary ? .semibold : .medium))
          .foregroundStyle(isPrimary ? Color.black : S.ink(0.8))
          .lineLimit(1)
        Spacer(minLength: 8)
        switch trailing {
        case .keys:
          if !item.keys.isEmpty {
            KeyCaps(combo: item.keys, size: 11, color: isPrimary ? Color.black.opacity(0.5) : S.ink(0.4))
          }
        case .chevron(let open):
          Text(verbatim: "›")
            .font(.system(size: 16))
            .foregroundStyle(S.ink(0.4))
            .rotationEffect(.degrees(open ? 90 : 0))
        }
      }
      .padding(.horizontal, 10)
      .frame(height: height)
      .background(isPrimary ? S.chalk : (highlighted ? S.ink(0.08) : Color.clear))
      .overlay(Rectangle().strokeBorder(highlighted ? S.ink(0.08) : Color.clear, lineWidth: 1))
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelPressStyle())
    .disabled(!item.isEnabled)
    .opacity(item.isEnabled ? 1 : 0.35)
    .panelHover(model, item.action)
    .accessibilityLabel(item.title)
    .accessibilityHint(item.detail ?? "")
  }
}

/// A Studios tile: icon at the top, label at the bottom, 70 pt tall.
private struct PanelTile: View {
  @ObservedObject var model: MenuPanelModel
  let item: MenuPanelItem

  private typealias S = MenuPanelStyle

  var body: some View {
    let highlighted = model.highlighted == item.action
    Button { model.perform(item.action) } label: {
      VStack(alignment: .leading, spacing: 0) {
        DotIcon(name: item.icon, size: 20, lit: highlighted)
          .foregroundStyle(S.chalk)
        Spacer(minLength: 6)
        Text(item.title)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(S.ink(0.8))
          .lineLimit(1)
      }
      .padding(10)
      .frame(maxWidth: .infinity, minHeight: 70, maxHeight: 70, alignment: .topLeading)
      .background(highlighted ? S.ink(0.1) : S.ink(0.045))
      .overlay(Rectangle().strokeBorder(S.ink(0.08), lineWidth: 1))
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelPressStyle())
    .panelHover(model, item.action)
    .accessibilityLabel(item.title)
    .accessibilityHint(item.detail ?? "")
  }
}

/// A 38 pt button. In Library the shortcut shows on hover in place of the
/// label; in the foot it is always at the end.
private struct PanelButton: View {
  @ObservedObject var model: MenuPanelModel
  let item: MenuPanelItem
  let keysOnHover: Bool

  private typealias S = MenuPanelStyle

  var body: some View {
    let highlighted = model.highlighted == item.action
    let showsKeysInstead = keysOnHover && highlighted && !item.keys.isEmpty
    Button { model.perform(item.action) } label: {
      HStack(spacing: 8) {
        DotIcon(name: item.icon, size: 14, lit: highlighted)
          .foregroundStyle(S.chalk)
        if showsKeysInstead {
          KeyCaps(combo: item.keys, size: 9.5, color: S.ink(0.5))
        } else {
          Text(item.title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(S.ink(0.8))
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        if !keysOnHover, !item.keys.isEmpty {
          KeyCaps(combo: item.keys, size: 9.5, color: S.ink(0.5))
        }
      }
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
      .background(highlighted ? S.ink(0.1) : S.ink(0.045))
      .overlay(Rectangle().strokeBorder(S.ink(0.08), lineWidth: 1))
      .clipped()
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelPressStyle())
    .panelHover(model, item.action)
    .accessibilityLabel(item.title)
    .accessibilityHint(item.detail ?? "")
  }
}

// MARK: - Recording

/// Record Screen while recording: a red row with a pulsing dot, the state,
/// the time, and Pause/Resume and Stop at the end (Stop only for audio).
private struct RecordingRow: View {
  @ObservedObject var model: MenuPanelModel
  let recording: MenuPanelRecording

  private typealias S = MenuPanelStyle

  var body: some View {
    HStack(spacing: 12) {
      PulsingDot(isPaused: recording.isPaused)
        .padding(.horizontal, 5)
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .lineLimit(1)
      Text(elapsed)
        .font(S.mono(12))
        .foregroundStyle(Color.white.opacity(0.85))
        .padding(.leading, 4)
      Spacer(minLength: 8)
      HStack(spacing: 4) {
        if case .screen(let paused, _) = recording {
          squareButton(
            action: .pauseResumeRecording,
            glyph: paused ? .play : .pause,
            label: paused ? L10n.MenuPanel.resume : L10n.MenuPanel.pause,
            isStop: false
          )
        }
        squareButton(action: .stopRecording, glyph: .stop, label: L10n.MenuPanel.stop, isStop: true)
      }
    }
    .padding(.horizontal, 10)
    .frame(height: S.rowHeight)
    .background(S.rec)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(title) \(elapsed)")
  }

  private var title: String {
    switch recording {
    case .screen(let paused, _): return paused ? L10n.MenuPanel.paused : L10n.MenuPanel.recording
    case .audio(let title, _): return title
    case .none: return ""
    }
  }

  private var elapsed: String {
    switch recording {
    case .screen(_, let elapsed), .audio(_, let elapsed): return elapsed
    case .none: return ""
    }
  }

  private func squareButton(action: MenuPanelAction, glyph: Glyph, label: String, isStop: Bool) -> some View {
    let highlighted = model.highlighted == action
    let fill: Color = isStop
      ? Color.white.opacity(highlighted ? 0.85 : 1)
      : Color.white.opacity(highlighted ? 0.3 : 0.18)
    return Button { model.perform(action) } label: {
      glyph.shape
        .fill(isStop ? S.rec : Color.white)
        .frame(width: 12, height: 12)
        .frame(width: 30, height: 30)
        .background(fill)
        .contentShape(Rectangle())
    }
    .buttonStyle(PanelPressStyle())
    .panelHover(model, action)
    .help(label)
    .accessibilityLabel(label)
  }

  enum Glyph {
    case pause, play, stop

    /// The design's 12 × 12 glyphs.
    var shape: Path {
      var path = Path()
      switch self {
      case .pause:
        path.addRect(CGRect(x: 2, y: 1, width: 3, height: 10))
        path.addRect(CGRect(x: 7, y: 1, width: 3, height: 10))
      case .play:
        path.move(to: CGPoint(x: 2, y: 1))
        path.addLine(to: CGPoint(x: 11, y: 6))
        path.addLine(to: CGPoint(x: 2, y: 11))
        path.closeSubpath()
      case .stop:
        path.addRect(CGRect(x: 1.5, y: 1.5, width: 9, height: 9))
      }
      return path
    }
  }
}

private struct PulsingDot: View {
  let isPaused: Bool
  @State private var isDimmed = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Circle()
      .fill(Color.white)
      .frame(width: 8, height: 8)
      .opacity(isPaused ? 0.5 : (isDimmed ? 0.25 : 1))
      .onAppear { startPulse() }
      .onChange(of: isPaused) { _, _ in startPulse() }
  }

  private func startPulse() {
    isDimmed = false
    guard !isPaused, !reduceMotion else { return }
    withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
      isDimmed = true
    }
  }
}

/// The microphone while recording: a scrolling waveform (newest bars
/// brightest) and the level in dB; flat and "—" while paused or when the
/// mic isn't being recorded.
private struct MicRow: View {
  let levels: [Float]
  let decibels: Float?
  let isMicOn: Bool

  private typealias S = MenuPanelStyle

  var body: some View {
    HStack(spacing: 10) {
      Text(isMicOn ? L10n.MenuPanel.mic : L10n.MenuPanel.micOff)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(S.ink(0.6))
        .lineLimit(1)
      Canvas { context, size in
        let bars = max(1, Int(size.width / 3))
        let recent = Array(levels.suffix(bars))
        let offset = bars - recent.count
        for (index, level) in recent.enumerated() {
          let i = index + offset
          let height = max(1, CGFloat(level) * size.height)
          let rect = CGRect(x: CGFloat(i) * 3, y: (size.height - height) / 2, width: 2, height: height)
          let color = i > bars - 4 ? S.chalk : S.ink(0.25 + 0.55 * Double(i) / Double(bars))
          context.fill(Path(rect), with: .color(color))
        }
      }
      .frame(height: 26)
      .frame(maxWidth: .infinity)
      .accessibilityHidden(true)
      Text(decibelText)
        .font(S.mono(11))
        .foregroundStyle(S.ink(0.5))
        .frame(width: 44, alignment: .trailing)
    }
    .padding(.horizontal, 10)
    .frame(height: 40)
    .background(S.ink(0.03))
    .overlay(Rectangle().strokeBorder(S.ink(0.08), lineWidth: 1))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(isMicOn ? "\(L10n.MenuPanel.mic) \(decibelText)" : L10n.MenuPanel.micOff)
  }

  private var decibelText: String {
    guard isMicOn, let decibels else { return "—" }
    let rounded = Int(max(-99, decibels).rounded())
    return "\(rounded) dB".replacingOccurrences(of: "-", with: "\u{2212}")
  }
}

// MARK: - Mark

/// The Matter mark (MatterMark's geometry, flipped into SwiftUI's
/// top-left coordinates), with the joint opened up as in the status item.
struct MatterMarkShape: Shape {
  func path(in rect: CGRect) -> Path {
    var flip = CGAffineTransform(translationX: 0, y: rect.minY + rect.maxY).scaledBy(x: 1, y: -1)
    let markPath = MatterMark.path(in: rect, pixelHeight: rect.height * 2, jointScale: 1.7)
    guard let flipped = markPath.copy(using: &flip) else { return Path(markPath) }
    return Path(flipped)
  }
}
