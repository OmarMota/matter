//
//  StudioWindowController.swift
//  Matter
//
//  The Browser Studio window. Opened from the menu bar (Browser Studio…) or
//  matter://studio[?url=…].
//

import AppKit
import SwiftUI

@MainActor
final class StudioWindowController: NSWindowController, NSWindowDelegate {
  static let shared = StudioWindowController()

  private let state = StudioState()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Browser Studio"
    window.backgroundColor = .black
    window.appearance = NSAppearance(named: .darkAqua)
    window.minSize = NSSize(width: 820, height: 520)
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("MatterStudioWindow")
    window.center()
    super.init(window: window)
    window.delegate = self
    window.contentView = NSHostingView(rootView: StudioView(state: state, window: { [weak window] in window }))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(url: URL? = nil) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    if let window { CapturableAppWindows.register(CGWindowID(window.windowNumber)) }
    if let url { state.addressText = url.absoluteString; state.load(url) }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if state.isRecording {
      NSSound.beep()
      return false
    }
    return true
  }

  func windowWillClose(_ notification: Notification) {
    if let window { CapturableAppWindows.unregister(CGWindowID(window.windowNumber)) }
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
  }
}
