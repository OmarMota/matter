//
//  MatterSetupWindow.swift
//  Matter
//
//  First-run setup, for anyone who gets Matter as a zip: what it is, the
//  system permissions it needs (live status, one click to the right pane in
//  System Settings), the on-device AI models (optional, downloaded once), and
//  a first dictation. Shown at launch until finished; reopened from the Wall.
//

import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class MatterSetupWindowController: NSWindowController, NSWindowDelegate {
  static let shared = MatterSetupWindowController()
  static let completedKey = "setup.completed"
  static let stepKey = "setup.step"

  private let model = MatterSetupModel()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 700, height: 580),
      styleMask: [.titled, .closable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isMovableByWindowBackground = true
    window.backgroundColor = NSColor(red: 0.04, green: 0.04, blue: 0.04, alpha: 1)
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.center()
    super.init(window: window)
    window.delegate = self
    window.contentView = NSHostingView(rootView: MatterSetupView(model: model) { [weak self] in self?.finish() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// At launch: only when setup was never finished and something essential
  /// is still missing (a Mac already set up never sees it).
  func showIfNeeded() {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: Self.completedKey) else { return }
    if model.essentialsReady {
      defaults.set(true, forKey: Self.completedKey)
      return
    }
    show()
  }

  func show() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    model.start()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }

  private func finish() {
    UserDefaults.standard.set(true, forKey: Self.completedKey)
    UserDefaults.standard.removeObject(forKey: Self.stepKey)
    close()
    BaseWindowController.shared.show()
  }

  func windowWillClose(_ notification: Notification) {
    model.stop()
  }
}

// MARK: - Model

@MainActor
final class MatterSetupModel: ObservableObject {
  enum Step: Int, CaseIterable {
    case welcome, permissions, models, tryIt, done
  }

  enum Grant { case granted, missing, denied }

  @Published var step: Step = Step(rawValue: UserDefaults.standard.integer(forKey: MatterSetupWindowController.stepKey)) ?? .welcome {
    didSet { UserDefaults.standard.set(step.rawValue, forKey: MatterSetupWindowController.stepKey) }
  }
  @Published private(set) var screen: Grant = .missing
  @Published private(set) var accessibility: Grant = .missing
  @Published private(set) var microphone: Grant = .missing
  @Published private(set) var camera: Grant = .missing
  @Published private(set) var speech: String = ""
  @Published private(set) var speechReady = false
  @Published private(set) var speechProgress: Double?
  @Published private(set) var polish: String = ""
  @Published private(set) var polishReady = false
  @Published private(set) var polishProgress: Double?
  @Published private(set) var vision: String = ""
  @Published private(set) var visionReady = false
  @Published private(set) var visionProgress: Double?
  @Published private(set) var lastDictation: String?
  @Published var screenAskedOnce = false

  private var timer: Timer?
  private var dictationsAtTry = 0

  var essentialsReady: Bool {
    refresh()
    // Downloaded counts: at launch the model is still loading.
    return screen == .granted && accessibility == .granted && microphone == .granted
      && DictationTranscriber.isModelDownloaded
  }

