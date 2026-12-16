//
//  CameraStudioView.swift
//  Matter
//
//  Camera Studio chrome in Umbra. Top bar: project, format, background and
//  teleprompter on the left; camera, mic and Record on the right. Left: the preview, already cropped and with the
//  background, i.e. exactly the take. Right: the copy as sections, each with
//  its takes.
//

import AVFoundation
import SwiftUI

private enum Umbra {
  static let canvas = Color.black
  static let page = Color(red: 0.039, green: 0.039, blue: 0.039)
  static let hairline = Color.white.opacity(0.10)
  static let control = Color.white.opacity(0.15)
  static let glass = Color.black.opacity(0.4)
  static let fill = Color.white.opacity(0.05)
  static let ink = Color.white
  static let ink60 = Color.white.opacity(0.6)
  static let ink40 = Color.white.opacity(0.4)
  static let accent = Color(red: 0.176, green: 0.545, blue: 1.0)
  static let mono = Font.system(size: 11, design: .monospaced)
}

struct CameraStudioView: View {
  @ObservedObject var state: CameraStudioState

  var body: some View {
    VStack(spacing: 0) {
      topBar
      Rectangle().fill(Umbra.hairline).frame(height: 1)
      HStack(spacing: 0) {
        stage
        Rectangle().fill(Umbra.hairline).frame(width: 1)
        sidebar.frame(width: 360)
      }
      Rectangle().fill(Umbra.hairline).frame(height: 1)
      footer
    }
    .background(Umbra.page)
    .preferredColorScheme(.dark)
    .background(shortcuts)
  }

  // MARK: - Top bar

