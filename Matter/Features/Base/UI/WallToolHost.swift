//
//  WallToolHost.swift
//  Matter
//
//  Native tools inside the Wall. The page keeps its sidebar and leaves an
//  empty stage where a tool goes; it posts the stage's rectangle
//  ("matterTool" message) and the tool's own SwiftUI view is laid over the
//  web view exactly there. Switching section posts no tool and the view is
//  hidden, not destroyed: what the tool is doing goes on.
//
//  A tool can also be in its own window ("Open in window", the menu bar).
//  The page then shows where it went; closing that window brings it back.
//

import AppKit
import SwiftUI
import WebKit

@MainActor
final class WallToolHost: NSObject, WKScriptMessageHandler {
  static let shared = WallToolHost()

  private weak var webView: WKWebView?
  private weak var container: NSView?
  private var views: [String: NSView] = [:]
  private var shown: String?
  /// The tool the page shows, native or web (Compress is a page of its own).
  private(set) var pageTool: String?

  /// A flipped container: the page's rectangles (top-left origin) apply as is.
  final class Container: NSView {
    override var isFlipped: Bool { true }
  }

  func attach(_ webView: WKWebView, in container: NSView) {
    self.webView = webView
    self.container = container
    webView.configuration.userContentController.add(self, name: "matterTool")
  }

  // MARK: - Page messages

  /// `{tool, x, y, width, height}` shows a native tool there; `{tool, web:
  /// true}` says a web tool is on the page; `{}` means no tool.
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    let body = message.body as? [String: Any] ?? [:]
    pageTool = body["tool"] as? String
    guard let tool = pageTool, body["web"] as? Bool != true,
          let x = body["x"] as? Double, let y = body["y"] as? Double,
          let width = body["width"] as? Double, let height = body["height"] as? Double,
          width > 0, height > 0
    else { return hide() }
    // The page starts under the title bar, not at the top of the web view:
    // its viewport is the bottom `viewportHeight` points.
    let viewport = body["viewportHeight"] as? Double ?? 0
    let top = (webView.map { $0.frame.minY + max(0, $0.frame.height - viewport) }) ?? 0
    show(tool, in: CGRect(x: x, y: y + top, width: width, height: height))
  }

  private func show(_ tool: String, in rect: CGRect) {
    guard let container, let view = view(for: tool) else { return hide() }
    if let shown, shown != tool { views[shown]?.isHidden = true }
    if shown != tool { prepare(tool) }
    if view.superview == nil { container.addSubview(view) }
    view.frame = rect
    view.isHidden = false
    shown = tool
  }

  func hide() {
    if let shown { views[shown]?.isHidden = true }
    shown = nil
  }

  /// What a tool does each time it comes into view.
  private func prepare(_ tool: String) {
    #if MATTER_PERSONAL || DEBUG
    if tool == "download-video" { VideoDownloaderWindowController.shared.pasteLinkFromClipboard() }
    #endif
  }

  private func view(for tool: String) -> NSView? {
    if let view = views[tool] { return view }
    let view: NSView
    switch tool {
    #if MATTER_PERSONAL || DEBUG
    case "download-video": view = NSHostingView(rootView: VideoDownloaderWindowController.shared.inlineView)
    #endif
    default: return nil
    }
    views[tool] = view
    return view
  }

  // MARK: - Own windows

  /// Tools now in their own window, for the page.
  var detached: [String] {
    var tools: [String] = []
    if PDFCompressorWindowController.shared.window?.isVisible == true { tools.append("compress-pdf") }
    #if MATTER_PERSONAL || DEBUG
    if VideoDownloaderWindowController.shared.window?.isVisible == true { tools.append("download-video") }
    #endif
    return tools
  }

  /// A tool's window opened or closed: the page redraws that tool's stage.
  func toolWindowsChanged() {
    webView?.evaluateJavaScript("window.matterToolsChanged && window.matterToolsChanged()")
  }
}
