//
//  DictationHUD.swift
//  Matter
//
//  The dictation widget. At rest it is a small pill parked where you left it
//  (bottom left by default): drag it to any edge, click it to start a
//  hands-free dictation. While listening it grows into a black pill with a
//  live level meter and a green ring that breathes with your voice.
//  It never takes focus — the text field you were in stays the paste target —
//  and it is excluded from screen sharing and recordings.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class DictationHUDModel: ObservableObject {
  enum Phase: Equatable {
    case idle
    case listening
    case transcribing
    case refining
    case done(inserted: Bool)
    case message(String)
    case meetingSuggestion(String)
    case meeting
  }

  @Published var phase: Phase = .idle
  @Published var locked = false
  @Published var level: Float = 0
  @Published var startedAt = Date()
  @Published var hovering = false
  @Published var meetingStartedAt = Date()
  var onStop: () -> Void = {}
  var onAcceptMeeting: () -> Void = {}
  var onDismissMeeting: () -> Void = {}
  var onStopMeeting: () -> Void = {}
  var onStartHandsFree: () -> Void = {}
  var onDrag: (_ ended: Bool) -> Void = { _ in }
}

@MainActor
final class DictationHUDController {
  let model = DictationHUDModel()
  private var panel: NSPanel?
  private var hideWork: DispatchWorkItem?
  private var sizeObservation: AnyCancellable?
  private var dragOffset: CGPoint?

  private static let positionKey = "dictation.hud.position"
  private static let margin: CGFloat = 16

  /// The resting pill stays on screen between dictations.
  var showsWhenIdle = true {
    didSet { if model.phase == .idle { showsWhenIdle ? showIdle() : panel?.orderOut(nil) } }
  }

  /// What the pill returns to after a dictation: idle, or a meeting being
  /// noted / suggested.
  var restingPhase: DictationHUDModel.Phase = .idle {
    didSet {
      switch model.phase {
      case .idle, .meeting, .meetingSuggestion: hide()
      default: break
      }
    }
  }

  init() {
    model.onDrag = { [weak self] ended in self?.drag(ended: ended) }
  }

  func show(_ phase: DictationHUDModel.Phase, autoHideAfter seconds: TimeInterval? = nil) {
    hideWork?.cancel()
    if phase == .listening, model.phase != .listening {
      model.startedAt = Date()
      model.level = 0
    }
    model.phase = phase
    let panel = ensurePanel()
    layout(panel)
    panel.orderFrontRegardless()

    if let seconds {
      let work = DispatchWorkItem { [weak self] in self?.hide() }
      hideWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
  }

  func hide() {
    hideWork?.cancel()
    model.locked = false
    if restingPhase != .idle {
      model.phase = restingPhase
      let panel = ensurePanel()
      layout(panel)
      panel.orderFrontRegardless()
    } else if showsWhenIdle {
      showIdle()
    } else {
      model.phase = .idle
      panel?.orderOut(nil)
    }
  }

  func showIdle() {
    model.phase = .idle
    model.level = 0
    guard showsWhenIdle else { return }
    let panel = ensurePanel()
    layout(panel)
    panel.orderFrontRegardless()
  }

  func setLevel(_ level: Float) {
    // Rise fast, fall slowly — reads as a meter, not as noise.
    model.level = level > model.level ? level : model.level * 0.82 + level * 0.18
  }

  // MARK: - Panel

  private func ensurePanel() -> NSPanel {
    if let panel { return panel }
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 60, height: 20),
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered,
      defer: false
    )
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.acceptsMouseMovedEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    // Yours only: kept out of screen sharing, screenshots and recordings.
    panel.sharingType = .none
    // Matter sizes the panel itself. Letting the hosting view drive the
    // window size (sizingOptions) resized it mid constraint pass when hover
    // grew the pill, and AppKit aborted with an update-constraints loop.
    let host = NSHostingView(rootView: DictationHUDView(model: model))
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel

