//
//  KeyCaps.swift
//  Matter
//
//  Keyboard shortcuts as keycaps (brand/keys.js): one small square cap per
//  key, tinted from the text colour so they read on black, chalk and red.
//  Modifier symbols sit side by side (⇧ ⌘ 4); a modifier spelled as a word
//  joins the next key with a plus (fn + F).
//

import Carbon.HIToolbox
import SwiftUI

/// A shortcut as groups of keys: each group is pressed together, groups
/// follow one another (the overlay shortcuts: ⇧⌘4, then A).
struct KeyCombo: Equatable {
  var groups: [[String]]

  var isEmpty: Bool { groups.allSatisfy(\.isEmpty) }

  init(groups: [[String]]) {
    self.groups = groups.filter { !$0.isEmpty }
  }

  init(_ keys: [String]) {
    self.init(groups: [keys])
  }

  /// Caps for a configured shortcut, modifiers in the order macOS menus
  /// show them (⌃ ⌥ ⇧ ⌘).
  init(_ config: ShortcutConfig) {
    self.init(Self.keys(modifiers: config.modifiers, keyCode: config.keyCode))
  }

  static func keys(modifiers: UInt32, keyCode: UInt32) -> [String] {
    var keys: [String] = []
    if modifiers & ShortcutConfig.functionCarbonModifier != 0 { keys.append("fn") }
    if modifiers & UInt32(controlKey) != 0 { keys.append("⌃") }
    if modifiers & UInt32(optionKey) != 0 { keys.append("⌥") }
    if modifiers & UInt32(shiftKey) != 0 { keys.append("⇧") }
    if modifiers & UInt32(cmdKey) != 0 { keys.append("⌘") }
    keys.append(ShortcutConfig.keyCodeToDisplayString(keyCode))
    return keys
  }

  /// Spoken form for VoiceOver ("Shift Command 4").
  var accessibilityLabel: String {
    let names = ["⌘": "Command", "⇧": "Shift", "⌥": "Option", "⌃": "Control", "fn": "Function"]
    return groups
      .map { $0.map { names[$0] ?? $0 }.joined(separator: " ") }
      .joined(separator: ", ")
  }
}

/// Renders a `KeyCombo` as caps. `size` is the text size the caps are set
/// in; a cap is 1.75 times that, square at least.
struct KeyCaps: View {
  let combo: KeyCombo
  var size: CGFloat = 11
  var color: Color

  private static let wordModifiers: Set<String> = ["fn", "Ctrl"]

  var body: some View {
    HStack(spacing: size * 0.35) {
      ForEach(Array(combo.groups.enumerated()), id: \.offset) { _, group in
        HStack(spacing: 3) {
          ForEach(Array(group.enumerated()), id: \.offset) { index, key in
            cap(key)
            if Self.wordModifiers.contains(key), index < group.count - 1 {
              Text(verbatim: "+")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(color)
                .padding(.horizontal, size * 0.2)
            }
          }
        }
      }
    }
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(combo.accessibilityLabel)
  }

  private func cap(_ key: String) -> some View {
    Text(verbatim: key)
      .font(.system(size: size, weight: .medium))
      .foregroundStyle(color)
      .lineLimit(1)
      .padding(.horizontal, size * 0.45)
      .frame(minWidth: size * 1.75, minHeight: size * 1.75, maxHeight: size * 1.75)
      .background(color.opacity(0.16))
  }
}
