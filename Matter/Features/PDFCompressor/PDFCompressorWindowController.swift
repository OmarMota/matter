//
//  PDFCompressorWindowController.swift
//  Matter
//
//  Single PDF compressor window, opened from the menu bar, Finder
//  "Open With → Matter" on a PDF, or a matter://compress-pdf deep link.
//

import AppKit
import SwiftUI

@MainActor
final class PDFCompressorWindowController: NSWindowController, NSWindowDelegate {
  static let shared = PDFCompressorWindowController()

  private let state = PDFCompressorState()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Compress PDF"
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("MatterPDFCompressorWindow")
    window.center()
    super.init(window: window)
    window.delegate = self
    window.contentView = NSHostingView(
      rootView: PDFCompressorView(state: state, window: { [weak window] in window })
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(loading url: URL? = nil) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    if let url { state.load(url) }
  }

  func windowWillClose(_ notification: Notification) {
    state.cleanup()
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
  }
}
