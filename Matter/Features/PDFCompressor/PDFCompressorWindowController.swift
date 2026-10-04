//
//  PDFCompressorWindowController.swift
//  Matter
//
//  The PDF compressor window. Like the Wall, its content is a local web page
//  (Resources/WebUI/compress.*) served by WallAPI, so it shares the Wall's
//  look exactly; the page talks to PDFCompressionJob through /api/pdf/*.
//  Opened from the menu bar or Finder "Open With → Matter" on a PDF.
//

import AppKit
import WebKit

@MainActor
final class PDFCompressorWindowController: NSWindowController, NSWindowDelegate {
  static let shared = PDFCompressorWindowController()

  private let webView: WKWebView

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Compress PDF"
    window.backgroundColor = NSColor(red: 0.043, green: 0.043, blue: 0.047, alpha: 1)
    window.minSize = NSSize(width: 860, height: 560)
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("MatterPDFCompressorWindow.v2")
    window.center()

    webView = WKWebView(frame: window.contentView?.bounds ?? .zero, configuration: WKWebViewConfiguration())
    webView.autoresizingMask = [.width, .height]
    webView.setValue(false, forKey: "drawsBackground")
    if #available(macOS 13.3, *) { webView.isInspectable = true }
    window.contentView = webView

    super.init(window: window)
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(loading url: URL? = nil) {
    if let url { PDFCompressionJob.shared.load(url) }
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    loadPage()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }

  private func loadPage() {
    WallAPI.shared.start()
    guard let port = WallAPI.shared.port, let url = URL(string: "http://127.0.0.1:\(port)/compress") else { return }
    webView.load(URLRequest(url: url))
  }

  func windowWillClose(_ notification: Notification) {
    PDFCompressionJob.shared.reset()
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
  }
}