    // The pill changes size with its phase and on hover; re-anchor then.
    sizeObservation = model.$phase.removeDuplicates().map { _ in () }
      .merge(with: model.$locked.removeDuplicates().map { _ in () })
      .merge(with: model.$hovering.removeDuplicates().map { _ in () })
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, let panel = self.panel, self.dragOffset == nil else { return }
        self.layout(panel)
      }
    return panel
  }

  /// Where the pill sits: a point on an edge, stored in global coordinates.
  /// The pill grows away from the edge it is parked on.
  private func layout(_ panel: NSPanel) {
    guard let content = panel.contentView else { return }
    let size = content.fittingSize
    let anchor = storedAnchor()
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main else { return }
    let frame = screen.visibleFrame

    var origin = CGPoint(x: anchor.x - size.width / 2, y: anchor.y - size.height / 2)
    if anchor.x <= frame.minX + Self.margin * 2 + 30 { origin.x = frame.minX + Self.margin }
    if anchor.x >= frame.maxX - Self.margin * 2 - 30 { origin.x = frame.maxX - Self.margin - size.width }
    if anchor.y <= frame.minY + Self.margin * 2 + 10 { origin.y = frame.minY + Self.margin }
    if anchor.y >= frame.maxY - Self.margin * 2 - 10 { origin.y = frame.maxY - Self.margin - size.height }
    origin.x = min(max(origin.x, frame.minX + 4), frame.maxX - size.width - 4)
    origin.y = min(max(origin.y, frame.minY + 4), frame.maxY - size.height - 4)
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
  }

  private func storedAnchor() -> CGPoint {
    if let raw = UserDefaults.standard.string(forKey: Self.positionKey) {
      let parts = raw.split(separator: ",").compactMap { Double($0) }
      if parts.count == 2 {
        let point = CGPoint(x: parts[0], y: parts[1])
        if NSScreen.screens.contains(where: { $0.frame.contains(point) }) { return point }
      }
    }
    // Left edge, halfway up: within reach, out of the way.
    let frame = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
    return CGPoint(x: frame.minX + Self.margin, y: frame.midY)
  }

  /// Follows the pointer; on release, snaps to the nearest edge when close.
  private func drag(ended: Bool) {
    guard let panel else { return }
    let mouse = NSEvent.mouseLocation
    if dragOffset == nil {
      dragOffset = CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
    }
    guard let offset = dragOffset else { return }
    var frame = panel.frame
    frame.origin = CGPoint(x: mouse.x - offset.x, y: mouse.y - offset.y)
    panel.setFrame(frame, display: true)
    guard ended else { return }
    dragOffset = nil

    let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    guard let visible = screen?.visibleFrame else { return }
    var anchor = CGPoint(x: frame.midX, y: frame.midY)
    let snap: CGFloat = 60
    if frame.minX - visible.minX < snap { anchor.x = visible.minX + Self.margin }
    if visible.maxX - frame.maxX < snap { anchor.x = visible.maxX - Self.margin }
    if frame.minY - visible.minY < snap { anchor.y = visible.minY + Self.margin }
    if visible.maxY - frame.maxY < snap { anchor.y = visible.maxY - Self.margin }
    UserDefaults.standard.set("\(anchor.x),\(anchor.y)", forKey: Self.positionKey)
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.18
      layout(panel)
    }
  }
}

// MARK: - View

private let listeningGreen = Color(red: 0.2, green: 0.84, blue: 0.47)

struct DictationHUDView: View {
  @ObservedObject var model: DictationHUDModel
  private var hovering: Bool { model.hovering }

  var body: some View {
    Group {
      switch model.phase {
      case .idle: idlePill
      case .meetingSuggestion(let app): suggestionPill(app)
      case .meeting: meetingPill
      default: activePill
      }
    }
    .padding(6) // room for the glow
    .fixedSize()
    .environment(\.colorScheme, .dark)
    .animation(.spring(response: 0.28, dampingFraction: 0.85), value: model.phase)
  }

