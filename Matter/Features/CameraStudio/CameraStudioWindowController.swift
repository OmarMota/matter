//
//  CameraStudioWindowController.swift
//  Matter
//
//  The Camera Studio window plus its teleprompter: a floating panel docked
//  right under the camera (top center of the screen), so your eyes stay near
//  the lens while you read. The panel is left out of screen captures and
//  can be dragged anywhere.
//
//  The Wall's Tools rail shows the same view inside the Wall. The camera is
//  on while the view is on screen (or a take is recording), off otherwise.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class CameraStudioWindowController: NSWindowController, NSWindowDelegate, WallInlineTool {
  static let shared = CameraStudioWindowController()

  private let state = CameraStudioState()
  private var prompter: NSPanel?
  private var observers: Set<AnyCancellable> = []
  /// The camera is running (window open or shown in the Wall).
  private var isActive = false
  private var inWall = false

  /// One view, in this window or in the Wall.
  lazy var content: NSView = {
    let view = NSHostingView(rootView: CameraStudioView(state: state))
    view.sizingOptions = []
    return view
  }()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Camera Studio"
    window.backgroundColor = .black
    window.appearance = NSAppearance(named: .darkAqua)
    window.minSize = NSSize(width: 900, height: 560)
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("MatterCameraStudioWindow")
    window.center()
    super.init(window: window)
    window.delegate = self

    // The top bar's Teleprompter button, and Lines/Size setting its height.
    state.$isPrompterVisible.removeDuplicates().dropFirst().sink { [weak self] visible in
      guard let self, self.isActive else { return }
      if visible { self.showPrompter() } else { self.prompter?.orderOut(nil) }
    }.store(in: &observers)
    Publishers.CombineLatest(state.$prompterLines, state.$prompterFontSize).sink { [weak self] lines, size in
      self?.fitPrompter(lines: lines, fontSize: size)
    }.store(in: &observers)
    // A take that ends while Camera Studio is out of sight turns the camera off.
    state.$phase.map { $0 != .idle }.removeDuplicates().dropFirst().sink { [weak self] busy in
      DispatchQueue.main.async {
        WallToolHost.shared.toolWindowsChanged()
        guard let self, !busy, !self.inWall, !self.isInWindow else { return }
        self.deactivate()
      }
    }.store(in: &observers)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    content.isHidden = false
    window?.contentView = content
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    // Studio content is meant to be filmed: keep it in Matter's own recordings.
    if let window { CapturableAppWindows.register(CGWindowID(window.windowNumber)) }
    activate()
    WallToolHost.shared.toolWindowsChanged()
  }

  private func activate() {
    if state.isPrompterVisible { showPrompter() }
    guard !isActive else { return }
    isActive = true
    Task { await state.activate() }
  }

  private func deactivate() {
    guard isActive else { return }
    isActive = false
    state.deactivate()
    prompter?.orderOut(nil)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if state.isBusy {
      NSSound.beep()
      return false
    }
    return true
  }

  func windowWillClose(_ notification: Notification) {
    guard (notification.object as? NSWindow) === window else { return }
    if let window { CapturableAppWindows.unregister(CGWindowID(window.windowNumber)) }
    window?.contentView = NSView()
    // On the Wall's Camera Studio page the view goes straight back there.
    if !inWall && WallToolHost.shared.pageTool != "camera-studio" { deactivate() }
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
    DispatchQueue.main.async { WallToolHost.shared.toolWindowsChanged() }
  }

  // MARK: - In the Wall

  var isBusy: Bool { state.isBusy }

  func shownInWall() {
    inWall = true
    activate()
  }

  /// Out of sight: the camera goes off, unless a take is recording.
  func hiddenFromWall() {
    inWall = false
    guard !isInWindow, !state.isBusy else { return }
    deactivate()
  }

  private func showPrompter() {
    if prompter == nil {
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 760, height: 240),
        styleMask: [.borderless, .nonactivatingPanel, .resizable],
        backing: .buffered,
        defer: false
      )
      panel.level = .floating
      panel.isFloatingPanel = true
      panel.hidesOnDeactivate = false
      panel.isMovableByWindowBackground = true
      panel.backgroundColor = .clear
      panel.isOpaque = false
      panel.hasShadow = true
      panel.sharingType = .none
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.minSize = NSSize(width: 360, height: 90)
      panel.delegate = self
      panel.setFrameAutosaveName("MatterCameraStudioPrompter")
      panel.contentView = NSHostingView(rootView: TeleprompterView(state: state) { [weak self] in self?.prompter })
      if !panel.setFrameUsingName("MatterCameraStudioPrompter") {
        let screen = window?.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
          panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.maxY - panel.frame.height - 8))
        }
      }
      prompter = panel
      fitPrompter(lines: state.prompterLines, fontSize: state.prompterFontSize)
    }
    prompter?.orderFrontRegardless()
  }

  /// Height from the number of lines, keeping the top edge where it is.
  private func fitPrompter(lines: Double, fontSize: Double) {
    guard let panel = prompter, !panel.inLiveResize else { return }
    let height = CameraStudioState.prompterHeight(lines: lines, fontSize: fontSize)
    var frame = panel.frame
    guard abs(frame.height - height) > 1 else { return }
    frame.origin.y = frame.maxY - height
    frame.size.height = height
    panel.setFrame(frame, display: true, animate: false)
  }

  /// Resizing the panel by hand sets the number of lines.
  func windowDidResize(_ notification: Notification) {
    guard let panel = prompter, notification.object as? NSPanel === panel, panel.inLiveResize else { return }
    state.prompterLines = CameraStudioState.prompterLines(height: panel.frame.height, fontSize: state.prompterFontSize)
  }
}

