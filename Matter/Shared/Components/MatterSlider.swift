//
//  MatterSlider.swift
//  Matter
//
//  The brand slider: a wide bar with hard edges, the label and the value
//  inside, a glass fill that ends in a line handle, dots on the empty part.
//  When the handle would cross the label it waits at the left edge.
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

  @FocusState private var focused: Bool

  private var fraction: CGFloat {
    CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)).clamped(to: 0...1)
  }

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let end = fraction * width
      let labelEnd = 16 + Self.textWidth(label) + 10
      let valueStart = width - 12 - Self.textWidth(format(value)) - 10
      let handleX = end - 12 < labelEnd ? 7 : min(end - 12, valueStart)
      ZStack(alignment: .leading) {
        Rectangle().fill(ink.opacity(focused ? 0.07 : 0.045))
        HStack(spacing: 0) {
          ForEach(0..<9, id: \.self) { index in
            Rectangle().fill(ink.opacity(0.22)).frame(width: 2, height: 2)
            if index < 8 { Spacer(minLength: 0) }
          }
        }
        .padding(.leading, labelEnd)
        .padding(.trailing, 14 + Self.textWidth(format(value)) + 12)
        Rectangle().fill(ink.opacity(0.16)).frame(width: max(0, end))
        Rectangle().fill(ink.opacity(0.85)).frame(width: 2, height: height * 0.45).offset(x: handleX)
        HStack {
          Text(label).foregroundStyle(ink.opacity(0.6))
          Spacer(minLength: 8)
          Text(format(value)).foregroundStyle(ink).monospacedDigit()
        }
        .font(.system(size: 13))
        .padding(.leading, 16)
        .padding(.trailing, 12)
      }
      .overlay(Rectangle().strokeBorder(ink.opacity(focused ? 0.28 : 0.07), lineWidth: 1))
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
        focused = true
        set(range.lowerBound + Double((drag.location.x / max(1, width)).clamped(to: 0...1)) * (range.upperBound - range.lowerBound))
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

  private static func textWidth(_ text: String) -> CGFloat {
    (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
  }
}

private extension CGFloat {
  func clamped(to limits: ClosedRange<CGFloat>) -> CGFloat { Swift.min(limits.upperBound, Swift.max(limits.lowerBound, self)) }
}
