//
//  ClipboardHistoryPicker.swift
//  Matter
//
//  ⌥V: the clipboard history next to the pointer. Arrows and Return (or
//  1–9) paste the chosen item into the app you were in; Esc closes. Every
//  row says what it is (text, link, image, files) and where it came from,
//  so you know what you are about to paste.
//

import AppKit
import Combine
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class ClipboardHistoryPicker {
  static let shared = ClipboardHistoryPicker()

  private final class Panel: NSPanel {
    var onKey: (NSEvent) -> Bool = { _ in false }
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
      if !onKey(event) { super.keyDown(with: event) }
    }
    override func resignKey() {
      super.resignKey()
      ClipboardHistoryPicker.shared.close()
    }
  }

  final class Model: ObservableObject {
    @Published var selection = 0
  }

  private var panel: Panel?
  private let model = Model()
  private var previousApp: NSRunningApplication?

  func toggle() {
    panel == nil ? open() : close()
  }

  func open() {
    let history = ClipboardHistory.shared
    previousApp = NSWorkspace.shared.frontmostApplication
    model.selection = 0

    let panel = Panel(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 100),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.level = .popUpMenu
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let host = NSHostingView(rootView: ClipboardHistoryView(history: history, model: model) { [weak self] index in
      self?.paste(index)
    })
    panel.contentView = host
    panel.onKey = { [weak self] event in self?.handle(event) ?? false }

    let size = host.fittingSize
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    var origin = CGPoint(x: mouse.x + 8, y: mouse.y - size.height - 8)
    if let frame = screen?.visibleFrame {
      origin.x = min(max(origin.x, frame.minX + 8), frame.maxX - size.width - 8)
      origin.y = min(max(origin.y, frame.minY + 8), frame.maxY - size.height - 8)
    }
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
    self.panel = panel
    // Only the panel takes the keys: Matter stays in the background, so its
    // windows don't come forward and the app you were in keeps the focus.
    panel.makeKeyAndOrderFront(nil)
  }

  func close() {
    guard let panel else { return }
    self.panel = nil
    panel.orderOut(nil)
  }

  private func handle(_ event: NSEvent) -> Bool {
    let count = ClipboardHistory.shared.entries.count
    switch Int(event.keyCode) {
    case kVK_Escape:
      close()
    case kVK_DownArrow:
      model.selection = min(model.selection + 1, max(0, count - 1))
    case kVK_UpArrow:
      model.selection = max(model.selection - 1, 0)
    case kVK_Return, kVK_ANSI_KeypadEnter:
      paste(model.selection)
    default:
      if let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(digit) {
        paste(digit - 1)
      } else {
        return false
      }
    }
    return true
  }

  /// Paste the chosen item into the app you were in (still frontmost).
  private func paste(_ index: Int) {
    let entries = ClipboardHistory.shared.entries
    guard entries.indices.contains(index) else { return }
    let entry = entries[index]
    close()
    entry.write()
    MatterSound.paste.play()
    previousApp?.activate()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
      let source = CGEventSource(stateID: .combinedSessionState)
      let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
      let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
      down?.flags = .maskCommand
      up?.flags = .maskCommand
      down?.post(tap: .cghidEventTap)
      up?.post(tap: .cghidEventTap)
    }
  }
}

private struct ClipboardHistoryView: View {
  @ObservedObject var history: ClipboardHistory
  @ObservedObject var model: ClipboardHistoryPicker.Model
  let onPick: (Int) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("CLIPBOARD").font(.system(size: 10, design: .monospaced)).tracking(1)
        Spacer()
        Text("↑↓ ↩ PASTE · 1–9 · ESC").font(.system(size: 10, design: .monospaced))
      }
      .foregroundStyle(.white.opacity(0.4))
      .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)

      if history.entries.isEmpty {
        Text("Nothing copied yet")
          .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 14).padding(.bottom, 14)
      } else {
        VStack(spacing: 2) {
          ForEach(Array(history.entries.prefix(9).enumerated()), id: \.element.id) { index, entry in
            row(entry, index: index)
          }
        }
        .padding(.horizontal, 6).padding(.bottom, 6)
      }
    }
    .frame(width: 420)
    .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.92)))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.12)))
    .environment(\.colorScheme, .dark)
  }

  private func row(_ entry: ClipboardHistory.Entry, index: Int) -> some View {
    let selected = index == model.selection
    return Button { onPick(index) } label: {
      HStack(spacing: 10) {
        Text("\(index + 1)")
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.white.opacity(0.4))
          .frame(width: 12)
        Group {
          if let thumbnail = entry.thumbnail {
            Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
          } else {
            Image(systemName: symbol(entry.kind)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
          }
        }
        .frame(width: 28, height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        VStack(alignment: .leading, spacing: 2) {
          Text(entry.preview)
            .font(.system(size: 12.5))
            .foregroundStyle(entry.kind == .link ? Color(red: 0.45, green: 0.7, blue: 1) : .white)
            .lineLimit(2)
            .truncationMode(.middle)
          Text(meta(entry))
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.white.opacity(0.4))
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8).padding(.vertical, 6)
      .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.white.opacity(0.1) : .clear))
      .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    .buttonStyle(.plain)
    .onHover { if $0 { model.selection = index } }
  }

  private func symbol(_ kind: ClipboardHistory.Entry.Kind) -> String {
    switch kind {
    case .text: "text.alignleft"
    case .link: "link"
    case .image: "photo"
    case .files: "doc"
    }
  }

  private func meta(_ entry: ClipboardHistory.Entry) -> String {
    let kind: String = switch entry.kind {
    case .text: "TEXT"
    case .link: "LINK"
    case .image: "IMAGE"
    case .files: "FILE"
    }
    let ago = Int(Date().timeIntervalSince(entry.date))
    let when = ago < 60 ? "\(ago)s ago" : ago < 3600 ? "\(ago / 60)m ago" : "\(ago / 3600)h ago"
    return [kind, entry.sourceApp?.uppercased(), when.uppercased()].compactMap { $0 }.joined(separator: " · ")
  }
}