// MARK: - Teleprompter

/// The current section's copy, scrolling up past a reading line a third of
/// the way down. During the countdown it shows the number instead.
private struct TeleprompterView: View {
  @ObservedObject var state: CameraStudioState
  let panel: () -> NSWindow?
  @State private var hovering = false

  var body: some View {
    GeometryReader { geometry in
      let readingLine = geometry.size.height * 0.33
      ZStack(alignment: .top) {
        Color.black.opacity(0.88)

        if let section = state.currentSection {
          Text(section.text.isEmpty ? "Write the copy for “\(section.title)” in Camera Studio." : section.text)
            .font(.system(size: state.prompterFontSize, weight: .medium))
            .lineSpacing(state.prompterFontSize * 0.35)
            .foregroundStyle(section.text.isEmpty ? Color.white.opacity(0.4) : Color.white)
            .multilineTextAlignment(.center)
            .frame(width: geometry.size.width - 64)
            .fixedSize(horizontal: false, vertical: true)
            .offset(y: readingLine - state.prompterFontSize * 0.6 - state.prompterOffset)
        }

        // Fade the text out at the top and the bottom edge.
        VStack(spacing: 0) {
          LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: readingLine * 0.8)
          Spacer()
          LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom).frame(height: 40)
        }
        .allowsHitTesting(false)

        Rectangle()
          .fill(Color(red: 0.176, green: 0.545, blue: 1.0).opacity(0.5))
          .frame(width: 3, height: state.prompterFontSize * 1.2)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 14)
          .offset(y: readingLine - state.prompterFontSize * 0.6)

        header

        if hovering && !isRecording {
          controls.frame(maxHeight: .infinity, alignment: .bottom)
        }
        ResizeGrip(window: panel) { height in
          state.prompterLines = CameraStudioState.prompterLines(height: height, fontSize: state.prompterFontSize)
        }
        .frame(width: 22, height: 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .opacity(hovering ? 1 : 0)

        if case .countdown(let n) = state.phase {
          Text("\(n)")
            .font(.system(size: 120, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.85))
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 18))
      .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(isRecording ? Color.red.opacity(0.7) : Color.white.opacity(0.12)))
      .onHover { hovering = $0 }
    }
  }

  /// Text size, lines and speed right on the prompter, while the pointer
  /// is over it (never while recording).
  private var controls: some View {
    HStack(spacing: 6) {
      MatterSlider(label: "Size", value: $state.prompterFontSize, range: 18...56, height: 26)
      MatterSlider(label: "Lines", value: $state.prompterLines, range: 2...12, height: 26)
      MatterSlider(label: "Speed", value: $state.prompterSpeed, range: 10...140, height: 26)
    }
    .padding(.horizontal, 12)
    .padding(.trailing, 18)
    .padding(.bottom, 8)
    .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
  }

  private var isRecording: Bool {
    if case .recording = state.phase { return true }
    return false
  }

  private var header: some View {
    HStack(spacing: 6) {
      if isRecording { Circle().fill(Color.red).frame(width: 6, height: 6) }
      Text(state.currentSection.map { "\($0.id.uppercased()) · \($0.title.uppercased())" } ?? "TELEPROMPTER")
      Spacer()
      if state.prompterPaused { Text("PAUSED") }
      MicWaveform(levels: state.levelHistory, color: state.micStatus == .clipping ? .red : Color.white.opacity(0.6))
    }
    .font(.system(size: 10, design: .monospaced))
    .tracking(0.8)
    .foregroundStyle(Color.white.opacity(0.45))
    .padding(.horizontal, 16)
    .padding(.top, 10)
  }
}

/// A corner grip that resizes the borderless teleprompter panel, keeping its
/// top-left corner in place; reports the new height when you let go.
private struct ResizeGrip: NSViewRepresentable {
  let window: () -> NSWindow?
  let onEnd: (CGFloat) -> Void

  func makeNSView(context: Context) -> GripView {
    let view = GripView()
    view.window_ = window
    view.onEnd = onEnd
    return view
  }

  func updateNSView(_ view: GripView, context: Context) {
    view.window_ = window
    view.onEnd = onEnd
  }

  final class GripView: NSView {
    var window_: () -> NSWindow? = { nil }
    var onEnd: (CGFloat) -> Void = { _ in }
    private var start: (mouse: NSPoint, frame: NSRect)?

    override func draw(_ dirtyRect: NSRect) {
      NSColor.white.withAlphaComponent(0.45).setStroke()
      for i in 0..<3 {
        let path = NSBezierPath()
        let inset = CGFloat(5 + i * 4)
        path.move(to: NSPoint(x: bounds.maxX - inset, y: 4))
        path.line(to: NSPoint(x: bounds.maxX - 4, y: inset))
        path.lineWidth = 1.2
        path.stroke()
      }
    }

    override func resetCursorRects() {
      addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
      guard let window = window_() else { return }
      start = (NSEvent.mouseLocation, window.frame)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let window = window_(), let start else { return }
      let now = NSEvent.mouseLocation
      let width = max(window.minSize.width, start.frame.width + now.x - start.mouse.x)
      let height = max(window.minSize.height, start.frame.height - (now.y - start.mouse.y))
      window.setFrame(NSRect(x: start.frame.minX, y: start.frame.maxY - height, width: width, height: height), display: true)
    }

    override func mouseUp(with event: NSEvent) {
      guard let window = window_(), start != nil else { return }
      start = nil
      onEnd(window.frame.height)
    }

    override var mouseDownCanMoveWindow: Bool { false }
  }
}
