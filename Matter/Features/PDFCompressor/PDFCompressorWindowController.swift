//
//  PDFCompressorWindowController.swift
//  Matter
//
//  The Compress window: a PDF, a Word document (made into a PDF first), or
//  one or more images. Like the Wall, its
//  content is a local web page (Resources/WebUI/compress.*) served by
//  WallAPI, so it shares the Wall's look exactly; the page talks to
//  PDFCompressionJob (/api/pdf/*) or ImageCompressionJob (/api/img/*),
//  whichever was loaded last. Opened from the Wall, the menu bar, Finder
//  "Open With → Matter" on a PDF, or the "Compress with Matter" and
//  "Convert to PDF with Matter" services.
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
    window.title = "Compress"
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
    show(loading: url.map { [$0] } ?? [])
  }

  func show(loading urls: [URL]) {
    if !urls.isEmpty { Self.load(urls) }
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    loadPage()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    WallToolHost.shared.toolWindowsChanged()
  }

  /// A PDF or Word document goes to the PDF job (the first one, if several);
  /// otherwise the images go to the image job together.
  @discardableResult
  static func load(_ urls: [URL]) -> String? {
    if let pdf = urls.first(where: { $0.pathExtension.lowercased() == "pdf" || WordDocumentConverter.canConvert($0) }) {
      return PDFCompressionJob.shared.load(pdf)
    }
    return ImageCompressionJob.shared.load(urls.filter(CompressionSession.isImage))
  }

  private func loadPage() {
    WallAPI.shared.start()
    guard let port = WallAPI.shared.port, let url = URL(string: "http://127.0.0.1:\(port)/compress") else { return }
    webView.load(URLRequest(url: url))
  }

  func windowWillClose(_ notification: Notification) {
    // The same job shows in the Wall: open there, the file stays.
    if WallToolHost.shared.pageTool != "compress-pdf" {
      PDFCompressionJob.shared.reset()
      ImageCompressionJob.shared.reset()
      CompressionSession.current = .none
    }
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
    DispatchQueue.main.async { WallToolHost.shared.toolWindowsChanged() }
  }
}
