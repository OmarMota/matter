//
//  MenuPanelView.swift
//  Matter
//
//  The menu bar panel, in the dot language of the Matter widget: the mark
//  and what Matter keeps, Capture Area as the one big row (the other
//  captures under More captures), Record (one block with the beating record
//  disc and the mic in dots while recording), Studios and Video as tiles,
//  Library as buttons, Settings and Quit at the foot. The widget's grey,
//  soft corners, 5×5 dot icons, keys as shadcn's Kbd.
//

import CoreText
import SwiftUI

// MARK: - Tokens

/// One chalk ink at a few opacities on the widget's grey, rec red.
enum MenuPanelStyle {
  static let chalk = Color(red: 0xF4 / 255, green: 0xF8 / 255, blue: 0xE9 / 255)
  static let rec = Color(red: 0xFF / 255, green: 0x45 / 255, blue: 0x3A / 255)
  static let background = Color(red: 34 / 255, green: 34 / 255, blue: 36 / 255).opacity(0.96)
  static let corner: CGFloat = 16

  static func ink(_ opacity: Double) -> Color { chalk.opacity(opacity) }

  static let width: CGFloat = 372
  static let padding: CGFloat = 10
  static let rowHeight: CGFloat = 40
  static let subRowHeight: CGFloat = 34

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
            PanelButton(model: model, item: item, keysOnHover: false, centered: true)
          }
        }
      }

      if !model.content.library.isEmpty {
        SectionLabel(title: L10n.MenuPanel.librarySection)
        HStack(spacing: 6) {
          ForEach(model.content.library) { item in
            PanelButton(model: model, item: item, keysOnHover: true, centered: true)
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
    .background(RoundedRectangle(cornerRadius: S.corner, style: .continuous).fill(S.background))
    .overlay(RoundedRectangle(cornerRadius: S.corner, style: .continuous).strokeBorder(S.ink(0.10), lineWidth: 1))
    .clipShape(RoundedRectangle(cornerRadius: S.corner, style: .continuous))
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
          .frame(width: 36, height: 18)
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
      .padding(EdgeInsets(top: 4, leading: 6, bottom: 10, trailing: 6))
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
        RecordingBlock(model: model, recording: recording)
      } else {
        if let item = model.content.recordScreen {
          PanelRow(model: model, item: item, recordDisc: true)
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
      .padding(EdgeInsets(top: 12, leading: 6, bottom: 0, trailing: 6))
      .animation(.easeOut(duration: 0.16), value: detail)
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
      .foregroundStyle(MenuPanelStyle.ink(0.35))
      .padding(EdgeInsets(top: 14, leading: 8, bottom: 6, trailing: 8))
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

/// Keys in the panel: shadcn's Kbd, muted chips.
private struct PanelKeys: View {
  let combo: KeyCombo
  var body: some View {
    KeyCaps(combo: combo, size: 11.5, color: MenuPanelStyle.ink(0.62))
  }
}

/// A list row: dot icon, label, keys (or a chevron) at the end. Capture Area,
/// the primary row, is taller and set on a light fill.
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
  /// Record Screen: the record disc that becomes the recording block's.
  var recordDisc = false

  private typealias S = MenuPanelStyle

  var body: some View {
    let highlighted = model.highlighted == item.action && item.isEnabled
    Button { model.perform(item.action) } label: {
      HStack(spacing: 12) {
        if recordDisc {
          DotMatrixView(engine: model.recordEngine, motion: .disc, ink: .rec, size: 20)
        } else {
          PanelGlyphView(glyph: PanelGlyph.of(item), size: isPrimary ? 22 : 20, lit: highlighted)
        }
        Text(item.title)
          .font(.system(size: isPrimary ? 14.5 : 13.5, weight: isPrimary ? .semibold : .medium))
          .foregroundStyle(S.ink(isPrimary ? 1 : 0.9))
          .lineLimit(1)
        Spacer(minLength: 8)
        switch trailing {
        case .keys:
          if !item.keys.isEmpty { PanelKeys(combo: item.keys) }
        case .chevron(let open):
          Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(S.ink(0.45))
            .rotationEffect(.degrees(open ? 90 : 0))
            .animation(.easeOut(duration: 0.2), value: open)
        }
      }
      .padding(.horizontal, 8)
      .frame(height: isPrimary ? 48 : height)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(isPrimary ? S.ink(highlighted ? 0.11 : 0.06) : (highlighted ? S.ink(0.07) : Color.clear))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelPressStyle())
    .disabled(!item.isEnabled)
    .opacity(item.isEnabled ? 1 : 0.35)
    .padding(.bottom, isPrimary ? 2 : 0)
    .panelHover(model, item.action)
    .accessibilityLabel(item.title)
    .accessibilityHint(item.detail ?? "")
  }
}

/// A Studios or Video tile: the icon over the label, centred, 78 pt tall.
private struct PanelTile: View {
  @ObservedObject var model: MenuPanelModel
  let item: MenuPanelItem

  private typealias S = MenuPanelStyle

  var body: some View {
    let highlighted = model.highlighted == item.action
    Button { model.perform(item.action) } label: {
      VStack(spacing: 9) {
        PanelGlyphView(glyph: PanelGlyph.of(item), size: 24, lit: highlighted)
        Text(item.title)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(S.ink(0.9))
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(S.ink(highlighted ? 0.10 : 0.05)))
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelPressStyle())
    .panelHover(model, item.action)
    .accessibilityLabel(item.title)
    .accessibilityHint(item.detail ?? "")
  }
}

/// A 38 pt button. In Library the name fades out and the keys fade in, in
/// the same spot; in the foot the keys are always at the end.
private struct PanelButton: View {
  @ObservedObject var model: MenuPanelModel
  let item: MenuPanelItem
  let keysOnHover: Bool
  var centered = false

  private typealias S = MenuPanelStyle
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let highlighted = model.highlighted == item.action
    let swapped = keysOnHover && highlighted && !item.keys.isEmpty
    Button { model.perform(item.action) } label: {
      HStack(spacing: 8) {
        if centered { Spacer(minLength: 0) }
        PanelGlyphView(glyph: PanelGlyph.of(item), size: 16, lit: highlighted)
        if keysOnHover {
          ZStack {
            Text(item.title)
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(S.ink(0.9))
              .lineLimit(1)
              .opacity(swapped ? 0 : 1)
              .offset(y: swapped ? -2 : 0)
            if !item.keys.isEmpty {
              PanelKeys(combo: item.keys)
                .opacity(swapped ? 1 : 0)
                .offset(y: swapped ? 0 : 2)
                .accessibilityHidden(true)
            }
          }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: swapped)
        } else {
          Text(item.title)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(S.ink(0.9))
            .lineLimit(1)
          if !centered {
            Spacer(minLength: 0)
            if !item.keys.isEmpty { PanelKeys(combo: item.keys) }
          }
        }
        if centered { Spacer(minLength: 0) }
      }
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(S.ink(highlighted ? 0.10 : 0.05)))
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelPressStyle())
    .panelHover(model, item.action)
    .accessibilityLabel(item.title)
    .accessibilityHint(item.detail ?? "")
  }
}

