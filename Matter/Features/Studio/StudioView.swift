//
//  StudioView.swift
//  Matter
//
//  Browser Studio chrome in Umbra: a black room, glass pill controls, the
//  page as the only bright thing. Top bar: navigation, address, 16:9 preset,
//  the video size a recording will have, and Record.
//

import SwiftUI
import WebKit

private enum Umbra {
  static let canvas = Color.black
  static let page = Color(red: 0.039, green: 0.039, blue: 0.039)
  static let hairline = Color.white.opacity(0.10)
  static let control = Color.white.opacity(0.15)
  static let glass = Color.black.opacity(0.4)
  static let ink = Color.white
  static let ink60 = Color.white.opacity(0.6)
  static let ink40 = Color.white.opacity(0.4)
  static let accent = Color(red: 0.176, green: 0.545, blue: 1.0)
  static let mono = Font.system(size: 11, design: .monospaced)
}

struct StudioView: View {
  @ObservedObject var state: StudioState
  var window: () -> NSWindow?

  @Environment(\.displayScale) private var displayScale
  @FocusState private var addressFocused: Bool
  @State private var stageSize: CGSize = .zero

  var body: some View {
    VStack(spacing: 0) {
      topBar
      Rectangle().fill(Umbra.hairline).frame(height: 1)
      stage
      footer
    }
    .background(Umbra.page)
    .preferredColorScheme(.dark)
  }

  // MARK: - Top bar

