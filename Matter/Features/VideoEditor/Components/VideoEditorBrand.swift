//
//  VideoEditorBrand.swift
//  Matter
//
//  The editor's brand pieces (brand/editor.html, brand/brand.css): black and chalk,
//  one ink at a few opacities, hairlines, hard edges. Orange marks what is
//  selected (pieces, spaces, zoom and speed blocks, sounds); chalk marks the
//  playhead and the crop; green only says a switch is on (solo). Numbers and
//  technical labels are mono.
//

import SwiftUI

// MARK: - Tokens

enum EditorBrand {
  static let black = Color.black
  /// The timeline's panel, a step above black.
  static let panel = Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0C / 255)
  /// A piece's body on the timeline.
  static let piece = Color(red: 0x16 / 255, green: 0x16 / 255, blue: 0x18 / 255)
  static let pieceSelected = Color(red: 0x1B / 255, green: 0x1B / 255, blue: 0x1D / 255)
  static let chalk = MenuPanelStyle.chalk

  static func ink(_ opacity: Double) -> Color { chalk.opacity(opacity) }

  /// What is selected on the timeline: #FF5A1F.
  static let selection = Color(red: 1, green: 0x5A / 255, blue: 0x1F / 255)
  /// Text and marks on an orange fill.
  static let onSelection = Color(red: 0x12 / 255, green: 0x04 / 255, blue: 0)
  /// A switch that is on (a soloed track): #6DFF6A.
  static let on = Color(red: 0x6D / 255, green: 1, blue: 0x6A / 255)

  static let ink80 = ink(0.8)
  static let ink60 = ink(0.6)
  static let ink50 = ink(0.5)
  static let ink40 = ink(0.4)
  static let hairline = ink(0.1)
  static let control = ink(0.15)

  /// Geist Mono's stand-in: every number and technical label.
  static func mono(_ size: CGFloat) -> Font {
    .system(size: size, design: .monospaced)
  }

  /// UI text (Instrument Sans in the brand, the system face here as in the menu panel).
  static func sans(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
    .system(size: size, weight: weight)
  }

  /// Titles: Archivo wide, weight 600.
  static func display(_ size: CGFloat) -> Font {
    MenuPanelStyle.archivo(size: size, weight: 600, width: 115)
  }

  /// `mm:ss`, or `h:mm:ss` past an hour.
  static func clock(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds).rounded(.down))
    if total >= 3600 {
      return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
    return String(format: "%02d:%02d", total / 60, total % 60)
  }

  /// `mm:ss.t` — a tenth of a second is about the precision a pointer can hit.
  static func clockTenths(_ seconds: TimeInterval) -> String {
    let tenths = Int((max(0, seconds) * 10).rounded(.down))
    return "\(clock(TimeInterval(tenths / 10))).\(tenths % 10)"
  }
}

// MARK: - Icon Button

/// Square 40 pt control with a control-weight hairline: the controls row's buttons.
struct EditorIconButtonStyle: ButtonStyle {
  var size: CGFloat = 40
  var isOn = false

  func makeBody(configuration: Configuration) -> some View {
    EditorIconButtonBody(configuration: configuration, size: size, isOn: isOn)
  }
}

private struct EditorIconButtonBody: View {
  let configuration: ButtonStyle.Configuration
  let size: CGFloat
  let isOn: Bool
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  var body: some View {
    configuration.label
      .foregroundStyle(isOn || (isHovered && isEnabled) ? EditorBrand.chalk : EditorBrand.ink80)
      .frame(width: size, height: size)
      .background(
        isOn
          ? EditorBrand.ink(0.14)
          : (isHovered && isEnabled ? EditorBrand.ink(0.08) : Color.clear)
      )
      .overlay(Rectangle().strokeBorder(EditorBrand.control, lineWidth: 1))
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.3)
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
  }
}

/// The big chalk play/pause: a solid chalk square with a black glyph.
struct EditorPlayButtonStyle: ButtonStyle {
  var size: CGFloat = 52

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Color.black)
      .frame(width: size, height: size)
      .background(configuration.isPressed ? EditorBrand.chalk.opacity(0.85) : EditorBrand.chalk)
      .contentShape(Rectangle())
  }
}

