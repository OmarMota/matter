//
//  DictationHUD.swift
//  Matter
//
//  The dictation widget. At rest it is a small pill parked on an edge of the
//  screen you are working on (left by default): drag it to any of the four
//  edges and along it — on the left and right edges it stands upright —
//  and it follows the pointer from screen to screen. Click it to start a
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
    /// Esc pressed: Undo brings the dictation back until `until`.
    case cancelled(until: Date)
    /// No text field to paste into: the text, to copy from the widget.
    case transcript(String)
  }

  @Published var phase: Phase = .idle
  @Published var locked = false
  @Published var level: Float = 0
  @Published var startedAt = Date()
  @Published var hovering = false
  @Published var meetingStartedAt = Date()
  /// Parked on the left or right edge: the pill stands upright.
  @Published var vertical = false
  var onStop: () -> Void = {}
  var onAcceptMeeting: () -> Void = {}
  var onDismissMeeting: () -> Void = {}
  var onStopMeeting: () -> Void = {}
  var onStartHandsFree: () -> Void = {}
  var onUndoCancel: () -> Void = {}
  var onClose: () -> Void = {}
  var onDrag: (_ ended: Bool) -> Void = { _ in }
}

@MainActor
final class DictationHUDController {
  let model = DictationHUDModel()
  private var panel: NSPanel?
  private var hideWork: DispatchWorkItem?
  private var sizeObservation: AnyCancellable?
  private var dragOffset: CGPoint?
  private var placement: Placement
  private var screenID: CGDirectDisplayID?
  private var followTimer: Timer?

  private static let placementKey = "dictation.hud.placement"
  private static let legacyPositionKey = "dictation.hud.position"
  private static let margin: CGFloat = 16

  /// An edge and where along it (0 = left/bottom end, 1 = right/top end).
  /// Relative, so the same spot works on every screen.
  struct Placement: Equatable {
    enum Edge: String { case left, right, top, bottom }
    var edge: Edge
    var fraction: CGFloat

    var isVertical: Bool { edge == .left || edge == .right }

    var stored: String { "\(edge.rawValue):\(fraction)" }

    init(edge: Edge, fraction: CGFloat) {
      self.edge = edge
      self.fraction = min(1, max(0, fraction))
    }

    init?(stored: String) {
      let parts = stored.split(separator: ":")
      guard parts.count == 2, let edge = Edge(rawValue: String(parts[0])), let f = Double(parts[1]) else { return nil }
      self.init(edge: edge, fraction: f)
    }

