//
//  VideoEditorBrand.swift
//  Matter
//
//  The editor's brand pieces, in the Recorder widget's language (MatterWidget's
//  `Widget`), the same one Video Producer's studio editor speaks (its widget.css):
//  dark rounded surfaces on a room, 34 pt rows with an icon and a bold label,
//  mono only for times and values. Orange marks what is selected and recording;
//  chalk marks the playhead, the crop and what is on; green only says a switch is
//  on (solo). The two editors are one family: a change to this look goes to both.
//

import SwiftUI

// MARK: - Tokens

enum EditorBrand {
  static let black = Color.black
  /// The room every panel sits on: #0C0C0E.
  static let room = Color(red: 0x0C / 255, green: 0x0C / 255, blue: 0x0E / 255)
  /// A panel's surface, the widget's: #262628.
  static let surface = Color(red: 0x26 / 255, green: 0x26 / 255, blue: 0x28 / 255)
  /// A well inside a panel (a segmented track, a note): black at 28%.
  static let deep = Color.black.opacity(0.28)
  /// The picture's box: a step above black.
  static let screen = Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0C / 255)
  /// The timeline's panel.
  static let panel = surface
  /// A piece's body on the timeline, lifted off the panel.
  static let piece = Color(red: 0x33 / 255, green: 0x33 / 255, blue: 0x35 / 255)
  static let pieceSelected = Color(red: 0x3B / 255, green: 0x3B / 255, blue: 0x3D / 255)
  static let chalk = MenuPanelStyle.chalk
  /// Text on chalk: #1B1B1D.
  static let chalkInk = Color(red: 0x1B / 255, green: 0x1B / 255, blue: 0x1D / 255)

  static func ink(_ opacity: Double) -> Color { Color.white.opacity(opacity) }

  /// What is selected on the timeline, and recording: #FF5A1F.
  static let selection = Color(red: 1, green: 0x5A / 255, blue: 0x1F / 255)
  /// Text and marks on an orange fill.
  static let onSelection = Color(red: 0x12 / 255, green: 0x04 / 255, blue: 0)
  /// A switch that is on (a soloed track): #6DFF6A.
  static let on = Color(red: 0x6D / 255, green: 1, blue: 0x6A / 255)

  /// The widget's inks: text, secondary text, quiet labels, faint marks.
  static let ink94 = ink(0.94)
  static let soft = ink(0.7)
  static let quiet = ink(0.5)
  static let faint = ink(0.26)
  static let ink80 = ink(0.8)
  static let ink60 = soft
  static let ink50 = quiet
  static let ink40 = quiet
  static let hairline = ink(0.1)
  /// A row lit under the pointer.
  static let row = ink(0.08)
  static let control = ink(0.15)

  /// A row's height: every button, tab and toggle in a panel.
  static let rowHeight: CGFloat = 34
  /// A panel's inner padding around its rows.
  static let panelPadding: CGFloat = 5

  /// Times and values only.
  static func mono(_ size: CGFloat) -> Font {
    .system(size: size, design: .monospaced)
  }

  /// UI text.
  static func sans(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
    .system(size: size, weight: weight)
  }

  /// A row's label, a title: bold sans.
  static func label(_ size: CGFloat = 13) -> Font {
    .system(size: size, weight: .semibold)
  }

  /// Titles.
  static func display(_ size: CGFloat) -> Font {
    .system(size: size, weight: .semibold)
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

/// Square icon row (34 pt by default): lit under the pointer, chalk-lit when on.
struct EditorIconButtonStyle: ButtonStyle {
  var size: CGFloat = EditorBrand.rowHeight
  var isOn = false
  /// A button standing on its own gets a hairline; inside a panel it needs none.
  var isBordered = false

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
    let shape = Radius.controlRect(forHeight: size)
    configuration.label
      .foregroundStyle(isOn || (isHovered && isEnabled) ? EditorBrand.ink94 : EditorBrand.soft)
      .frame(width: size, height: size)
      .background(
        isOn ? EditorBrand.ink(0.12) : (isHovered && isEnabled ? EditorBrand.row : Color.clear),
        in: shape
      )
      .overlay(shape.strokeBorder(isBordered ? EditorBrand.hairline : .clear, lineWidth: 1))
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
      .contentShape(shape)
      .onHover { isHovered = $0 }
  }
}

/// Play/pause as a square row: the glyph in chalk, lit under the pointer.
struct EditorPlayButtonStyle: ButtonStyle {
  var size: CGFloat = EditorBrand.rowHeight

  func makeBody(configuration: Configuration) -> some View {
    EditorIconButtonStyle(size: size).makeBody(configuration: configuration)
  }
}

/// The primary action (Export, Add): a chalk pill with dark text and its keycap.
struct EditorSlabButtonStyle: ButtonStyle {
  /// Chalk by default; another fill (with its ink) for a second strong action.
  var fill: Color = EditorBrand.chalk
  var ink: Color = EditorBrand.chalkInk

