//
//  SoundStudioWindowController.swift
//  Matter
//
//  The Sound Studio window. Opened from the menu bar or matter://sound-studio;
//  the Wall's Tools rail shows the same view inside the Wall.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class SoundStudioWindowController: NSWindowController, NSWindowDelegate, WallInlineTool {
  static let shared = SoundStudioWindowController()

  private let state = SoundStudioState()
  private var observers: Set<AnyCancellable> = []

  /// One view, in this window or in the Wall.
  lazy var content: NSView = {
    let view = NSHostingView(rootView: SoundStudioView(state: state))
    view.sizingOptions = []
    return view
  }()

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
    state.$phase.map { $0 != .idle }.removeDuplicates().dropFirst()
      .sink { _ in WallToolHost.shared.toolWindowsChanged() }.store(in: &observers)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    state.refreshCustomized()
    content.isHidden = false
    window?.contentView = content
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    // Studio content is meant to be filmed: keep it in Matter's own recordings.
    if let window { CapturableAppWindows.register(CGWindowID(window.windowNumber)) }
    WallToolHost.shared.toolWindowsChanged()
  }

  func windowWillClose(_ notification: Notification) {
    if let window { CapturableAppWindows.unregister(CGWindowID(window.windowNumber)) }
    window?.contentView = NSView()
    // On the Wall's Sound Studio page the view goes straight back there, still
    // recording if it was.
    if WallToolHost.shared.pageTool != "sound-studio" { state.stopRecording() }
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
    DispatchQueue.main.async { WallToolHost.shared.toolWindowsChanged() }
  }

  // MARK: - In the Wall

  var isBusy: Bool { state.phase != .idle }

  func shownInWall() { state.refreshCustomized() }

  func hiddenFromWall() {}
}