// MARK: - Recording

/// While recording, the Record rows become one block: the record disc (the
/// same dot matrix as Record Screen's, now beating with the mic), the state,
/// the time, Pause/Resume and Stop; under it the mic as a strip of dots.
private struct RecordingBlock: View {
  @ObservedObject var model: MenuPanelModel
  let recording: MenuPanelRecording

  private typealias S = MenuPanelStyle

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 12) {
        DotMatrixView(
          engine: model.recordEngine,
          motion: recording.isPaused ? .paused : .heart,
          ink: recording.isPaused ? .quiet : .rec,
          size: 22
        )
        Text(title)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(S.ink(1))
          .lineLimit(1)
        Text(elapsed)
          .font(.system(size: 14, weight: .semibold, design: .monospaced))
          .foregroundStyle(S.ink(0.5))
          .contentTransition(.numericText())
        Spacer(minLength: 8)
        if case .screen(let paused, _) = recording {
          pill(.pauseResumeRecording, paused ? L10n.MenuPanel.resume : L10n.MenuPanel.pause, isStop: false)
        }
        pill(.stopRecording, "Stop", isStop: true)
          .help(L10n.MenuPanel.stop)
      }
      .padding(.leading, 8)
      .padding(.trailing, 6)
      .frame(height: 40)

      DotMicStrip(
        levels: model.micHistory,
        decibels: recording.isPaused ? nil : model.live.microphoneDecibels,
        isMicOn: model.live.microphoneDecibels != nil
      )
      .padding(.horizontal, 8)
      .padding(.bottom, 4)
    }
    .padding(6)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(S.rec.opacity(recording.isPaused ? 0.06 : 0.11)))
    .animation(.easeOut(duration: 0.3), value: recording.isPaused)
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

  private func pill(_ action: MenuPanelAction, _ label: String, isStop: Bool) -> some View {
    let highlighted = model.highlighted == action
    return Button { model.perform(action) } label: {
      Text(label)
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(isStop ? Color.white : S.ink(1))
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Capsule().fill(isStop ? S.rec.opacity(highlighted ? 0.85 : 1) : S.ink(highlighted ? 0.16 : 0.10)))
        .contentShape(Capsule())
    }
    .buttonStyle(PanelPressStyle())
    .panelHover(model, action)
    .accessibilityLabel(isStop ? L10n.MenuPanel.stop : label)
  }
}