  private var topBar: some View {
    HStack(spacing: 8) {
      projectMenu
      formatPicker
      backgroundButton
      prompterButton
      Spacer(minLength: 8)
      deviceMenu(
        title: state.cameras.first { $0.id == state.cameraID }?.displayName ?? "Camera",
        items: state.cameras.map { ($0.id, $0.displayName) },
        selection: $state.cameraID
      ) {
        StatusDot(color: state.cameraFPS > 0 ? .green : .red, pulsing: state.cameraFPS > 0)
        Image(systemName: "video").font(.system(size: 11)).foregroundStyle(Umbra.ink40)
      }
      .help(state.cameraFPS > 0 ? "Camera live · \(state.cameraFPS) fps" : "No picture from this camera")
      deviceMenu(
        title: state.microphones.first { $0.id == state.microphoneID }?.displayName ?? "Microphone",
        items: state.microphones.map { ($0.id, $0.displayName) },
        selection: $state.microphoneID
      ) {
        StatusDot(color: micColor, pulsing: state.micStatus == .voice)
        MicWaveform(levels: state.levelHistory, color: state.micStatus == .clipping ? .red : Umbra.accent)
      }
      .help(micHelp)
      recordButton
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }

  private var projectMenu: some View {
    Menu {
      if state.hasVideoProducer {
        Button("New Project…") { promptNewProject() }
        if !state.projects.isEmpty {
          Divider()
          ForEach(state.projects, id: \.self) { url in
            Button(url.lastPathComponent) { state.openProject(url) }
          }
        }
        Divider()
        Button("Show in Finder") { state.revealProject() }.disabled(state.store == nil)
        Button("Open in Video Producer") { state.openInVideoProducer() }.disabled(state.store == nil)
        Divider()
      }
      Button(state.hasVideoProducer ? "Change Video Producer Folder…" : "Choose Video Producer Folder…") {
        state.chooseVideoProducer()
      }
    } label: {
      pillLabel(symbol: "folder", text: state.document?.title ?? "No project")
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(state.isBusy)
    .onAppear { state.refreshProjects() }
  }

  private var formatPicker: some View {
    HStack(spacing: 2) {
      ForEach(CameraStudioFormat.allCases) { format in
        let selected = (state.document?.format ?? .portrait) == format
        Button { state.setFormat(format) } label: {
          Text(format.rawValue)
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .foregroundStyle(selected ? Color.black : Umbra.ink60)
            .background(Capsule().fill(selected ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
      }
    }
    .padding(3)
    .background(Capsule().fill(Umbra.glass))
    .overlay(Capsule().strokeBorder(Umbra.control))
    .disabled(!state.canChangeFormat || state.isBusy || state.document == nil)
    .opacity(state.canChangeFormat ? 1 : 0.5)
    .help(state.canChangeFormat ? "Video format" : "The format is fixed once a section has takes")
  }

  private var micColor: Color {
    switch state.micStatus {
    case .silent: Umbra.ink40
    case .voice: .green
    case .clipping: .red
    }
  }

  private var micHelp: String {
    switch state.micStatus {
    case .silent: "Listening — speak and the wave should move"
    case .voice: "Hearing you"
    case .clipping: "Too loud: the mic is clipping. Move back or lower the input level."
    }
  }

  private func deviceMenu<Accessory: View>(
    title: String,
    items: [(String, String)],
    selection: Binding<String>,
    @ViewBuilder accessory: () -> Accessory
  ) -> some View {
    // A Menu label on macOS keeps only text and an icon, so the live
    // indicators sit beside the menu inside the same pill.
    HStack(spacing: 6) {
      accessory()
      Menu {
        ForEach(items, id: \.0) { id, name in
          Button {
            selection.wrappedValue = id
          } label: {
            if id == selection.wrappedValue { Label(name, systemImage: "checkmark") } else { Text(name) }
          }
        }
      } label: {
        Text(title).font(.system(size: 12.5)).foregroundStyle(Umbra.ink).lineLimit(1)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .frame(maxWidth: 170, alignment: .leading)
      .clipped()
    }
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background(Capsule().fill(Umbra.glass))
    .overlay(Capsule().strokeBorder(Umbra.control))
    .disabled(state.isBusy)
  }

  @State private var showsBackground = false

  /// Background and cutout live in a popover: modes, blur amount, the color
  /// picker, image or video.
  private var backgroundButton: some View {
    Button { showsBackground.toggle() } label: {
      HStack(spacing: 6) {
        if state.backgroundMode == .color {
          Circle().fill(CameraStudioColor.color(state.backgroundHex)).frame(width: 12, height: 12)
            .overlay(Circle().strokeBorder(Umbra.control))
        } else {
          Image(systemName: "person.crop.rectangle").font(.system(size: 11)).foregroundStyle(Umbra.ink40)
        }
        Text("Background: \(state.backgroundMode.label)").font(.system(size: 12.5)).foregroundStyle(Umbra.ink).lineLimit(1)
      }
      .padding(.horizontal, 12)
      .frame(height: 30)
      .background(Capsule().fill(Umbra.glass))
      .overlay(Capsule().strokeBorder(showsBackground ? Umbra.ink40 : Umbra.control))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .popover(isPresented: $showsBackground, arrowEdge: .bottom) {
      CameraStudioBackgroundPanel(state: state)
    }
  }

  /// Shows or hides the floating teleprompter.
  private var prompterButton: some View {
    Button { state.isPrompterVisible.toggle() } label: {
      HStack(spacing: 6) {
        Image(systemName: "text.alignleft").font(.system(size: 11))
          .foregroundStyle(state.isPrompterVisible ? Umbra.accent : Umbra.ink40)
        Text("Teleprompter").font(.system(size: 12.5)).foregroundStyle(Umbra.ink).lineLimit(1)
      }
      .padding(.horizontal, 12)
      .frame(height: 30)
      .background(Capsule().fill(Umbra.glass))
      .overlay(Capsule().strokeBorder(state.isPrompterVisible ? Umbra.accent.opacity(0.6) : Umbra.control))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .help(state.isPrompterVisible ? "Hide the teleprompter" : "Show the teleprompter")
  }

  private var recordButton: some View {
    Button { state.toggleRecording() } label: {
      HStack(spacing: 6) {
        Circle().fill(Color.red).frame(width: 7, height: 7)
        Text(recordTitle).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
      }
      .padding(.horizontal, 14)
      .frame(height: 30)
      .foregroundStyle(isRecording ? Color.white : Color.black)
      .background(Capsule().fill(isRecording ? Color.red : Color.white))
    }
    .buttonStyle(.plain)
    .disabled(state.document == nil || state.phase == .saving)
    .opacity(state.document == nil ? 0.5 : 1)
    .help("Record this section (⌘R). Esc cancels.")
  }

  private var isRecording: Bool {
    if case .recording = state.phase { return true }
    return false
  }

  private var recordTitle: String {
    switch state.phase {
    case .idle: "Record"
    case .countdown(let n): "\(n)…"
    case .recording: "Stop"
    case .saving: "Saving…"
    }
  }

  private func pillLabel(symbol: String, text: String) -> some View {
    HStack(spacing: 6) {
      Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Umbra.ink40)
      Text(text).font(.system(size: 12.5)).foregroundStyle(Umbra.ink).lineLimit(1)
    }
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background(Capsule().fill(Umbra.glass))
    .overlay(Capsule().strokeBorder(Umbra.control))
    .contentShape(Capsule())
  }

  // MARK: - Stage

  private var stage: some View {
    GeometryReader { geometry in
      let format = state.document?.format ?? .portrait
      let available = CGSize(width: geometry.size.width - 32, height: geometry.size.height - 32)
      let scale = min(available.width / format.size.width, available.height / format.size.height)
      let frame = CGSize(width: format.size.width * scale, height: format.size.height * scale)
      ZStack {
        Umbra.canvas
        CameraStudioPreview(layer: state.capture.previewLayer)
          .scaleEffect(x: state.mirrorPreview ? -1 : 1, y: 1)
          .frame(width: frame.width, height: frame.height)
          .overlay {
            if state.isPickingKeyColor {
              Color.white.opacity(0.001)
                .onTapGesture { location in
                  state.pickKeyColor(at: CGPoint(x: location.x / frame.width, y: location.y / frame.height))
                }
                .onHover { inside in if inside { NSCursor.crosshair.push() } else { NSCursor.pop() } }
                .overlay(alignment: .top) {
                  badge(dot: nil, text: "Click the screen behind you").padding(.top, 16).allowsHitTesting(false)
                }
            }
          }
          .background(Color.black)
          .overlay(Rectangle().strokeBorder(isRecording ? Color.red.opacity(0.8) : Umbra.hairline, lineWidth: 1).padding(-1))
        if case .countdown(let n) = state.phase {
          Text("\(n)")
            .font(.system(size: 96, weight: .semibold))
            .foregroundStyle(Umbra.ink)
            .shadow(radius: 20)
        }
        if case .recording(let since) = state.phase {
          TimelineView(.periodic(from: since, by: 0.5)) { context in
            badge(dot: .red, text: "REC \(Self.clock(context.date.timeIntervalSince(since)))")
          }
          .frame(width: frame.width, height: frame.height, alignment: .topLeading)
          .padding(28)
        }
        if state.document == nil {
          emptyState
        }
        if let error = state.errorMessage {
          badge(dot: nil, text: error)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 24)
        }
      }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 10) {
      Text("CAMERA STUDIO").font(Umbra.mono).tracking(1).foregroundStyle(Umbra.ink40)
      Text(state.hasVideoProducer ? "Open or create a project" : "Connect Video Producer")
        .font(.system(size: 22, weight: .medium)).foregroundStyle(Umbra.ink)
      Text(state.hasVideoProducer
           ? "The copy and the takes are saved in the project, so Video Producer can edit them."
           : "Pick the Video_Producer folder: projects, copy and takes are kept there.")
        .font(.system(size: 13)).foregroundStyle(Umbra.ink60)
        .multilineTextAlignment(.center).frame(maxWidth: 360)
      Button(state.hasVideoProducer ? "New Project…" : "Choose Folder…") {
        state.hasVideoProducer ? promptNewProject() : state.chooseVideoProducer()
      }
      .buttonStyle(.plain)
      .font(.system(size: 12.5, weight: .medium))
      .padding(.horizontal, 14).frame(height: 30)
      .foregroundStyle(Color.black)
      .background(Capsule().fill(Color.white))
      .padding(.top, 6)
    }
    .padding(28)
    .background(RoundedRectangle(cornerRadius: 20).fill(Color.black.opacity(0.7)))
  }

  private func badge(dot: Color?, text: String) -> some View {
    HStack(spacing: 6) {
      if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
      Text(text).font(Umbra.mono).tracking(0.6).foregroundStyle(Umbra.ink)
    }
    .padding(.horizontal, 12).frame(height: 26)
    .background(Capsule().fill(Umbra.glass))
    .overlay(Capsule().strokeBorder(Umbra.control))
  }

  static func clock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    return String(format: "%d:%02d", s / 60, s % 60)
  }

  // MARK: - Sidebar

  private var sidebar: some View {
    VStack(spacing: 0) {
      HStack {
        Text("SECTIONS").font(Umbra.mono).tracking(1).foregroundStyle(Umbra.ink40)
        Spacer()
        if let document = state.document {
          Text("\(document.sections.count) · ~\(Self.clock(document.sections.reduce(0) { $0 + state.estimatedSeconds($1) }))")
            .font(Umbra.mono).foregroundStyle(Umbra.ink40)
        }
        Button { state.addSection() } label: {
          Image(systemName: "plus").font(.system(size: 11, weight: .medium))
            .frame(width: 24, height: 24).foregroundStyle(Umbra.ink60)
            .background(Circle().fill(Umbra.glass)).overlay(Circle().strokeBorder(Umbra.control))
        }
        .buttonStyle(.plain)
        .disabled(state.document == nil || state.isBusy)
        .help("Add a section")
      }
      .padding(.horizontal, 14).padding(.vertical, 10)

      ScrollView {
        VStack(spacing: 8) {
          ForEach(state.document?.sections ?? []) { section in
            SectionCard(state: state, section: section, isCurrent: section.id == state.currentSectionID)
          }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
      }

      if state.cutout == .screen {
        Rectangle().fill(Umbra.hairline).frame(height: 1)
        greenScreenControls
      }
      Rectangle().fill(Umbra.hairline).frame(height: 1)
      prompterControls
    }
  }

  private var prompterControls: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("TELEPROMPTER").font(Umbra.mono).tracking(1).foregroundStyle(Umbra.ink40)
        Spacer()
        Button(state.prompterPaused ? "Resume" : "Pause") { state.prompterPaused.toggle() }
          .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Umbra.ink60)
        Button("Restart") { state.resetPrompter() }
          .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Umbra.ink60)
          .disabled(isRecording)
      }
      sliderRow("Speed", value: $state.prompterSpeed, range: 10...140)
      sliderRow("Size", value: $state.prompterFontSize, range: 18...56)
      sliderRow("Lines", value: $state.prompterLines, range: 2...12)
      Toggle("Mirror the preview", isOn: $state.mirrorPreview)
        .toggleStyle(.checkbox).font(.system(size: 11.5)).foregroundStyle(Umbra.ink60)
    }
    .padding(14)
  }

  private var greenScreenControls: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text("GREEN SCREEN").font(Umbra.mono).tracking(1).foregroundStyle(Umbra.ink40)
        Spacer()
        Circle()
          .fill(Color(red: state.chromaKey.red, green: state.chromaKey.green, blue: state.chromaKey.blue))
          .frame(width: 14, height: 14)
          .overlay(Circle().strokeBorder(Umbra.control))
          .help("The screen color being removed")
        Button(state.isPickingKeyColor ? "Cancel" : "Pick Color") { state.isPickingKeyColor.toggle() }
          .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(state.isPickingKeyColor ? Umbra.accent : Umbra.ink60)
          .help("Then click the screen in the preview")
        Button("Reset") { state.resetChromaKey() }
          .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Umbra.ink60)
      }
      sliderRow("Range", value: keyBinding(\.tolerance, scale: 100), range: 10...90)
      sliderRow("Edge", value: keyBinding(\.softness, scale: 100), range: 5...60)
      sliderRow("Spill", value: keyBinding(\.spill, scale: 100), range: 0...100)
      Text("Range removes more of the screen; Edge softens the cut; Spill takes the green cast off skin and hair.")
        .font(.system(size: 11)).foregroundStyle(Umbra.ink40).fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
  }

  private func keyBinding(_ path: WritableKeyPath<CameraStudioChromaKey, Double>, scale: Double) -> Binding<Double> {
    Binding(
      get: { state.chromaKey[keyPath: path] * scale },
      set: { state.chromaKey[keyPath: path] = $0 / scale }
    )
  }

  private func sliderRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
    MatterSlider(label: label, value: value, range: range, rounded: true)
  }

  // MARK: - Footer and shortcuts

  private var footer: some View {
    HStack {
      Text(state.store.map { "projects/\($0.id)/sections.json" } ?? " ").lineLimit(1)
      Spacer()
      Text("⌘R RECORD · ESC CANCEL · ⌘↑ ⌘↓ SECTION · ⌘P PAUSE PROMPTER")
    }
    .font(Umbra.mono)
    .foregroundStyle(Umbra.ink40)
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
  }

  private var shortcuts: some View {
    ZStack {
      Button("") { state.toggleRecording() }.keyboardShortcut("r", modifiers: .command)
      Button("") { state.cancelRecording() }.keyboardShortcut(.escape, modifiers: []).disabled(!state.isBusy)
      Button("") { state.goToSection(offset: -1) }.keyboardShortcut(.upArrow, modifiers: .command)
      Button("") { state.goToSection(offset: 1) }.keyboardShortcut(.downArrow, modifiers: .command)
      Button("") { state.prompterPaused.toggle() }.keyboardShortcut("p", modifiers: .command)
    }
    .hidden()
    .frame(width: 0, height: 0)
  }

  private func promptNewProject() {
    let alert = NSAlert()
    alert.messageText = "New Camera Studio project"
    alert.informativeText = "It's created in Video Producer's projects folder."
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.placeholderString = "Title"
    alert.accessoryView = field
    alert.addButton(withTitle: "Create")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    state.newProject(title: title.isEmpty ? "Untitled video" : title, format: state.document?.format ?? .portrait)
  }
}

