//
//  StudioState.swift
//  Matter
//
//  Browser Studio: a web page shown at a fixed 16:9 CSS resolution so it can
//  be recorded for an audience. The page lays out exactly as on a desktop
//  monitor of that size (pageZoom keeps the CSS viewport at e.g. 1920 wide
//  while the view is smaller), and on a Retina display at 2x one CSS pixel is
//  one video pixel — so a 1920×1080 preset records a true 1920×1080 video
//  whenever the window is large enough to show it at half size.
//

import AppKit
import Combine
import WebKit

@MainActor
final class StudioState: NSObject, ObservableObject, WKNavigationDelegate {
  struct Preset: Identifiable, Hashable {
    let width: CGFloat
    let height: CGFloat
    var id: String { "\(Int(width))x\(Int(height))" }
    var label: String { "\(Int(width))×\(Int(height))" }

    static let all = [
      Preset(width: 1920, height: 1080),
      Preset(width: 1440, height: 810),
      Preset(width: 1280, height: 720),
    ]
  }

  @Published var addressText = ""
  @Published private(set) var currentURL: URL?
  @Published private(set) var pageTitle = ""
  @Published private(set) var isLoading = false
  @Published private(set) var canGoBack = false
  @Published private(set) var canGoForward = false
  @Published private(set) var loadError: String?
  @Published var preset: Preset = Preset.all[0] {
    didSet { UserDefaults.standard.set(preset.id, forKey: Self.presetKey) }
  }
  @Published private(set) var isRecording = false

  let webView: WKWebView
  private var observations: [NSKeyValueObservation] = []

  private static let presetKey = "studio.preset"
  private static let lastURLKey = "studio.lastURL"

  override init() {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .default()
    configuration.preferences.isElementFullscreenEnabled = true
    webView = WKWebView(frame: .zero, configuration: configuration)
    webView.allowsBackForwardNavigationGestures = true
    if #available(macOS 13.3, *) { webView.isInspectable = true }
    super.init()
    webView.navigationDelegate = self

    if let saved = UserDefaults.standard.string(forKey: Self.presetKey),
       let match = Preset.all.first(where: { $0.id == saved }) {
      preset = match
    }
    observations = [
      webView.observe(\.canGoBack) { [weak self] web, _ in Task { @MainActor in self?.canGoBack = web.canGoBack } },
      webView.observe(\.canGoForward) { [weak self] web, _ in Task { @MainActor in self?.canGoForward = web.canGoForward } },
      webView.observe(\.isLoading) { [weak self] web, _ in Task { @MainActor in self?.isLoading = web.isLoading } },
      webView.observe(\.title) { [weak self] web, _ in Task { @MainActor in self?.pageTitle = web.title ?? "" } },
      webView.observe(\.url) { [weak self] web, _ in
        Task { @MainActor in
          guard let self, let url = web.url else { return }
          self.currentURL = url
          self.addressText = url.absoluteString
          UserDefaults.standard.set(url.absoluteString, forKey: Self.lastURLKey)
        }
      },
    ]
  }

  var lastURL: URL? { UserDefaults.standard.string(forKey: Self.lastURLKey).flatMap(URL.init(string:)) }

  // MARK: - Navigation

  func go() { load(Self.url(from: addressText)) }

  func load(_ url: URL?) {
    guard let url else { return }
    loadError = nil
    webView.load(URLRequest(url: url))
  }

  func back() { webView.goBack() }
  func forward() { webView.goForward() }
  func reload() { loadError = nil; webView.reload() }

  /// "localhost:3000", "127.0.0.1:5173/x" and LAN hosts get http; anything else
  /// without a scheme gets https; text with spaces is treated as a search.
  static func url(from text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
       ["http", "https", "file"].contains(scheme) {
      return url
    }
    if trimmed.contains(" ") || !trimmed.contains(where: { $0 == "." || $0 == ":" }) {
      let query = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
      return URL(string: "https://duckduckgo.com/?q=\(query)")
    }
    let host = trimmed.split(separator: "/").first.map(String.init)?.split(separator: ":").first.map(String.init) ?? ""
    let isLocal = host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".test")
      || host.range(of: #"^(127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)"#, options: .regularExpression) != nil
      || host == "0.0.0.0"
    return URL(string: (isLocal ? "http://" : "https://") + trimmed)
  }

  // MARK: - Sizing

  /// The zoom that shows the preset's CSS viewport inside `available` points.
  /// Capped at 1/backingScale so a big window doesn't upscale past 1 CSS px = 1 video px.
  func zoom(for available: CGSize, backingScale: CGFloat) -> CGFloat {
    let fit = min(available.width / preset.width, available.height / preset.height)
    return max(0.1, min(fit, 1 / max(1, backingScale)))
  }

  /// Video size a recording at this zoom will produce.
  func outputSize(zoom: CGFloat, backingScale: CGFloat) -> CGSize {
    CGSize(width: (preset.width * zoom * backingScale).rounded(), height: (preset.height * zoom * backingScale).rounded())
  }

  // MARK: - Recording

  /// Records only the Studio window, cropped to the page, through Matter's recorder
  /// (pre-record panel: mic, camera, format; stop from the panel or menu bar).
  func startRecording(window: NSWindow) {
    guard !isRecording, let screen = window.screen else { return }
    let pageRectInWindow = webView.convert(webView.bounds, to: nil)
    let pageRect = window.convertToScreen(pageRectInWindow)
    let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
      ?? CGMainDisplayID()
    // CoreGraphics window frames are top-left based.
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
    let cgFrame = CGRect(
      x: window.frame.minX, y: primaryHeight - window.frame.maxY,
      width: window.frame.width, height: window.frame.height
    )
    let target = WindowCaptureTarget(
      windowID: CGWindowID(window.windowNumber),
      frame: cgFrame,
      displayID: displayID,
      title: window.title,
      bundleIdentifier: Bundle.main.bundleIdentifier,
      ownerPID: ProcessInfo.processInfo.processIdentifier
    )

    isRecording = true
    window.isMovable = false
    window.styleMask.remove(.resizable)
    RecordingCoordinator.shared.showToolbar(
      for: pageRect,
      captureMode: .application,
      windowTarget: target,
      onSessionEnded: { [weak self, weak window] in
        self?.isRecording = false
        window?.isMovable = true
        window?.styleMask.insert(.resizable)
      }
    )
  }

  // MARK: - WKNavigationDelegate

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    report(error)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    report(error)
  }

  private func report(_ error: Error) {
    let nsError = error as NSError
    guard nsError.code != NSURLErrorCancelled else { return }
    if nsError.code == NSURLErrorCannotConnectToHost, currentURL?.host == "localhost" || addressText.contains("localhost") {
      loadError = "Nothing is running at \(addressText). Start your dev server, then reload."
    } else {
      loadError = nsError.localizedDescription
    }
  }
}