/// The microphone while recording, in dots: one column per moment, lit
/// outward from the middle as loud as it was, newest on the right; dim
/// while paused or when the mic isn't recorded. The level in dB at the end.
private struct DotMicStrip: View {
  let levels: [Float]
  let decibels: Float?
  let isMicOn: Bool

  private typealias S = MenuPanelStyle

  var body: some View {
    HStack(spacing: 10) {
      Canvas { context, size in
        let pitch: CGFloat = 6
        let columns = max(1, Int(size.width / pitch))
        let recent = Array(levels.suffix(columns))
        let offset = columns - recent.count
        let rowPitch = size.height / 5
        let radius = min(pitch, rowPitch) * 0.32
        for i in 0..<columns {
          let level = i >= offset ? CGFloat(recent[i - offset]) : 0
          let lit = Int((level * 2.5).rounded())
          for r in 0..<5 {
            let distance = abs(r - 2)
            let on = isMicOn && level > 0.04 && distance <= lit
            let color = on ? S.chalk.opacity(0.95 - Double(distance) * 0.18) : S.ink(0.10)
            let rect = CGRect(
              x: (CGFloat(i) + 0.5) * pitch - radius, y: (CGFloat(r) + 0.5) * rowPitch - radius,
              width: radius * 2, height: radius * 2
            )
            context.fill(Path(ellipseIn: rect), with: .color(color))
          }
        }
      }
      .frame(height: 22)
      .frame(maxWidth: .infinity)
      .accessibilityHidden(true)
      Text(decibelText)
        .font(S.mono(11))
        .foregroundStyle(S.ink(0.5))
        .frame(width: 48, alignment: .trailing)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(isMicOn ? "\(L10n.MenuPanel.mic) \(decibelText)" : L10n.MenuPanel.micOff)
  }

  private var decibelText: String {
    guard isMicOn, let decibels else { return isMicOn ? "—" : L10n.MenuPanel.micOff }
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
    // The open small cut, tooth included, joint a touch wider so it reads.
    let markPath = MatterMark.path(in: rect, pixelHeight: rect.height, jointScale: 1.2)
    guard let flipped = markPath.copy(using: &flip) else { return Path(markPath) }
    return Path(flipped)
  }
}
