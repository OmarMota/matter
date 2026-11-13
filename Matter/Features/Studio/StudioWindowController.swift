//
//  StudioWindowController.swift
//  Matter
//
//  The Browser Studio window. Opened from the menu bar (Browser Studio…) or
//  matter://studio[?url=…]; the Wall's Tools rail shows the same view inside
//  the Wall. A recording films whichever window the view is in.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class StudioWindowController: NSWindowController, NSWindowDelegate, WallInlineTool {
  static let shared = StudioWindowController()

  private let state = StudioState()
  private var observers: Set<AnyCancellable> = []

  /// One view, in this window or in the Wall (its page can't be in two places).
  lazy var content: NSView = {
    let view = NSHostingView(rootView: StudioView(state: state, window: { [weak self] in self?.content.window }))
    view.sizingOptions = []
    return view
  }()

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
    state.$isRecording.removeDuplicates().dropFirst()
      .sink { _ in DispatchQueue.main.async { WallToolHost.shared.toolWindowsChanged() } }.store(in: &observers)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(url: URL? = nil) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    // Recording inside the Wall films the Wall: it stays there until it ends.
    if state.isRecording, content.window != nil, content.window !== window { content.window?.makeKeyAndOrderFront(nil); return }
    content.isHidden = false
    window?.contentView = content
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    if let window { CapturableAppWindows.register(CGWindowID(window.windowNumber)) }
    if let url { state.addressText = url.absoluteString; state.load(url) }
    WallToolHost.shared.toolWindowsChanged()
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
    window?.contentView = NSView()
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
    DispatchQueue.main.async { WallToolHost.shared.toolWindowsChanged() }
  }

  // MARK: - In the Wall

  var isBusy: Bool { state.isRecording }
  var holdsWall: Bool { state.isRecording }

  func shownInWall() {}

  func hiddenFromWall() {}
}