  func start() {
    refresh()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  func enterTry() {
    dictationsAtTry = DictationController.shared.history.entries.count
    lastDictation = nil
  }

  func refresh() {
    screen = CGPreflightScreenCaptureAccess() ? .granted : .missing
    accessibility = AXIsProcessTrusted() ? .granted : .missing
    microphone = Self.grant(AVCaptureDevice.authorizationStatus(for: .audio))
    camera = Self.grant(AVCaptureDevice.authorizationStatus(for: .video))

    switch DictationController.shared.modelState {
    case .ready: speech = "Ready"; speechReady = true; speechProgress = nil
    case .downloading(let p): speech = "Downloading… \(Int(p * 100))%"; speechReady = false; speechProgress = p
    case .loading: speech = "Preparing for this Mac…"; speechReady = false; speechProgress = nil
    case .failed(let message): speech = message; speechReady = false; speechProgress = nil
    case .notInstalled: speech = "630 MB"; speechReady = false; speechProgress = nil
    }
    switch DictationTextModel.shared.state {
    case .installed: polish = "Ready"; polishReady = true; polishProgress = nil
    case .downloading(let p): polish = "Downloading… \(Int(p * 100))%"; polishReady = false; polishProgress = p
    case .failed(let message): polish = message; polishReady = false; polishProgress = nil
    case .notInstalled: polish = "2.1 GB"; polishReady = false; polishProgress = nil
    }
    let ai = AIModelManager.shared
    if let p = ai.downloadProgress {
      vision = "Downloading… \(Int(p * 100))%"; visionReady = false; visionProgress = p
    } else if ai.isModelPresent {
      vision = "Ready"; visionReady = true; visionProgress = nil
    } else {
      vision = ai.downloadError ?? "3 GB"; visionReady = false; visionProgress = nil
    }

    let entries = DictationController.shared.history.entries
    if step == .tryIt, entries.count > dictationsAtTry { lastDictation = entries.first?.text }
  }

  private static func grant(_ status: AVAuthorizationStatus) -> Grant {
    switch status {
    case .authorized: return .granted
    case .notDetermined: return .missing
    default: return .denied
    }
  }

  // MARK: Actions

  func requestScreen() {
    screenAskedOnce = true
    if !CGRequestScreenCaptureAccess() {
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
  }

  func requestAccessibility() {
    DictationController.shared.requestAccessibility()
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
  }

  func request(_ media: AVMediaType) {
    let status = AVCaptureDevice.authorizationStatus(for: media)
    if status == .notDetermined {
      AVCaptureDevice.requestAccess(for: media) { _ in }
    } else {
      let pane = media == .audio ? "Privacy_Microphone" : "Privacy_Camera"
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
  }

  /// Screen Recording only takes effect after a relaunch.
  func relaunch() {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }

  func installSpeech() { DictationController.shared.prepare() }
  func installPolish() { DictationTextModel.shared.install() }
  func installVision() {
    if !AIModelManager.shared.isEnabled { AIModelManager.shared.isEnabled = true }
    AIModelManager.shared.install()
  }
}

// MARK: - View

private let accent = Color(red: 0.18, green: 0.55, blue: 1)

private struct SetupPill: ButtonStyle {
  var primary = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12.5, weight: .medium))
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .foregroundStyle(primary ? Color.black : Color.white.opacity(0.9))
      .background(Capsule().fill(primary ? Color.white : Color.black.opacity(0.4)))
      .overlay(Capsule().strokeBorder(primary ? Color.white : Color.white.opacity(0.15)))
      .opacity(configuration.isPressed ? 0.8 : 1)
  }
}

struct MatterSetupView: View {
  @ObservedObject var model: MatterSetupModel
  var onFinish: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Group {
        switch model.step {
        case .welcome: welcome
        case .permissions: permissions
        case .models: models
        case .tryIt: tryIt
        case .done: done
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      footer
    }
    .padding(.horizontal, 36)
    .padding(.top, 40)
    .padding(.bottom, 24)
    .foregroundStyle(.white)
    .frame(width: 700, height: 580)
    .background(Color(red: 0.04, green: 0.04, blue: 0.04))
  }

  private var header: some View {
    HStack(spacing: 6) {
      ForEach(MatterSetupModel.Step.allCases, id: \.self) { step in
        Capsule()
          .fill(step.rawValue <= model.step.rawValue ? Color.white : Color.white.opacity(0.15))
          .frame(width: step == model.step ? 22 : 8, height: 4)
      }
      Spacer()
      Text("SETUP · \(model.step.rawValue + 1) OF \(MatterSetupModel.Step.allCases.count)")
        .font(.system(size: 10.5, design: .monospaced))
        .tracking(0.8)
        .foregroundStyle(.white.opacity(0.4))
    }
    .padding(.bottom, 30)
    .animation(.easeOut(duration: 0.2), value: model.step)
  }