  func makeBody(configuration: Configuration) -> some View {
    EditorSlabBody(configuration: configuration, fill: fill, ink: ink)
  }
}

private struct EditorSlabBody: View {
  let configuration: ButtonStyle.Configuration
  let fill: Color
  let ink: Color
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  var body: some View {
    let shape = Radius.controlRect(forHeight: EditorBrand.rowHeight)
    configuration.label
      .font(EditorBrand.label(13))
      .foregroundStyle(ink)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 14)
      .frame(height: EditorBrand.rowHeight)
      .background(fill, in: shape)
      .brightness(isHovered && isEnabled ? 0.08 : 0)
      .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
      .contentShape(shape)
      .onHover { isHovered = $0 }
  }
}

// MARK: - Segmented

/// A row of options in a dark well; the chosen one is chalk with dark text.
/// An unavailable option stays readable (quiet) and keeps its tooltip, which should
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
  var height: CGFloat = 34
  let onSelect: (Option) -> Void

  var body: some View {
    HStack(spacing: 2) {
      ForEach(items) { item in
        EditorSegmentButton(
          item: item,
          isOn: item.option == selection,
          height: height - 6
        ) { onSelect(item.option) }
      }
    }
    .padding(3)
    .background(EditorBrand.deep, in: Radius.controlRect(forHeight: height))
    .fixedSize()
  }
}

private struct EditorSegmentButton<Option: Hashable>: View {
  let item: EditorSegmented<Option>.Item
  let isOn: Bool
  let height: CGFloat
  let action: () -> Void
  @State private var isHovered = false

  /// Readable labels for available options; unavailable ones quieter, and never
  /// brighten on hover.
  private var labelColor: Color {
    if isOn { return EditorBrand.chalkInk }
    guard item.isEnabled else { return EditorBrand.faint }
    return isHovered ? EditorBrand.ink94 : EditorBrand.soft
  }

  var body: some View {
    let shape = Radius.controlRect(forHeight: height)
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
          .font(EditorBrand.label(13))
          .lineLimit(1)
        if let keycap = item.keycap {
          KeyCaps(
            combo: KeyCombo([keycap]),
            size: 9.5,
            color: isOn ? EditorBrand.chalkInk : (item.isEnabled ? EditorBrand.soft : EditorBrand.faint)
          )
        }
      }
      .foregroundStyle(labelColor)
      .padding(.horizontal, 10)
      .frame(height: height)
      .background(isOn ? EditorBrand.chalk : (isHovered && item.isEnabled ? EditorBrand.row : Color.clear), in: shape)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(item.help ?? "")
    .accessibilityHint(item.help ?? "")
  }
}

// MARK: - Labels

/// A quiet caption above an option group (Format, Size, …), in sentence case.
struct EditorCaption: View {
  let text: String

  var body: some View {
    Text(text)
      .font(EditorBrand.sans(12))
      .foregroundStyle(EditorBrand.quiet)
      .lineLimit(1)
  }
}

// MARK: - Keys

/// A shortcut drawn like shadcn/ui's Kbd: each key 20 pt tall, at least as
/// wide, a keycap radius, a muted fill and quiet text; the keys of a combination
/// sit 4 pt apart (KbdGroup).
struct EditorKbd: View {
  let keys: [String]

  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
        Text(key)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(EditorBrand.quiet)
          .padding(.horizontal, 4)
          .frame(minWidth: 20)
          .frame(height: 20)
          .background(Radius.rect(Radius.ornament).fill(EditorBrand.ink(0.1)))
      }
    }
    .fixedSize()
    .accessibilityHidden(true)
  }
}

// MARK: - Room, panels

/// The editor's room: one flat dark tone under the panels.
struct EditorRoomBackground: View {
  var body: some View {
    EditorBrand.room
  }
}

extension View {
  /// A panel: the widget's surface, rounded as a card, with a hairline edge.
  func editorPanel() -> some View {
    background(EditorBrand.surface.opacity(0.97), in: Radius.rect(Radius.card))
      .overlay(Radius.rect(Radius.card).strokeBorder(EditorBrand.hairline, lineWidth: 1))
  }

  /// A panel of rows: the panel with its 5 pt inner padding.
  func editorRowPanel() -> some View {
    padding(EditorBrand.panelPadding).editorPanel()
  }
}

/// A text row: the panels' text actions (Play, Delete, Select…), bold sans in
/// sentence case, lit under the pointer. `isOn` lifts it, `isSolid` makes it chalk
/// with dark text, `accent` colours it while on (recording).
struct EditorRowButtonStyle: ButtonStyle {
  var isOn = false
  var isSolid = false
  var accent: Color? = nil
  var height: CGFloat = EditorBrand.rowHeight
  /// Stretch to the width it is given (a cell of a grid).
  var fillsWidth = false