// MARK: - Section card

private struct SectionCard: View {
  @ObservedObject var state: CameraStudioState
  let section: CameraStudioSection
  let isCurrent: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Text(section.id.uppercased()).font(Umbra.mono).foregroundStyle(isCurrent ? Umbra.accent : Umbra.ink40)
        TextField("Title", text: Binding(
          get: { section.title },
          set: { state.updateSection(section.id, title: $0) }
        ))
        .textFieldStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Umbra.ink)
        Menu {
          Button("Move Up") { state.moveSection(section.id, by: -1) }
          Button("Move Down") { state.moveSection(section.id, by: 1) }
          Divider()
          Button("Delete Section", role: .destructive) { state.deleteSection(section.id) }
            .disabled((state.document?.sections.count ?? 0) < 2)
        } label: {
          Image(systemName: "ellipsis").font(.system(size: 11)).foregroundStyle(Umbra.ink40).frame(width: 20, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(state.isBusy)
      }

      if isCurrent {
        TextEditor(text: Binding(
          get: { section.text },
          set: { state.updateSection(section.id, text: $0) }
        ))
        .font(.system(size: 13))
        .foregroundStyle(Umbra.ink)
        .scrollContentBackground(.hidden)
        .frame(minHeight: 110, maxHeight: 220)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
        .overlay(alignment: .topLeading) {
          if section.text.isEmpty {
            Text("Write what you'll say in this section…")
              .font(.system(size: 13)).foregroundStyle(Umbra.ink40)
              .padding(.horizontal, 11).padding(.vertical, 6)
              .allowsHitTesting(false)
          }
        }
        .disabled(state.isBusy)
      } else if !section.text.isEmpty {
        Text(section.text).font(.system(size: 12)).foregroundStyle(Umbra.ink60).lineLimit(2)
      }

      Text("\(section.wordCount) WORDS · ~\(CameraStudioView.clock(state.estimatedSeconds(section))) READ · \(section.takes.count) TAKES")
        .font(Umbra.mono).foregroundStyle(Umbra.ink40)

      if !section.takes.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(section.takes) { take in
              takeChip(take, selected: section.selectedTake?.id == take.id)
            }
          }
        }
      }
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 14).fill(isCurrent ? Color.white.opacity(0.08) : Umbra.fill))
    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isCurrent ? Umbra.accent.opacity(0.6) : Umbra.hairline))
    .contentShape(RoundedRectangle(cornerRadius: 14))
    .onTapGesture { state.selectSection(section.id) }
  }

  private func takeChip(_ take: CameraStudioTake, selected: Bool) -> some View {
    Button { state.playTake(take) } label: {
      HStack(spacing: 5) {
        if selected { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
        Text("\(take.id) · \(String(format: "%.1f", take.duration))s").font(Umbra.mono)
      }
      .padding(.horizontal, 9).frame(height: 22)
      .foregroundStyle(selected ? Color.black : Umbra.ink60)
      .background(Capsule().fill(selected ? Color.white : Umbra.glass))
      .overlay(Capsule().strokeBorder(selected ? Color.clear : Umbra.control))
    }
    .buttonStyle(.plain)
    .help("Click to play. Right-click to use it in the edit or delete it.")
    .contextMenu {
      Button("Play") { state.playTake(take) }
      Button("Use This Take") { state.useTake(take, in: section.id) }
      Divider()
      Button("Move to Trash", role: .destructive) { state.deleteTake(take, in: section.id) }
    }
  }
}