  private func title(_ eyebrow: String, _ text: String, _ note: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(eyebrow.uppercased())
        .font(.system(size: 10.5, design: .monospaced)).tracking(0.8)
        .foregroundStyle(.white.opacity(0.5))
      Text(text)
        .font(.system(size: 30, weight: .medium)).tracking(-0.6)
      Text(note)
        .font(.system(size: 14))
        .foregroundStyle(.white.opacity(0.6))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 520, alignment: .leading)
    }
    .padding(.bottom, 24)
  }

  // MARK: Steps

  private var welcome: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("Welcome", "Matter", "Captures, recordings and everything you save, in one visual library — plus dictation in any app. It all runs on this Mac.")
      VStack(alignment: .leading, spacing: 14) {
        feature("camera.viewfinder", "Capture and record", "Screenshots, scrolling captures, screen recordings, annotations.")
        feature("square.grid.2x2", "The Base", "A library for images, videos, links and documents, described by on-device AI.")
        feature("mic", "Voice", "Hold Ctrl anywhere and talk. Your words, cleaned up in your style, typed where you are.")
        feature("lock", "Private by design", "No account, no cloud. Models are downloaded once, then nothing leaves your Mac.")
      }
    }
  }

  private func feature(_ symbol: String, _ name: String, _ note: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: symbol)
        .font(.system(size: 14))
        .frame(width: 34, height: 34)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.system(size: 14, weight: .medium))
        Text(note).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55))
      }
    }
  }

  private var permissions: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("Permissions", "Let Matter see, hear and type", "macOS asks for each one separately. Click Allow, switch Matter on in the pane that opens, then come back — this page updates by itself.")
      VStack(spacing: 0) {
        permissionRow("rectangle.dashed", "Screen Recording", "Screenshots and recordings", model.screen, action: model.requestScreen)
        if model.screen != .granted && model.screenAskedOnce {
          HStack {
            Text("Switched it on? macOS applies it after Matter restarts.")
              .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
            Spacer()
            Button("Restart Matter", action: model.relaunch).buttonStyle(SetupPill())
          }
          .padding(.horizontal, 16).padding(.bottom, 12)
        }
        divider
        permissionRow("accessibility", "Accessibility", "Hear Ctrl, paste dictation, capture shortcuts", model.accessibility, action: model.requestAccessibility)
        divider
        permissionRow("mic", "Microphone", "Dictation and voice-overs", model.microphone) { model.request(.audio) }
        divider
        permissionRow("video", "Camera", "Optional — camera bubble in recordings", model.camera) { model.request(.video) }
      }
      .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.02, green: 0.02, blue: 0.02)))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1)))
    }
  }

  private var divider: some View {
    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
  }

  private func permissionRow(_ symbol: String, _ name: String, _ note: String, _ grant: MatterSetupModel.Grant, action: @escaping () -> Void) -> some View {
    HStack(spacing: 14) {
      Image(systemName: symbol).font(.system(size: 14)).frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.system(size: 13.5, weight: .medium))
        Text(note).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
      }
      Spacer()
      switch grant {
      case .granted:
        Label("Allowed", systemImage: "checkmark")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(accent)
      case .missing:
        Button("Allow", action: action).buttonStyle(SetupPill(primary: true))
      case .denied:
        Button("Open Settings", action: action).buttonStyle(SetupPill())
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 13)
  }

  private var models: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("On-device AI", "Download the models", "Each one is optional and downloads once from Hugging Face. After that Matter works offline. Apple Silicon with 16 GB of memory is recommended for the two larger ones.")
      VStack(spacing: 0) {
        modelRow("waveform", "Speech", "Whisper large-v3 turbo — dictation in Italian and English", model.speech, model.speechReady, model.speechProgress, action: model.installSpeech)
        divider
        modelRow("text.badge.checkmark", "Writing polish", "Qwen3 4B — fixes dictation in your style", model.polish, model.polishReady, model.polishProgress, action: model.installPolish)
        divider
        modelRow("eye", "Image understanding", "Qwen3-VL 4B — titles, tags and text for the Base", model.vision, model.visionReady, model.visionProgress, action: model.installVision)
      }
      .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.02, green: 0.02, blue: 0.02)))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1)))
      Text("Downloads continue in the background if you move on.")
        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
        .padding(.top, 12)
    }
  }

  private func modelRow(_ symbol: String, _ name: String, _ note: String, _ status: String, _ ready: Bool, _ progress: Double?, action: @escaping () -> Void) -> some View {
    VStack(spacing: 8) {
      HStack(spacing: 14) {
        Image(systemName: symbol).font(.system(size: 14)).frame(width: 22)
        VStack(alignment: .leading, spacing: 2) {
          Text(name).font(.system(size: 13.5, weight: .medium))
          Text(note).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
        }
        Spacer()
        if ready {
          Label("Ready", systemImage: "checkmark").font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
        } else if progress != nil || status.hasPrefix("Preparing") {
          Text(status).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.6))
        } else {
          HStack(spacing: 10) {
            Text(status).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
            Button("Download", action: action).buttonStyle(SetupPill(primary: true))
          }
        }
      }
      if let progress {
        GeometryReader { geo in
          ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.12))
            Capsule().fill(Color.white).frame(width: geo.size.width * progress)
          }
        }
        .frame(height: 2)
        .padding(.leading, 36)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 13)
  }

  private var tryIt: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("Try it", "Hold Ctrl and talk", "Click in the box below, hold the Control key, say a sentence and let go. Double-tap Ctrl to keep listening hands-free; tap it again to stop.")
      if !model.speechReady {
        Text("The speech model isn't ready yet — go back one step to download it, or finish and try later.")
          .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
      } else {
        TryField()
          .frame(height: 120)
        if let text = model.lastDictation {
          Label("Dictated: \(text)", systemImage: "checkmark")
            .font(.system(size: 12.5)).foregroundStyle(accent)
            .padding(.top, 12)
            .lineLimit(2)
        }
      }
    }
    .onAppear { model.enterTry() }
  }

  private var done: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("All set", "Matter is ready", "Find it in the menu bar and the Dock. The Wall is your library; Voice keeps every dictation. You can reopen this setup from the Wall's ··· menu.")
      VStack(alignment: .leading, spacing: 10) {
        shortcut("Ctrl", "Hold to dictate · double-tap for hands-free")
        shortcut("⌘V", "Paste into the Base · copy anything first")
        shortcut("Menu bar", "Capture, record and every tool")
      }
    }
  }

  private func shortcut(_ key: String, _ note: String) -> some View {
    HStack(spacing: 12) {
      Text(key)
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.2)))
      Text(note).font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
    }
  }

  // MARK: Footer

  private var footer: some View {
    HStack {
      if model.step != .welcome {
        Button("Back") { model.step = MatterSetupModel.Step(rawValue: model.step.rawValue - 1) ?? .welcome }
          .buttonStyle(SetupPill())
      }
      Spacer()
      if model.step == .done {
        Button("Open Matter", action: onFinish).buttonStyle(SetupPill(primary: true))
      } else {
        if model.step == .permissions || model.step == .models || model.step == .tryIt {
          Button("Skip for now") { advance() }
            .buttonStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(.white.opacity(0.5))
            .padding(.trailing, 10)
        }
        Button(model.step == .welcome ? "Get started" : "Continue") { advance() }
          .buttonStyle(SetupPill(primary: true))
      }
    }
  }

  private func advance() {
    model.step = MatterSetupModel.Step(rawValue: model.step.rawValue + 1) ?? .done
  }
}

/// A plain text box to dictate into during setup.
private struct TryField: NSViewRepresentable {
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    if let text = scroll.documentView as? NSTextView {
      text.font = .systemFont(ofSize: 14)
      text.textColor = .white
      text.insertionPointColor = .white
      text.backgroundColor = NSColor(white: 1, alpha: 0.04)
      text.drawsBackground = true
      text.textContainerInset = NSSize(width: 10, height: 10)
      text.isRichText = false
    }
    scroll.wantsLayer = true
    scroll.layer?.cornerRadius = 12
    scroll.layer?.borderWidth = 1
    scroll.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
    return scroll
  }

  func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