  func makeBody(configuration: Configuration) -> some View {
    EditorRowButtonBody(
      configuration: configuration, isOn: isOn, isSolid: isSolid, accent: accent, height: height, fillsWidth: fillsWidth
    )
  }
}

private struct EditorRowButtonBody: View {
  let configuration: ButtonStyle.Configuration
  let isOn: Bool
  let isSolid: Bool
  let accent: Color?
  let height: CGFloat
  let fillsWidth: Bool
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  private var foreground: Color {
    if isSolid { return EditorBrand.chalkInk }
    if let accent, isOn { return accent }
    return isOn || (isHovered && isEnabled) ? EditorBrand.ink94 : EditorBrand.soft
  }

  private var fill: Color {
    if isSolid { return isHovered && isEnabled ? Color.white : EditorBrand.chalk }
    if let accent, isOn { return accent.opacity(0.16) }
    if isOn { return EditorBrand.ink(0.12) }
    return isHovered && isEnabled ? EditorBrand.row : .clear
  }

  var body: some View {
    let shape = Radius.controlRect(forHeight: height)
    configuration.label
      .font(EditorBrand.label(13))
      .lineLimit(1)
      .fixedSize(horizontal: !fillsWidth, vertical: false)
      .foregroundStyle(foreground)
      .padding(.horizontal, fillsWidth ? 4 : 10)
      .frame(maxWidth: fillsWidth ? .infinity : nil)
      .frame(height: height)
      .background(fill, in: shape)
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
      .contentShape(shape)
      .onHover { isHovered = $0 }
  }
}

/// A key/value list, values right-aligned in mono (the side panel's facts).
struct EditorFacts: View {
  let rows: [(String, String)]

  var body: some View {
    VStack(spacing: 6) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack {
          Text(row.0)
            .font(EditorBrand.sans(13))
            .foregroundStyle(EditorBrand.quiet)
          Spacer(minLength: 14)
          Text(row.1)
            .font(EditorBrand.mono(13))
            .foregroundStyle(EditorBrand.ink94)
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
    }
  }
}

// MARK: - Slider

/// The editor's slider, called like the native one:
/// `EditorSlider("Padding", value:in:format:) { editing in }`.
/// With a label it is the studio's bar: rounded, 40 pt, the label and the value
/// inside, a lighter fill that ends in a short handle line. Without one it is the
/// transport's line: a thin rounded track, a chalk fill and a round chalk knob,
/// for tight spots like the timeline's zoom. Drag anywhere or click to jump.
struct EditorSlider<Value: BinaryFloatingPoint>: View {
  let label: String
  @Binding var value: Value
  let range: ClosedRange<Value>
  var format: ((Value) -> String)?
  var onEditingChanged: (Bool) -> Void = { _ in }

  @Environment(\.isEnabled) private var isEnabled
  @State private var isDragging = false

  private static var knob: CGFloat { 14 }
  private static var barHeight: CGFloat { 40 }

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

  // The bar.
  private var bar: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let end = fraction * width
      let shape = Radius.controlRect(forHeight: Self.barHeight)
      ZStack(alignment: .leading) {
        Rectangle().fill(EditorBrand.ink(isDragging ? 0.22 : 0.16)).frame(width: max(0, end))
        Capsule().fill(isDragging ? EditorBrand.ink94 : EditorBrand.soft)
          .frame(width: 2, height: 16)
          .offset(x: min(max(end - 10, 10), width - 12))
        HStack {
          Text(label).foregroundStyle(EditorBrand.soft)
          Spacer(minLength: 8)
          Text(valueText).font(EditorBrand.mono(14)).foregroundStyle(EditorBrand.ink94).monospacedDigit()
        }
        .font(EditorBrand.sans(14))
        .lineLimit(1)
        .padding(.leading, 22)
        .padding(.trailing, 14)
      }
      .frame(width: width, height: Self.barHeight)
      .background(EditorBrand.ink(0.06))
      .clipShape(shape)
      .contentShape(shape)
      .gesture(drag(width: width, inset: 0))
    }
    .frame(height: Self.barHeight)
  }

  // The line.
  private var line: some View {
    GeometryReader { geometry in
      let travel = max(1, geometry.size.width - Self.knob)
      let x = fraction * travel
      ZStack(alignment: .leading) {
        Capsule().fill(EditorBrand.ink(0.12)).frame(height: 4)
        Capsule().fill(EditorBrand.chalk).frame(width: x + Self.knob / 2, height: 4)
        Circle().fill(EditorBrand.chalk)
          .frame(width: Self.knob, height: Self.knob)
          .scaleEffect(isDragging ? 1.1 : 1)
          .offset(x: x)
      }
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(drag(width: geometry.size.width, inset: Self.knob / 2))
    }
    .frame(height: 20)
  }
}
