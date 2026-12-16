//
//  VideoProducerWindowController.swift
//  Matter
//
//  Video Producer (the web studio on localhost:4321) in a window of Matter
//  instead of the browser: one window, a WKWebView, black behind the page.
//  Links to the studio stay in the window; links elsewhere open in the
//  browser. File pickers, alerts, confirms and downloads (to Downloads,
//  shown in Finder) work as in a browser.
//
//  Because Matter starts the studio's server (VideoProducerLauncher), macOS
//  asks Matter — not a terminal — for access to the sound disk.
//

import AppKit
import WebKit

@MainActor
final class VideoProducerWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
  WKDownloadDelegate {
  static let shared = VideoProducerWindowController()

  private let webView: WKWebView

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "Video Producer"
    window.isReleasedWhenClosed = false
    window.backgroundColor = .black
    window.appearance = NSAppearance(named: .darkAqua)
    window.setFrameAutosaveName("MatterVideoProducerWindow")
    window.center()

    let config = WKWebViewConfiguration()
    // The library previews sounds on a click; let them play without a gesture check.
    config.mediaTypesRequiringUserActionForPlayback = []
    config.preferences.isElementFullscreenEnabled = true
    let webView = WKWebView(frame: window.contentView?.bounds ?? .zero, configuration: config)
    webView.autoresizingMask = [.width, .height]
    webView.underPageBackgroundColor = .black
    if #available(macOS 13.3, *) { webView.isInspectable = true }
    self.webView = webView

    window.contentView = webView
    super.init(window: window)
    window.delegate = self
    webView.navigationDelegate = self
    webView.uiDelegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Shows the window on `url`, reloading only when it is somewhere else.
  func show(_ url: URL) {
    // The same page again (a new version sent for review): reload it, so it shows.
    if webView.url != url { webView.load(URLRequest(url: url)) } else { webView.reload() }
    NSApp.activate(ignoringOtherApps: true)
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    // The studio is content: it stays in Matter's own captures.
    if let window { CapturableAppWindows.register(CGWindowID(window.windowNumber)) }
  }

  func windowWillClose(_ notification: Notification) {
    if let window { CapturableAppWindows.unregister(CGWindowID(window.windowNumber)) }
  }

  private static func isStudio(_ url: URL?) -> Bool {
    guard let url, let host = url.host else { return url?.scheme == "about" || url?.scheme == "blob" || url?.scheme == "data" }
    return (host == "localhost" || host == "127.0.0.1") && url.port == VideoProducerLauncher.port
  }

  // MARK: - WKNavigationDelegate

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let url = navigationAction.request.url
    if navigationAction.shouldPerformDownload {
      decisionHandler(.download)
    } else if Self.isStudio(url) || navigationAction.targetFrame?.isMainFrame == false {
      decisionHandler(.allow)
    } else {
      if let url { NSWorkspace.shared.open(url) }
      decisionHandler(.cancel)
    }
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
  }

  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    download.delegate = self
  }

  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    download.delegate = self
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    window?.title = webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Video Producer"
  }

  // MARK: - WKUIDelegate

  /// target="_blank" and window.open: studio pages open here, the rest in the browser.
  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = navigationAction.request.url {
      if Self.isStudio(url) { webView.load(URLRequest(url: url)) } else { NSWorkspace.shared.open(url) }
    }
    return nil
  }

  /// The REC page records the voice: the studio's own pages get the microphone without WebKit asking
  /// «Allow "localhost"…» at every visit. macOS still asks once, for Matter itself.
  func webView(
    _ webView: WKWebView,
    requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo,
    type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
  ) {
    let studio = URL(string: "\(origin.protocol)://\(origin.host):\(origin.port)/").map(Self.isStudio) ?? false
    decisionHandler(studio && type == .microphone ? .grant : .prompt)
  }

  func webView(
    _ webView: WKWebView,
    runOpenPanelWith parameters: WKOpenPanelParameters,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor ([URL]?) -> Void
  ) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.canChooseFiles = true
    guard let window else { completionHandler(panel.runModal() == .OK ? panel.urls : nil); return }
    panel.beginSheetModal(for: window) { response in
      completionHandler(response == .OK ? panel.urls : nil)
    }
  }

  func webView(
    _ webView: WKWebView,
    runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor () -> Void
  ) {
    let alert = NSAlert()
    alert.messageText = message
    alert.runModal()
    completionHandler()
  }

  func webView(
    _ webView: WKWebView,
    runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (Bool) -> Void
  ) {
    let alert = NSAlert()
    alert.messageText = message
    alert.addButton(withTitle: L10n.Common.ok)
    alert.addButton(withTitle: L10n.Common.cancel)
    completionHandler(alert.runModal() == .alertFirstButtonReturn)
  }

  func webView(
    _ webView: WKWebView,
    runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (String?) -> Void
  ) {
    let alert = NSAlert()
    alert.messageText = prompt
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = defaultText ?? ""
    alert.accessoryView = field
    alert.addButton(withTitle: L10n.Common.ok)
    alert.addButton(withTitle: L10n.Common.cancel)
    completionHandler(alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
  }

  // MARK: - WKDownloadDelegate

  private var downloads: [ObjectIdentifier: URL] = [:]

  func download(
    _ download: WKDownload,
    decideDestinationUsing response: URLResponse,
    suggestedFilename: String,
    completionHandler: @escaping @MainActor (URL?) -> Void
  ) {
    let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    let name = suggestedFilename.isEmpty ? "video-producer-download" : suggestedFilename
    var target = folder.appendingPathComponent(name)
    let base = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
    var n = 2
    while FileManager.default.fileExists(atPath: target.path) {
      target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
      n += 1
    }
    downloads[ObjectIdentifier(download)] = target
    completionHandler(target)
  }

  func downloadDidFinish(_ download: WKDownload) {
    if let url = downloads.removeValue(forKey: ObjectIdentifier(download)) {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    downloads.removeValue(forKey: ObjectIdentifier(download))
    let alert = NSAlert(error: error)
    alert.runModal()
  }
}