// MARK: - Device feedback

/// A small status dot; it breathes while the device is live.
struct StatusDot: View {
  let color: Color
  var pulsing = false
  @State private var on = false

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: 7, height: 7)
      .shadow(color: color.opacity(pulsing ? 0.8 : 0), radius: on ? 4 : 1)
      .opacity(pulsing && !on ? 0.65 : 1)
      .animation(pulsing ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default, value: on)
      .onAppear { on = true }
  }
}

/// The mic's last levels as bars, newest on the right.
struct MicWaveform: View {
  let levels: [Float]
  var color: Color = Color(red: 0.176, green: 0.545, blue: 1.0)

  var body: some View {
    HStack(alignment: .center, spacing: 1.5) {
      ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
        Capsule()
          .fill(color.opacity(level > 0.05 ? 1 : 0.35))
          .frame(width: 2, height: 2 + CGFloat(level) * 14)
      }
    }
    .frame(height: 16)
    .animation(.linear(duration: 0.05), value: levels)
  }
}

// MARK: - Preview

/// Hosts the capture's AVSampleBufferDisplayLayer.
private struct CameraStudioPreview: NSViewRepresentable {
  let layer: AVSampleBufferDisplayLayer

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.wantsLayer = true
    view.layer = CALayer()
    view.layer?.backgroundColor = NSColor.black.cgColor
    layer.frame = view.bounds
    layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
    view.layer?.addSublayer(layer)
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    layer.frame = view.bounds
  }
}
