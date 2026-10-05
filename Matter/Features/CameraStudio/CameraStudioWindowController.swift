//
//  CameraStudioWindowController.swift
//  Matter
//
//  The Camera Studio window plus its teleprompter: a floating panel docked
//  right under the camera (top center of the screen), so your eyes stay near
//  the lens while you read. The panel is left out of screen captures and
//  can be dragged anywhere.
//

import AppKit
import SwiftUI

@MainActor
final class CameraStudioWindowController: NSWindowController, NSWindowDelegate {
  static let shared = CameraStudioWindowController()

  private let state = CameraStudioState()
  private var prompter: NSPanel?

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
    window.contentView = NSHostingView(rootView: CameraStudioView(state: state))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    // Studio content is meant to be filmed: keep it in Matter's own recordings.
    if let window { CapturableAppWindows.register(CGWindowID(window.windowNumber)) }
    showPrompter()
    Task { await state.activate() }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if state.isBusy {
      NSSound.beep()
      return false
    }
    return true
  }

  func windowWillClose(_ notification: Notification) {
    if let window { CapturableAppWindows.unregister(CGWindowID(window.windowNumber)) }
    state.deactivate()
    prompter?.orderOut(nil)
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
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
      panel.minSize = NSSize(width: 420, height: 140)
      panel.setFrameAutosaveName("MatterCameraStudioPrompter")
      panel.contentView = NSHostingView(rootView: TeleprompterView(state: state))
      if !panel.setFrameUsingName("MatterCameraStudioPrompter") {
        let screen = window?.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
          panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.maxY - panel.frame.height - 8))
        }
      }
      prompter = panel
    }
    prompter?.orderFrontRegardless()
  }
}

// MARK: - Teleprompter

/// The current section's copy, scrolling up past a reading line a third of
/// the way down. During the countdown it shows the number instead.
private struct TeleprompterView: View {
  @ObservedObject var state: CameraStudioState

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
    }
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
