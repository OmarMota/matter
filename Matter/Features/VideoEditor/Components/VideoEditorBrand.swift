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
  /// Inside a panel the button needs no box of its own.
  var isBordered = true

  func makeBody(configuration: Configuration) -> some View {
    EditorIconButtonBody(configuration: configuration, size: size, isOn: isOn, isBordered: isBordered)
  }
}

private struct EditorIconButtonBody: View {
  let configuration: ButtonStyle.Configuration
  let size: CGFloat
  let isOn: Bool
  let isBordered: Bool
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
      .overlay(Rectangle().strokeBorder(isBordered ? EditorBrand.control : .clear, lineWidth: 1))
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

// MARK: - Room, panels, crop marks

/// The editor's room: black, lifted a touch at the top (studio-timeline mockup).
struct EditorRoomBackground: View {
  var body: some View {
    RadialGradient(
      colors: [Color(red: 0x10 / 255, green: 0x10 / 255, blue: 0x10 / 255), .black],
      center: .top,
      startRadius: 0,
      endRadius: 900
    )
    .background(Color.black)
  }
}

extension View {
  /// A rectangular frosted panel: a faint chalk fill and a hairline edge.
  func editorPanel(fill: Double = 0.05) -> some View {
    background(EditorBrand.ink(fill))
      .overlay(Rectangle().strokeBorder(EditorBrand.hairline, lineWidth: 1))
  }
}

/// Camera crop marks: an L of hairline in each corner, around the picture.
struct EditorCropMarks: View {
  var length: CGFloat = 22
  var inset: CGFloat = 4

  var body: some View {
    GeometryReader { geometry in
      let w = geometry.size.width, h = geometry.size.height
      Path { path in
        let a = inset, l = length
        path.move(to: CGPoint(x: a, y: a + l)); path.addLine(to: CGPoint(x: a, y: a)); path.addLine(to: CGPoint(x: a + l, y: a))
        path.move(to: CGPoint(x: w - a - l, y: a)); path.addLine(to: CGPoint(x: w - a, y: a)); path.addLine(to: CGPoint(x: w - a, y: a + l))
        path.move(to: CGPoint(x: a, y: h - a - l)); path.addLine(to: CGPoint(x: a, y: h - a)); path.addLine(to: CGPoint(x: a + l, y: h - a))
        path.move(to: CGPoint(x: w - a - l, y: h - a)); path.addLine(to: CGPoint(x: w - a, y: h - a)); path.addLine(to: CGPoint(x: w - a, y: h - a - l))
      }
      .stroke(EditorBrand.ink50, lineWidth: 1)
    }
    .allowsHitTesting(false)
  }
}

/// Mono uppercase label button: the panels' text actions (PLAY, REC, DELETE…).
/// `isOn` lifts it, `isSolid` makes it chalk with black text.
struct EditorMonoButtonStyle: ButtonStyle {
  var isOn = false
  var isSolid = false
  var accent: Color? = nil
  var height: CGFloat = 32
  /// Stretch to the width it is given (a cell of a grid).
  var fillsWidth = false

  func makeBody(configuration: Configuration) -> some View {
    EditorMonoButtonBody(
      configuration: configuration, isOn: isOn, isSolid: isSolid, accent: accent, height: height, fillsWidth: fillsWidth
    )
  }
}

private struct EditorMonoButtonBody: View {
  let configuration: ButtonStyle.Configuration
  let isOn: Bool
  let isSolid: Bool
  let accent: Color?
  let height: CGFloat
  let fillsWidth: Bool
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  private var foreground: Color {
    if isSolid { return .black }
    if let accent, isOn { return accent }
    return isOn || (isHovered && isEnabled) ? EditorBrand.chalk : EditorBrand.ink80
  }

  private var fill: Color {
    if isSolid { return isHovered && isEnabled ? EditorBrand.ink80 : EditorBrand.chalk }
    if let accent, isOn { return accent.opacity(0.18) }
    if isOn { return EditorBrand.ink(0.12) }
    return isHovered && isEnabled ? EditorBrand.ink(0.1) : .clear
  }

  var body: some View {
    configuration.label
      .font(EditorBrand.mono(11).weight(.medium))
      .tracking(1.1)
      .textCase(.uppercase)
      .lineLimit(1)
      .foregroundStyle(foreground)
      .padding(.horizontal, fillsWidth ? 4 : 12)
      .frame(maxWidth: fillsWidth ? .infinity : nil)
      .frame(height: height)
      .background(fill)
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.3)
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
  }
}

/// A mono key/value list, values right-aligned (the side panel's facts).
struct EditorFacts: View {
  let rows: [(String, String)]

  var body: some View {
    VStack(spacing: 6) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack {
          Text(row.0.uppercased())
            .tracking(0.8)
            .foregroundStyle(EditorBrand.ink40)
          Spacer(minLength: 10)
          Text(row.1)
            .foregroundStyle(EditorBrand.ink80)
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .font(EditorBrand.mono(11))
      }
    }
  }
}