  // At rest: the same height as the listening pill, so it's easy to spot
  // and to grab. Hover reveals the hint; click starts hands-free; drag moves.
  private var idlePill: some View {
    HStack(spacing: 8) {
      Image(systemName: "mic.fill")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white.opacity(hovering ? 1 : 0.75))
      Text(hovering ? "Hold Ctrl · click for hands-free" : "Ctrl")
        .font(hovering ? .system(size: 12, weight: .medium) : .system(size: 11, design: .monospaced))
        .foregroundStyle(.white.opacity(hovering ? 0.85 : 0.5))
        .fixedSize()
    }
    .padding(.horizontal, 14)
    .frame(height: 40)
    .background(Capsule().fill(Color.black.opacity(hovering ? 0.88 : 0.72)))
    .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.22 : 0.15), lineWidth: 1))
    .contentShape(Capsule())
    .onHover { inside in
      if model.hovering != inside { model.hovering = inside }
    }
    .gesture(dragGesture.exclusively(before: TapGesture().onEnded { model.onStartHandsFree() }))
    .help("Hold Ctrl to dictate · click for hands-free · drag to move")
  }

  /// A call started: offer to take notes. Never starts on its own.
  private func suggestionPill(_ app: String) -> some View {
    HStack(spacing: 10) {
      Image(systemName: "video.fill")
        .font(.system(size: 12))
        .foregroundStyle(listeningGreen)
      VStack(alignment: .leading, spacing: 1) {
        Text("Meeting in \(app)").font(.system(size: 12.5, weight: .medium)).fixedSize()
        Text("Take notes on this call?").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).fixedSize()
      }
      Button(action: model.onAcceptMeeting) {
        Text("Start notes")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.black)
          .padding(.horizontal, 12).padding(.vertical, 6)
          .background(Capsule().fill(.white))
      }
      .buttonStyle(.plain)
      Button(action: model.onDismissMeeting) {
        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
          .frame(width: 24, height: 24)
      }
      .buttonStyle(.plain)
      .help("Not this time")
    }
    .padding(.leading, 14).padding(.trailing, 8)
    .frame(height: 48)
    .foregroundStyle(.white)
    .background(Capsule().fill(Color.black.opacity(0.88)))
    .overlay(Capsule().strokeBorder(listeningGreen.opacity(0.5), lineWidth: 1))
    .contentShape(Capsule())
    .gesture(dragGesture)
  }

  /// Notes running: a steady green dot, elapsed time, stop.
  private var meetingPill: some View {
    HStack(spacing: 10) {
      TimelineView(.animation(minimumInterval: 0.05)) { context in
        let pulse = (sin(context.date.timeIntervalSinceReferenceDate * 2.4) + 1) / 2
        Circle().fill(listeningGreen)
          .frame(width: 8, height: 8)
          .shadow(color: listeningGreen.opacity(0.4 + pulse * 0.5), radius: 2 + pulse * 5)
      }
      .frame(width: 14)
      Text("Taking notes").font(.system(size: 12.5, weight: .medium)).fixedSize()
      ElapsedTime(since: model.meetingStartedAt)
      Button(action: model.onStopMeeting) {
        RoundedRectangle(cornerRadius: 2.5)
          .fill(.black)
          .frame(width: 9, height: 9)
          .frame(width: 24, height: 24)
          .background(Circle().fill(.white))
      }
      .buttonStyle(.plain)
      .help("Stop and write the notes")
    }
    .padding(.leading, 14).padding(.trailing, 8)
    .frame(height: 40)
    .foregroundStyle(.white)
    .background(Capsule().fill(Color.black.opacity(0.85)))
    .overlay(Capsule().strokeBorder(listeningGreen.opacity(0.45), lineWidth: 1))
    .contentShape(Capsule())
    .gesture(dragGesture)
  }

  private var activePill: some View {
    HStack(spacing: 10) {
      leading
        .frame(width: 26, height: 18)
      Text(title)
        .font(.system(size: 12.5, weight: .medium))
        .fixedSize()
      if case .done(false) = model.phase {
        Text("⌘V")
          .font(.system(size: 10.5, design: .monospaced))
          .foregroundStyle(.white.opacity(0.5))
      }
      if model.phase == .listening {
        ElapsedTime(since: model.startedAt)
      }
      if model.locked, model.phase == .listening {
        Button(action: model.onStop) {
          RoundedRectangle(cornerRadius: 2.5)
            .fill(.black)
            .frame(width: 9, height: 9)
            .frame(width: 24, height: 24)
            .background(Circle().fill(.white))
        }
        .buttonStyle(.plain)
        .help("Stop dictation")
      }
    }
    .padding(.leading, 14)
    .padding(.trailing, model.locked && model.phase == .listening ? 8 : 16)
    .frame(height: 40)
    .foregroundStyle(.white)
    .background(Capsule().fill(Color.black.opacity(0.85)))
    .overlay(ring)
    .contentShape(Capsule())
    .gesture(dragGesture)
  }

  /// Listening: a green ring that turns slowly and swells with the voice.
  @ViewBuilder private var ring: some View {
    if model.phase == .listening {
      TimelineView(.animation) { context in
        let t = context.date.timeIntervalSinceReferenceDate
        let level = Double(model.level)
        Capsule()
          .strokeBorder(
            AngularGradient(
              colors: [listeningGreen, listeningGreen.opacity(0.25), listeningGreen.opacity(0.9), listeningGreen.opacity(0.25), listeningGreen],
              center: .center,
              angle: .degrees(t * 90)
            ),
            lineWidth: 1.5 + level * 1.5
          )
          .shadow(color: listeningGreen.opacity(0.35 + level * 0.5), radius: 3 + level * 9)
      }
    } else {
      Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
    }
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .global)
      .onChanged { _ in model.onDrag(false) }
      .onEnded { _ in model.onDrag(true) }
  }

  @ViewBuilder private var leading: some View {
    switch model.phase {
    case .idle, .listening, .meeting, .meetingSuggestion:
      LevelMeter(level: model.level)
    case .transcribing, .refining:
      ProgressView().controlSize(.small).tint(.white)
    case .done:
      Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(listeningGreen)
    case .message:
      Image(systemName: "exclamationmark.circle").font(.system(size: 14))
    }
  }

  private var title: String {
    switch model.phase {
    case .idle, .meeting, .meetingSuggestion: return ""
    case .listening: return model.locked ? "Hands-free" : "Listening"
    case .transcribing: return "Transcribing…"
    case .refining: return "Polishing…"
    case .done(let inserted): return inserted ? "Inserted" : "Copied"
    case .message(let text): return text
    }
  }
}

private struct ElapsedTime: View {
  let since: Date
  var body: some View {
    TimelineView(.periodic(from: since, by: 1)) { context in
      let seconds = max(0, Int(context.date.timeIntervalSince(since)))
      Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(.white.opacity(0.5))
        .monospacedDigit()
    }
  }
}

private struct LevelMeter: View {
  var level: Float
  private let weights: [CGFloat] = [0.45, 0.8, 1, 0.7, 0.5]

  var body: some View {
    HStack(spacing: 2.5) {
      ForEach(weights.indices, id: \.self) { i in
        Capsule()
          .fill(level > 0.05 ? listeningGreen : Color.white)
          .frame(width: 3, height: max(3, 18 * CGFloat(level) * weights[i]))
      }
    }
    .animation(.linear(duration: 0.08), value: level)
  }
}