/// The Save slab: chalk, black text, a keycap for its shortcut.
struct EditorSlabButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    EditorSlabBody(configuration: configuration)
  }
}

private struct EditorSlabBody: View {
  let configuration: ButtonStyle.Configuration
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  var body: some View {
    configuration.label
      .font(EditorBrand.sans(13))
      .foregroundStyle(Color.black)
      .padding(.horizontal, 14)
      .frame(height: 32)
      .background(isHovered && isEnabled ? Color.white : EditorBrand.chalk)
      .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
  }
}

// MARK: - Segmented

/// A row of options in one hairline box; the chosen one is chalk with black text.
/// An unavailable option stays readable (ink 40) and keeps its tooltip, which should
/// say why; it just doesn't take a click.
struct EditorSegmented<Option: Hashable>: View {
  struct Item: Identifiable {
    let option: Option
    let title: String
    var icon: String? = nil
    var keycap: String? = nil
    var isEnabled = true
    var help: String? = nil

    var id: Option { option }
  }

  let items: [Item]
  let selection: Option?
  var height: CGFloat = 32
  let onSelect: (Option) -> Void

  var body: some View {
    HStack(spacing: 0) {
      ForEach(items) { item in
        EditorSegmentButton(
          item: item,
          isOn: item.option == selection,
          height: height
        ) { onSelect(item.option) }
      }
    }
    .overlay(Rectangle().strokeBorder(EditorBrand.control, lineWidth: 1))
    .fixedSize()
  }
}

private struct EditorSegmentButton<Option: Hashable>: View {
  let item: EditorSegmented<Option>.Item
  let isOn: Bool
  let height: CGFloat
  let action: () -> Void
  @State private var isHovered = false

  /// Plain text for available options; unavailable ones read clearly but quieter, and
  /// never brighten on hover.
  private var labelColor: Color {
    if isOn { return Color.black }
    guard item.isEnabled else { return EditorBrand.ink40 }
    return isHovered ? EditorBrand.chalk : EditorBrand.ink60
  }

  var body: some View {
    // Not `.disabled`: a disabled view shows no tooltip, and the tooltip is how an
    // unavailable option explains itself. The click is simply ignored instead.
    Button {
      guard item.isEnabled else { return }
      action()
    } label: {
      HStack(spacing: 8) {
        if let icon = item.icon {
          Image(systemName: icon)
            .font(.system(size: 12, weight: .semibold))
        }
        Text(item.title)
          .font(EditorBrand.sans(12.5))
          .lineLimit(1)
        if let keycap = item.keycap {
          KeyCaps(
            combo: KeyCombo([keycap]),
            size: 9.5,
            color: isOn ? Color.black : (item.isEnabled ? EditorBrand.ink60 : EditorBrand.ink40)
          )
        }
      }
      .foregroundStyle(labelColor)
      .padding(.horizontal, 12)
      .frame(height: height)
      .background(isOn ? EditorBrand.chalk : Color.clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(item.help ?? "")
    .accessibilityHint(item.help ?? "")
  }
}

// MARK: - Labels

/// Small spaced mono caption above an option group (FORMAT, SIZE, …).
struct EditorCaption: View {
  let text: String

  var body: some View {
    Text(text.uppercased())
      .font(EditorBrand.mono(10))
      .tracking(0.8)
      .foregroundStyle(EditorBrand.ink40)
      .lineLimit(1)
  }
}

// MARK: - Keys

/// A shortcut drawn like shadcn/ui's Kbd: each key 20 pt tall, at least as
/// wide, 4 pt radius, a muted fill and muted text; the keys of a combination
/// sit 4 pt apart (KbdGroup).
struct EditorKbd: View {
  let keys: [String]

  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
        Text(key)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(EditorBrand.ink60)
          .padding(.horizontal, 4)
          .frame(minWidth: 20)
          .frame(height: 20)
          .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(EditorBrand.ink(0.1)))
      }
    }
    .fixedSize()
    .accessibilityHidden(true)
  }
}
