//
//  SoundStudioWindowController.swift
//  Matter
//
//  The Sound Studio window. Opened from the menu bar, the Wall's Tools rail
//  or matter://sound-studio.
//

import AppKit
import SwiftUI

@MainActor
final class SoundStudioWindowController: NSWindowController, NSWindowDelegate {
  static let shared = SoundStudioWindowController()

  private let state = SoundStudioState()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1120, height: 680),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Sound Studio"
    window.backgroundColor = .black
    window.appearance = NSAppearance(named: .darkAqua)
    window.minSize = NSSize(width: 980, height: 600)
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("MatterSoundStudioWindow")
    window.center()
    super.init(window: window)
    window.delegate = self
    window.contentView = NSHostingView(rootView: SoundStudioView(state: state))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    state.refreshCustomized()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    // Studio content is meant to be filmed: keep it in Matter's own recordings.
    if let window { CapturableAppWindows.register(CGWindowID(window.windowNumber)) }
  }

  func windowWillClose(_ notification: Notification) {
    if let window { CapturableAppWindows.unregister(CGWindowID(window.windowNumber)) }
    state.stopRecording()
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
  }
}
