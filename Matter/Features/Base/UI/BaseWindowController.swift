//
//  BaseWindowController.swift
//  Matter
//
//  Hosts the Wall — a real local web app (HTML/CSS/JS in Matter/Resources/
//  WebUI, served by WallAPI's loopback-only HTTP server) — in a WKWebView,
//  opened from the menu bar or the Dock icon. The window still looks and
//  behaves like a native window (its own title bar, its own Dock presence);
//  only what's drawn inside it is web content, backed by the exact same
//  BaseLibraryStore as before.
//

import AppKit
import SwiftUI
import WebKit

@MainActor
final class BaseWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate {
  static let shared = BaseWindowController()

  private var webView: WKWebView!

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

    let config = WKWebViewConfiguration()
    let webView = WKWebView(frame: window.contentView?.bounds ?? .zero, configuration: config)
    webView.autoresizingMask = [.width, .height]
    // Right-click → Inspect Element, so iterating on the HTML/CSS/JS in
    // Resources/WebUI is a page reload, not a Swift rebuild.
    if #available(macOS 13.3, *) { webView.isInspectable = true }

    // Native tools are laid over the page, where it leaves them room.
    let container = WallToolHost.Container(frame: webView.frame)
    container.autoresizesSubviews = true
    container.addSubview(webView)
    window.contentView = container
    super.init(window: window)
    window.delegate = self
    self.webView = webView
    webView.navigationDelegate = self
    WallToolHost.shared.attach(webView, in: container)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static let capturableKey = "matter.base.capturable"

  /// Matter hides its own windows when it captures; turned on, the Wall
  /// stays on screen and in the shot, like Browser Studio.
  var isCapturable: Bool {
    get { UserDefaults.standard.bool(forKey: Self.capturableKey) }
    set {
      UserDefaults.standard.set(newValue, forKey: Self.capturableKey)
      applyCapturable()
    }
  }

  private func applyCapturable() {
    guard let window, window.windowNumber > 0 else { return }
    let id = CGWindowID(window.windowNumber)
    if isCapturable { CapturableAppWindows.register(id) } else { CapturableAppWindows.unregister(id) }
  }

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
    loadIfNeeded()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    applyCapturable()
  }

  private func loadIfNeeded() {
    guard webView.url == nil else { return }
    WallAPI.shared.start()
    guard let port = WallAPI.shared.port, let url = URL(string: "http://127.0.0.1:\(port)/") else { return }
    webView.load(URLRequest(url: url))
  }

  // MARK: - WKNavigationDelegate

  /// A reload starts with no tool on the page.
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    WallToolHost.shared.hide()
  }

  /// A link-preview card has no local video/site to open in place — its own
  /// JS already routes that through /api/open-external instead of a page
  /// navigation, but this is a second line of defense against anything that
  /// tries to navigate the Wall itself away from its own local server.
  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let url = navigationAction.request.url else { return decisionHandler(.allow) }
    if url.host == "127.0.0.1" || url.scheme == "about" {
      decisionHandler(.allow)
    } else {
      NSWorkspace.shared.open(url)
      decisionHandler(.cancel)
    }
  }

  func windowWillClose(_ notification: Notification) {
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
  }
}
