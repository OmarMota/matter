//
//  MatterSlider.swift
//  Matter
//
//  The brand slider: a wide bar with hard edges, the label and the value
//  inside, a glass fill that ends in a line handle, dots on the empty part.
//  When the handle would cross the label it waits at the left edge.
//  `rounded` draws it as the Video Editor's and the studio's bar instead (the
//  Recorder widget's language): rounded, no outline, no dots, a short handle.
//  Drag anywhere or click to jump; arrows step (Shift ×10); VoiceOver
//  adjusts it like any slider.
//

import AppKit
import SwiftUI

struct MatterSlider: View {
  let label: String
  @Binding var value: Double
  let range: ClosedRange<Double>
  var step: Double = 1
  var format: (Double) -> String = { String(Int($0.rounded())) }
  var height: CGFloat = 40
  /// Chalk on Matter's black windows; `.primary` where the window follows the system.
  var ink = Color(red: 0.957, green: 0.973, blue: 0.914)
  /// 13 on the wide bars; smaller where the bar sits in a toolbar.
  var fontSize: CGFloat = 13
  /// True when a drag begins, false when it ends — for callers that group a drag into one undo.
  var onEditingChanged: ((Bool) -> Void)? = nil
  /// The widget-language bar (Video Editor): rounded corners, no outline, no dots.
  var rounded = false

  @FocusState private var focused: Bool
  @State private var dragging = false

  private var fraction: CGFloat {
    CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)).clamped(to: 0...1)
  }

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let end = fraction * width
      let labelEnd = label.isEmpty ? 8 : 16 + textWidth(label) + 10
      let valueStart = width - 12 - textWidth(format(value)) - 10
      // Without a label there is nothing to wait behind: the handle follows the fill from the start.
      let handleX = label.isEmpty ? max(0, min(end - 2, valueStart)) : end - 12 < labelEnd ? 7 : min(end - 12, valueStart)
      ZStack(alignment: .leading) {
        Rectangle().fill(ink.opacity(rounded ? (focused ? 0.08 : 0.06) : (focused ? 0.07 : 0.045)))
        if !rounded {
          HStack(spacing: 0) {
            ForEach(0..<9, id: \.self) { index in
              Rectangle().fill(ink.opacity(0.22)).frame(width: 2, height: 2)
              if index < 8 { Spacer(minLength: 0) }
            }
          }
          .padding(.leading, labelEnd)
          .padding(.trailing, 14 + textWidth(format(value)) + 12)
        }
        Rectangle().fill(ink.opacity(rounded && dragging ? 0.22 : 0.16)).frame(width: max(0, end))
        if rounded {
          Capsule().fill(ink.opacity(dragging ? 0.94 : 0.7)).frame(width: 2, height: min(16, height * 0.45)).offset(x: handleX)
        } else {
          Rectangle().fill(ink.opacity(0.85)).frame(width: 2, height: height * 0.45).offset(x: handleX)
        }
        HStack {
          Text(label).foregroundStyle(ink.opacity(rounded ? 0.7 : 0.6))
          Spacer(minLength: 8)
          Text(format(value)).foregroundStyle(ink).monospacedDigit()
            .font(rounded ? .system(size: fontSize, design: .monospaced) : .system(size: fontSize))
        }
        .font(.system(size: fontSize))
        .padding(.leading, 16)
        .padding(.trailing, 12)
      }
      .clipShape(rounded ? AnyShape(Radius.controlRect(forHeight: height)) : AnyShape(Rectangle()))
      .overlay(rounded ? nil : Rectangle().strokeBorder(ink.opacity(focused ? 0.28 : 0.07), lineWidth: 1))
      .contentShape(rounded ? AnyShape(Radius.controlRect(forHeight: height)) : AnyShape(Rectangle()))
      .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
        focused = true
        if !dragging {
          dragging = true
          onEditingChanged?(true)
        }
        set(range.lowerBound + Double((drag.location.x / max(1, width)).clamped(to: 0...1)) * (range.upperBound - range.lowerBound))
      }.onEnded { _ in
        dragging = false
        onEditingChanged?(false)
      })
    }
    .frame(height: height)
    .focusable()
    .focused($focused)
    .focusEffectDisabled()
    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
      let big = press.modifiers.contains(.shift) ? 10.0 : 1.0
      let up = press.key == .rightArrow || press.key == .upArrow
      set(value + (up ? step : -step) * big)
      return .handled
    }
    .accessibilityElement()
    .accessibilityLabel(label)
    .accessibilityValue(format(value))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: set(value + step)
      case .decrement: set(value - step)
      @unknown default: break
      }
    }
  }

  private func set(_ raw: Double) {
    let clamped = min(range.upperBound, max(range.lowerBound, raw))
    let snapped = (clamped / step).rounded() * step
    if snapped != value { value = snapped }
  }

  private func textWidth(_ text: String) -> CGFloat {
    text.isEmpty ? 0 : (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width
  }
}

extension MatterSlider {
  /// The slider of a Settings row: the row already carries the title, so the bar shows only the value.
  static func setting(
    _ value: Binding<Double>, in range: ClosedRange<Double>, step: Double = 1,
    width: CGFloat = 180, format: @escaping (Double) -> String = { String(Int($0.rounded())) }
  ) -> some View {
    MatterSlider(label: "", value: value, range: range, step: step, format: format, height: 26, ink: .primary)
      .frame(width: width)
  }

  /// The bar of a toolbar or a sidebar: small type, the system's ink, CGFloat values.
  /// Without a step, whole numbers — or hundredths when the range is a fraction.
  static func compact(
    _ label: String = "", value: Binding<CGFloat>, in range: ClosedRange<CGFloat>, step: CGFloat? = nil,
    height: CGFloat = 22, format: @escaping (Double) -> String = { String(Int($0.rounded())) },
    onEditingChanged: ((Bool) -> Void)? = nil
  ) -> MatterSlider {
    MatterSlider(
      label: label, value: value.double, range: Double(range.lowerBound)...Double(range.upperBound),
      step: Double(step ?? (range.upperBound - range.lowerBound <= 2 ? 0.01 : 1)), format: format,
      height: height, ink: .primary, fontSize: 11, onEditingChanged: onEditingChanged
    )
  }

  static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

extension Binding where Value == CGFloat {
  /// For `MatterSlider`, which speaks Double.
  var double: Binding<Double> { Binding<Double>(get: { Double(wrappedValue) }, set: { wrappedValue = CGFloat($0) }) }
}

private extension CGFloat {
  func clamped(to limits: ClosedRange<CGFloat>) -> CGFloat { Swift.min(limits.upperBound, Swift.max(limits.lowerBound, self)) }
}