    /// The nearest edge of `frame` to `point`, and where along it.
    init(nearest point: CGPoint, in frame: CGRect) {
      let distances: [(Edge, CGFloat)] = [
        (.left, point.x - frame.minX), (.right, frame.maxX - point.x),
        (.bottom, point.y - frame.minY), (.top, frame.maxY - point.y),
      ]
      let edge = distances.min { $0.1 < $1.1 }!.0
      let along = edge == .left || edge == .right
        ? (point.y - frame.minY) / frame.height
        : (point.x - frame.minX) / frame.width
      self.init(edge: edge, fraction: along)
    }
  }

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
    placement = Self.loadPlacement()
    model.vertical = placement.isVertical
    model.onDrag = { [weak self] ended in self?.drag(ended: ended) }
    model.onClose = { [weak self] in self?.hide() }
    // Follow the pointer to another screen. Two cheap checks a second;
    // nothing runs per mouse move.
    followTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.followPointer() }
    }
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

    if let seconds { scheduleHide(after: seconds) }
  }

  /// A transcript card stays while the pointer is on it (you may be about
  /// to copy); everything else hides on time.
  private func scheduleHide(after seconds: TimeInterval) {
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      if case .transcript = self.model.phase, self.model.hovering {
        self.scheduleHide(after: 3)
      } else {
        self.hide()
      }
    }
    hideWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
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
      .merge(with: model.$vertical.removeDuplicates().map { _ in () })
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, let panel = self.panel, self.dragOffset == nil else { return }
        self.layout(panel)
      }
    return panel
  }

  /// The screen under the pointer: the one you are working on.
  private static func pointerScreen() -> NSScreen? {
    let mouse = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
  }

  private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
    screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
  }

  private func followPointer() {
    guard let panel, panel.isVisible else { return }
    // A drag whose gesture was cut short (no end event): the button is up,
    // so finish it here rather than leave the pill frozen mid-drag.
    if dragOffset != nil {
      if NSEvent.pressedMouseButtons & 1 == 0 { drag(ended: true) }
      return
    }
    guard let screen = Self.pointerScreen() else { return }
    let moved = Self.displayID(screen) != screenID
    // Never leave it hanging off an edge (a screen change, a resize).
    let offscreen = !screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(panel.frame)
    guard moved || offscreen else { return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.2
      layout(panel)
    }
  }

  /// Parks the pill on its edge of the pointer's screen, at its spot along
  /// that edge. It grows away from the edge.
  private func layout(_ panel: NSPanel) {
    guard let content = panel.contentView, let screen = Self.pointerScreen() else { return }
    screenID = Self.displayID(screen)
    let size = measure(content)
    let frame = screen.visibleFrame
    let along = placement.fraction

    var origin: CGPoint
    switch placement.edge {
    case .left:
      origin = CGPoint(x: frame.minX + Self.margin, y: frame.minY + along * frame.height - size.height / 2)
    case .right:
      origin = CGPoint(x: frame.maxX - Self.margin - size.width, y: frame.minY + along * frame.height - size.height / 2)
    case .top:
      origin = CGPoint(x: frame.minX + along * frame.width - size.width / 2, y: frame.maxY - Self.margin - size.height)
    case .bottom:
      origin = CGPoint(x: frame.minX + along * frame.width - size.width / 2, y: frame.minY + Self.margin)
    }
    origin.x = min(max(origin.x, frame.minX + 4), frame.maxX - size.width - 4)
    origin.y = min(max(origin.y, frame.minY + 4), frame.maxY - size.height - 4)
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
  }

  /// The pill's size. A hosting view inside a window that once got a zero
  /// size can keep answering zero; then measure a fresh one, and never fall
  /// back to nothing (the pill would be placed as if it had no width).
  private func measure(_ content: NSView) -> CGSize {
    let size = content.fittingSize
    if size.width >= 1, size.height >= 1 { return size }
    let fresh = NSHostingView(rootView: DictationHUDView(model: model)).fittingSize
    if fresh.width >= 1, fresh.height >= 1 { return fresh }
    return model.vertical ? CGSize(width: 52, height: 76) : CGSize(width: 96, height: 52)
  }

  private static func loadPlacement() -> Placement {
    let defaults = UserDefaults.standard
    if let raw = defaults.string(forKey: placementKey), let placement = Placement(stored: raw) { return placement }
    // The older absolute position: keep its edge and spot.
    if let raw = defaults.string(forKey: legacyPositionKey) {
      let parts = raw.split(separator: ",").compactMap { Double($0) }
      if parts.count == 2 {
        let point = CGPoint(x: parts[0], y: parts[1])
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
          return Placement(nearest: point, in: screen.visibleFrame)
        }
      }
    }
    // Left edge, halfway up: within reach, out of the way.
    return Placement(edge: .left, fraction: 0.5)
  }

  /// Follows the pointer with the pill's shape unchanged — swapping the
  /// view mid-drag would cancel the gesture. On release it parks on the
  /// nearest edge, where you let go, upright on a side edge.
  private func drag(ended: Bool) {
    guard let panel else { return }
    let mouse = NSEvent.mouseLocation
    if dragOffset == nil {
      dragOffset = CGPoint(x: mouse.x - panel.frame.midX, y: mouse.y - panel.frame.midY)
    }
    guard let offset = dragOffset else { return }
    let center = CGPoint(x: mouse.x - offset.x, y: mouse.y - offset.y)
    let size = panel.frame.size
    panel.setFrame(NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), display: true)
    guard ended else { return }
    dragOffset = nil

    let screen = NSScreen.screens.first { NSMouseInRect(center, $0.frame, false) } ?? Self.pointerScreen()
    guard let frame = screen?.visibleFrame else { return }
    let target = Placement(nearest: center, in: frame)
    placement = target
    UserDefaults.standard.set(target.stored, forKey: Self.placementKey)
    model.vertical = target.isVertical
    // The new shape is measured once SwiftUI has redrawn it.
    DispatchQueue.main.async { [weak self] in
      guard let self, let panel = self.panel else { return }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        self.layout(panel)
      }
    }
  }
}

// MARK: - View

private let listeningGreen = Color(red: 0.2, green: 0.84, blue: 0.47)

struct DictationHUDView: View {
  @ObservedObject var model: DictationHUDModel
  private var hovering: Bool { model.hovering }

  /// Upright on a side edge, for the states without a sentence to read;
  /// results and messages always lie flat, growing in from the edge.
  private var upright: Bool {
    guard model.vertical else { return false }
    switch model.phase {
    case .idle, .listening, .transcribing, .refining, .meeting: return true
    default: return false
    }
  }