// MARK: - Slider

/// The editor's slider, called like the native one:
/// `EditorSlider("Padding", value:in:format:) { editing in }`.
/// With a label it is the brand bar (`MatterSlider`'s look): hard edges, the
/// label and the value inside, a chalk fill that ends in a line handle, dots
/// on the empty part. Without one it is a hairline with a square handle, for
/// tight spots like the timeline's zoom. Drag anywhere or click to jump.
struct EditorSlider<Value: BinaryFloatingPoint>: View {
  let label: String
  @Binding var value: Value
  let range: ClosedRange<Value>
  var format: ((Value) -> String)?
  var onEditingChanged: (Bool) -> Void = { _ in }

  @Environment(\.isEnabled) private var isEnabled
  @State private var isDragging = false

  private static var handle: CGFloat { 10 }
  private static var barHeight: CGFloat { 32 }

  init(
    _ label: String = "",
    value: Binding<Value>,
    in range: ClosedRange<Value>,
    format: ((Value) -> String)? = nil,
    onEditingChanged: @escaping (Bool) -> Void = { _ in }
  ) {
    self.label = label
    _value = value
    self.range = range
    self.format = format
    self.onEditingChanged = onEditingChanged
  }

  private var fraction: CGFloat {
    let span = range.upperBound - range.lowerBound
    guard span > 0 else { return 0 }
    return min(1, max(0, CGFloat((value - range.lowerBound) / span)))
  }

  private var valueText: String {
    format?(value) ?? String(format: "%.0f", Double(value))
  }

  var body: some View {
    Group {
      if label.isEmpty { line } else { bar }
    }
    .opacity(isEnabled ? 1 : 0.35)
    .accessibilityElement()
    .accessibilityLabel(label)
    .accessibilityValue(valueText)
    .accessibilityAdjustableAction { direction in
      let step = (range.upperBound - range.lowerBound) / 20
      onEditingChanged(true)
      switch direction {
      case .increment: value = min(range.upperBound, value + step)
      case .decrement: value = max(range.lowerBound, value - step)
      @unknown default: break
      }
      onEditingChanged(false)
    }
  }

  private func drag(width: CGFloat, inset: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { drag in
        if !isDragging {
          isDragging = true
          onEditingChanged(true)
        }
        let progress = min(1, max(0, (drag.location.x - inset) / max(1, width - inset * 2)))
        value = range.lowerBound + Value(progress) * (range.upperBound - range.lowerBound)
      }
      .onEnded { _ in
        isDragging = false
        onEditingChanged(false)
      }
  }

  // The brand bar.
  private var bar: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let end = fraction * width
      let labelEnd = 12 + Self.textWidth(label) + 8
      let valueWidth = Self.textWidth(valueText)
      let valueStart = width - 10 - valueWidth - 8
      let handleX = end - 10 < labelEnd ? 6 : min(end - 10, valueStart)
      ZStack(alignment: .leading) {
        Rectangle().fill(EditorBrand.ink(isDragging ? 0.07 : 0.045))
        HStack(spacing: 0) {
          ForEach(0 ..< 7, id: \.self) { index in
            Rectangle().fill(EditorBrand.ink(0.22)).frame(width: 2, height: 2)
            if index < 6 { Spacer(minLength: 0) }
          }
        }
        .padding(.leading, labelEnd)
        .padding(.trailing, 12 + valueWidth + 10)
        Rectangle().fill(EditorBrand.ink(0.16)).frame(width: max(0, end))
        Rectangle().fill(EditorBrand.ink(0.85)).frame(width: 2, height: Self.barHeight * 0.45).offset(x: handleX)
        HStack {
          Text(label).foregroundStyle(EditorBrand.ink60)
          Spacer(minLength: 8)
          Text(valueText).foregroundStyle(EditorBrand.chalk).monospacedDigit()
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .padding(.leading, 12)
        .padding(.trailing, 10)
      }
      .overlay(Rectangle().strokeBorder(EditorBrand.ink(isDragging ? 0.28 : 0.07), lineWidth: 1))
      .contentShape(Rectangle())
      .gesture(drag(width: width, inset: 0))
    }
    .frame(height: Self.barHeight)
  }

  // The hairline.
  private var line: some View {
    GeometryReader { geometry in
      let travel = max(1, geometry.size.width - Self.handle)
      let x = fraction * travel
      ZStack(alignment: .leading) {
        Rectangle().fill(EditorBrand.ink(0.25)).frame(height: 1)
        Rectangle().fill(EditorBrand.chalk).frame(width: x + Self.handle / 2, height: isDragging ? 2 : 1)
        Rectangle().fill(EditorBrand.chalk)
          .frame(width: Self.handle, height: Self.handle)
          .offset(x: x)
      }
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(drag(width: geometry.size.width, inset: Self.handle / 2))
    }
    .frame(height: 18)
  }

  private static func textWidth(_ text: String) -> CGFloat {
    (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
  }
}
