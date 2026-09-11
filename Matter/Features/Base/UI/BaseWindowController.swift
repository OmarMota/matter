//
//  BaseWindowController.swift
//  Matter
//
//  Hosts the Base gallery in a single reusable window, opened from the menu bar.
//

import AppKit
import SwiftUI

@MainActor
final class BaseWindowController: NSWindowController, NSWindowDelegate {
  static let shared = BaseWindowController()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "Matter"
    window.titlebarAppearsTransparent = false
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("MatterBaseWindow")
    window.center()
    window.contentView = NSHostingView(rootView: BaseGalleryView(store: BaseLibraryStore.shared))
    super.init(window: window)
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func toggle() {
    guard let window else { return }
    if window.isVisible, window.isKeyWindow {
      window.orderOut(nil)
    } else {
      show()
    }
  }

  /// The Wall is Matter's "home" — opened by the Dock icon, the menu bar, or
  /// clicking the Dock icon again with no windows visible.
  func show() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) {
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
  }
}