  var body: some View {
    Group {
      if upright {
        uprightPill
      } else {
        switch model.phase {
        case .idle: idlePill
        case .meetingSuggestion(let app): suggestionPill(app)
        case .meeting: meetingPill
        case .cancelled(let until): cancelledPill(until: until)
        case .transcript(let text):
          TranscriptCard(text: text, onClose: model.onClose)
            .onHover { inside in
              if model.hovering != inside { model.hovering = inside }
            }
        default: activePill
        }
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

  /// The pill standing on a side edge: icon or meter on top, then time,
  /// then stop — 40 points wide, like the flat pill is tall.
  private var uprightPill: some View {
    VStack(spacing: 8) {
      switch model.phase {
      case .idle:
        Image(systemName: "mic.fill")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.white.opacity(hovering ? 1 : 0.75))
      case .meeting:
        Circle().fill(listeningGreen).frame(width: 8, height: 8)
        ElapsedTime(since: model.meetingStartedAt, compact: true)
        stopButton(model.onStopMeeting, help: "Stop and write the notes")
      case .transcribing, .refining:
        ProgressView().controlSize(.small).tint(.white)
      default:
        // The meter stands up with the pill: bars grow sideways.
        LevelMeter(level: model.level)
          .frame(width: 26, height: 18)
          .rotationEffect(.degrees(90))
          .frame(width: 18, height: 26)
        ElapsedTime(since: model.startedAt, compact: true)
        if model.locked { stopButton(model.onStop, help: "Stop dictation") }
      }
    }
    .padding(.vertical, 12)
    .frame(width: 40)
    .foregroundStyle(.white)
    .background(Capsule().fill(Color.black.opacity(model.phase == .idle && !hovering ? 0.72 : 0.88)))
    .overlay {
      if model.phase == .meeting {
        Capsule().strokeBorder(listeningGreen.opacity(0.45), lineWidth: 1)
      } else {
        ring
      }
    }
    .contentShape(Capsule())
    .onHover { inside in
      if model.hovering != inside { model.hovering = inside }
    }
    .gesture(dragGesture.exclusively(before: TapGesture().onEnded {
      if model.phase == .idle { model.onStartHandsFree() }
    }))
    .help(model.phase == .idle ? "Hold Ctrl to dictate · click for hands-free · drag to move" : "")
  }

  private func stopButton(_ action: @escaping () -> Void, help: String) -> some View {
    Button(action: action) {
      RoundedRectangle(cornerRadius: 2.5)
        .fill(.black)
        .frame(width: 9, height: 9)
        .frame(width: 24, height: 24)
        .background(Circle().fill(.white))
    }
    .buttonStyle(.plain)
    .help(help)
  }

  /// Esc: the dictation is set aside, not lost. Undo brings it back; the bar
  /// shows the time left to change your mind.
  private func cancelledPill(until: Date) -> some View {
    let total = 5.0 // DictationController.undoWindow
    return HStack(spacing: 12) {
      Text("Transcript cancelled")
        .font(.system(size: 12.5, weight: .medium))
        .fixedSize()
      Button(action: model.onUndoCancel) {
        Text("Undo")
          .font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 12).padding(.vertical, 6)
          .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1)))
      }
      .buttonStyle(.plain)
      .help("Transcribe it after all")
    }
    .padding(.leading, 16).padding(.trailing, 7)
    .frame(height: 44)
    .foregroundStyle(.white)
    .background(Capsule().fill(Color.black.opacity(0.88)))
    .overlay(alignment: .bottom) {
      TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
        let left = max(0, min(1, until.timeIntervalSince(context.date) / total))
        GeometryReader { geometry in
          ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.15))
            Capsule().fill(Color.white.opacity(0.85)).frame(width: geometry.size.width * left)
          }
        }
        .frame(height: 3)
      }
      .padding(.horizontal, 14)
      .padding(.bottom, 1)
    }
    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
    .contentShape(Capsule())
    .gesture(dragGesture)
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
    case .cancelled, .transcript:
      EmptyView()
    }
  }

  private var title: String {
    switch model.phase {
    case .idle, .meeting, .meetingSuggestion, .cancelled, .transcript: return ""
    case .listening: return model.locked ? "Hands-free" : "Listening"
    case .transcribing: return "Transcribing…"
    case .refining: return "Polishing…"
    case .done(let inserted): return inserted ? "Inserted" : "Copied"
    case .message(let text): return text
    }
  }
}

/// m:ss under an hour; past it hours and minutes, no seconds ("1h 42m",
/// "1h42" upright where room is tight).
private struct ElapsedTime: View {
  let since: Date
  var compact = false
  var body: some View {
    TimelineView(.periodic(from: since, by: 1)) { context in
      let seconds = max(0, Int(context.date.timeIntervalSince(since)))
      Text(Self.format(seconds, compact: compact))
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(.white.opacity(0.5))
        .monospacedDigit()
        .fixedSize()
    }
  }

  static func format(_ seconds: Int, compact: Bool) -> String {
    guard seconds >= 3600 else { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
    let hours = seconds / 3600, minutes = (seconds % 3600) / 60
    return compact ? String(format: "%dh%02d", hours, minutes) : String(format: "%dh %02dm", hours, minutes)
  }
}

/// The text of a dictation that had nowhere to go: read it, copy it.
private struct TranscriptCard: View {
  let text: String
  let onClose: () -> Void
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Image(systemName: "waveform").font(.system(size: 15, weight: .semibold))
        Spacer()
        Text("Select a textbox first, then dictate")
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.45))
        Button(action: onClose) {
          Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.white.opacity(0.12)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help("Close")
      }
      ScrollView {
        Text(text)
          .font(.system(size: 14))
          .foregroundStyle(.white.opacity(0.92))
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
      }
      .frame(maxHeight: 180)
      .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
          copied = true
        } label: {
          Text(copied ? "Copied" : "Copy")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(copied ? .white : .black)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(copied ? Color.white.opacity(0.15) : Color.white.opacity(0.9)))
        }
        .buttonStyle(.plain)
      }
    }
    .padding(16)
    .frame(width: 400)
    .foregroundStyle(.white)
    .background(RoundedRectangle(cornerRadius: 22).fill(Color.black.opacity(0.92)))
    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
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