  private var topBar: some View {
    HStack(spacing: 8) {
      pillButton("chevron.left", help: "Back", action: state.back).disabled(!state.canGoBack)
      pillButton("chevron.right", help: "Forward", action: state.forward).disabled(!state.canGoForward)
      pillButton(state.isLoading ? "xmark" : "arrow.clockwise", help: "Reload (⌘R)") {
        state.isLoading ? state.webView.stopLoading() : state.reload()
      }
      .keyboardShortcut("r", modifiers: .command)

      HStack(spacing: 6) {
        Image(systemName: state.currentURL?.scheme == "https" ? "lock.fill" : "globe")
          .font(.system(size: 10))
          .foregroundStyle(Umbra.ink40)
        TextField("localhost:3000 or any URL", text: $state.addressText)
          .textFieldStyle(.plain)
          .font(.system(size: 12.5))
          .foregroundStyle(Umbra.ink)
          .focused($addressFocused)
          .onSubmit { state.go(); addressFocused = false }
      }
      .padding(.horizontal, 12)
      .frame(height: 30)
      .background(Capsule().fill(Umbra.glass))
      .overlay(Capsule().strokeBorder(addressFocused ? Umbra.accent : Umbra.control))
      .frame(minWidth: 220, maxWidth: .infinity)

      Button("") { addressFocused = true }.keyboardShortcut("l", modifiers: .command).hidden().frame(width: 0)

      presetPicker

      Text(verbatim: "REC \(Int(output.width))×\(Int(output.height))")
        .font(Umbra.mono)
        .tracking(0.6)
        .foregroundStyle(isFullResolution ? Umbra.ink60 : Color.orange.opacity(0.85))
        .help(isFullResolution
              ? String(describing: "The recording will be \(Int(output.width))×\(Int(output.height)) pixels.")
              : String(describing: "Make the window larger to record at the full \(state.preset.label)."))

      Button {
        if let window = window() { state.startRecording(window: window) }
      } label: {
        HStack(spacing: 6) {
          Circle().fill(Color.red).frame(width: 7, height: 7)
          Text(state.isRecording ? "Recording" : "Record").font(.system(size: 12.5, weight: .medium))
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .foregroundStyle(Color.black)
        .background(Capsule().fill(Color.white))
      }
      .buttonStyle(.plain)
      .disabled(state.isRecording || state.currentURL == nil)
      .opacity(state.isRecording || state.currentURL == nil ? 0.5 : 1)
      .help("Record the page (the pre-record panel lets you add mic, camera, and pick the format)")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }

  private var presetPicker: some View {
    HStack(spacing: 2) {
      ForEach(StudioState.Preset.all) { preset in
        Button {
          state.preset = preset
        } label: {
          Text(preset.label)
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .foregroundStyle(state.preset == preset ? Color.black : Umbra.ink60)
            .background(Capsule().fill(state.preset == preset ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
        .disabled(state.isRecording)
      }
    }
    .padding(3)
    .background(Capsule().fill(Umbra.glass))
    .overlay(Capsule().strokeBorder(Umbra.control))
  }

  private func pillButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .medium))
        .frame(width: 30, height: 30)
        .foregroundStyle(Umbra.ink60)
        .background(Circle().fill(Umbra.glass))
        .overlay(Circle().strokeBorder(Umbra.control))
    }
    .buttonStyle(.plain)
    .help(help)
  }

  // MARK: - Stage

  private var zoom: CGFloat {
    state.zoom(for: CGSize(width: stageSize.width - 48, height: stageSize.height - 48), backingScale: displayScale)
  }

  private var output: CGSize { state.outputSize(zoom: zoom, backingScale: displayScale) }

  private var isFullResolution: Bool { Int(output.width) >= Int(state.preset.width) }

  private var stage: some View {
    GeometryReader { geometry in
      ZStack {
        Umbra.canvas
        StudioWebView(webView: state.webView, zoom: zoom)
          .frame(width: state.preset.width * zoom, height: state.preset.height * zoom)
          .overlay(Rectangle().strokeBorder(state.isRecording ? Color.red.opacity(0.8) : Umbra.hairline, lineWidth: 1).padding(-1))
        if state.currentURL == nil && !state.isLoading {
          emptyState
        }
        if let error = state.loadError {
          Text(error)
            .font(.system(size: 12.5))
            .foregroundStyle(Umbra.ink60)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Capsule().fill(Umbra.glass))
            .overlay(Capsule().strokeBorder(Umbra.control))
            .padding(.top, 18)
            .frame(maxHeight: .infinity, alignment: .top)
        }
      }
      .onAppear { stageSize = geometry.size }
      .onChange(of: geometry.size) { stageSize = $0 }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 10) {
      Text("BROWSER STUDIO")
        .font(Umbra.mono).tracking(1)
        .foregroundStyle(Umbra.ink40)
      Text("Open a page to record")
        .font(.system(size: 22, weight: .medium))
        .foregroundStyle(Umbra.ink)
      Text("Type a URL above — localhost works. The page renders at a real \(state.preset.label) desktop viewport.")
        .font(.system(size: 13))
        .foregroundStyle(Umbra.ink60)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
      if let last = state.lastURL {
        Button {
          state.load(last)
        } label: {
          Text("Reopen \(last.host ?? last.absoluteString)\(last.port.map { ":\($0)" } ?? "")")
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 14).frame(height: 30)
            .foregroundStyle(Umbra.ink)
            .background(Capsule().fill(Umbra.glass))
            .overlay(Capsule().strokeBorder(Umbra.control))
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
      }
    }
  }

  private var footer: some View {
    HStack {
      Text(state.pageTitle.isEmpty ? " " : state.pageTitle)
        .lineLimit(1)
      Spacer()
      Text("⌘L ADDRESS · ⌘R RELOAD · ESC CANCELS BEFORE RECORDING")
    }
    .font(Umbra.mono)
    .foregroundStyle(Umbra.ink40)
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
  }
}

/// Hosts the shared WKWebView; `zoom` keeps the CSS viewport at the preset size.
private struct StudioWebView: NSViewRepresentable {
  let webView: WKWebView
  let zoom: CGFloat

  func makeNSView(context: Context) -> WKWebView { webView }

  func updateNSView(_ view: WKWebView, context: Context) {
    if abs(view.pageZoom - zoom) > 0.0001 { view.pageZoom = zoom }
  }
}
