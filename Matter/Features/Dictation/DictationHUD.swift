//
//  DictationHUD.swift
//  Matter
//
//  The Voice widget. It docks on one of the four screen edges (left by
//  default, vertically centred) and keeps out of the way:
//  - at rest it is a slim handle hugging the edge;
//  - hover the handle and it opens into a short column (a row on the top and
//    bottom edges): the microphone, the notes recorder, and a label that
//    names what you are pointing at with its shortcut;
//  - while listening it is a thin black bar with the voice drawn along it;
//  - the passing states (transcribing, pasted, cancelled, a problem) show a
//    small status block with a label, so the state can be read, then it
//    goes back to the handle.
//  Drag it to any edge and along it; it follows the pointer to the screen
//  you are working on, at the same edge and spot. It never takes focus — the
//  text field you were in stays the paste target — and it is excluded from
//  screen sharing and recordings.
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
    /// Esc pressed: kept in History; Paste brings it back until `until`.
    case cancelled(until: Date)
    /// No text field to paste into: the text, to copy from the widget.
    case transcript(String)
  }

  /// The widget's shape for a phase.
  enum Form: Equatable {
    /// Idle, not pointed at: the slim handle on the edge.
    case handle
    /// Idle, pointed at: microphone, notes, label.
    case launcher
    /// Listening or taking notes: the thin bar; the label on hover.
    case live
    /// Everything that passes: a status block with its label.
    case status
  }

  static func form(for phase: Phase, expanded: Bool) -> Form {
    switch phase {
    case .idle: return expanded ? .launcher : .handle
    case .listening, .meeting: return .live
    default: return .status
    }
  }

  /// The state in words, as the label reads it.
  static func statusTitle(for phase: Phase, locked: Bool) -> String {
    switch phase {
    case .idle: return "Dictate"
    case .listening: return locked ? "Hands-free" : "Listening"
    case .transcribing: return "Transcribing…"
    case .refining: return "Polishing…"
    case .done(let inserted): return inserted ? "Pasted" : "Copied"
    case .message(let text): return text
    case .meetingSuggestion(let app): return "Meeting in \(app)"
    case .meeting: return "Taking notes"
    case .cancelled: return "Kept in History"
    case .transcript: return "Nowhere to paste"
    }
  }

  static let waveformLength = 24

  @Published var phase: Phase = .idle
  @Published var locked = false
  @Published var level: Float = 0
  /// The last levels, oldest first: the waveform drawn along the bar.
  @Published var levels: [Float] = Array(repeating: 0, count: waveformLength)
  @Published var startedAt = Date()
  /// The pointer is on the widget.
  @Published var hovering = false
  /// Opened by the pointer: the launcher at rest, the label while live.
  @Published var expanded = false
  @Published var dragging = false
  @Published var meetingStartedAt = Date()
  @Published var edge: DictationDock.Edge = .left
  /// Paste on the no-field card found no field: the card says so.
  @Published var pasteRefused = false
  var onStop: () -> Void = {}
  var onAcceptMeeting: () -> Void = {}
  var onDismissMeeting: () -> Void = {}
  var onStopMeeting: () -> Void = {}
  var onStartHandsFree: () -> Void = {}
  /// The record button: start meeting notes. Nil hides the button.
  var onStartNotes: (() -> Void)?
  var onUndoCancel: () -> Void = {}
  var onClose: () -> Void = {}
  /// The no-field card's Paste: into whatever field has focus now.
  var onPasteTranscript: (String) -> Void = { _ in }
  var onDrag: (_ ended: Bool) -> Void = { _ in }

  var form: Form { Self.form(for: phase, expanded: expanded) }

  private var collapseWork: DispatchWorkItem?

  /// Pointing at the widget opens it at once; leaving closes it a moment
  /// later, so crossing a gap or a resize does not make it flicker.
  func pointer(inside: Bool) {
    if hovering != inside { hovering = inside }
    collapseWork?.cancel()
    if inside {
      if !expanded, !dragging { expanded = true }
      return
    }
    let work = DispatchWorkItem { [weak self] in
      guard let self, !self.hovering, !self.dragging else { return }
      self.expanded = false
    }
    collapseWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
  }
}

@MainActor
final class DictationHUDController {
  let model = DictationHUDModel()
  private var panel: NSPanel?
  private var hideWork: DispatchWorkItem?
  private var sizeObservation: AnyCancellable?
  private var screenObservation: NSObjectProtocol?
  private var dragOffset: CGPoint?
  private var placement: DictationDock.Placement
  private var screenID: CGDirectDisplayID?
  private var followTimer: Timer?

  private static let placementKey = "dictation.hud.placement"
  private static let legacyPositionKey = "dictation.hud.position"
  /// The gap to the screen edge: the widget hugs it.
  private static let margin: CGFloat = 2

  /// The resting handle stays on screen between dictations.
  var showsWhenIdle = true {
    didSet { if model.phase == .idle { showsWhenIdle ? showIdle() : conceal() } }
  }

  /// What the widget returns to after a dictation: idle, or a meeting being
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
    model.edge = placement.edge
    model.onDrag = { [weak self] ended in self?.drag(ended: ended) }
    model.onClose = { [weak self] in self?.hide() }
    // A display added, removed or rearranged: park it again.
    screenObservation = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let panel = self.panel, panel.isVisible, self.dragOffset == nil else { return }
        self.layout(panel)
      }
    }
  }

  func show(_ phase: DictationHUDModel.Phase, autoHideAfter seconds: TimeInterval? = nil) {
    hideWork?.cancel()
    if phase == .listening, model.phase != .listening {
      model.startedAt = Date()
      model.level = 0
      model.levels = Array(repeating: 0, count: DictationHUDModel.waveformLength)
    }
    model.pasteRefused = false
    model.phase = phase
    present()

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
      present()
    } else if showsWhenIdle {
      showIdle()
    } else {
      model.phase = .idle
      conceal()
    }
  }

  func showIdle() {
    model.phase = .idle
    model.level = 0
    guard showsWhenIdle else { return }
    present()
  }

  func setLevel(_ level: Float) {
    // Rise fast, fall slowly — reads as a meter, not as noise.
    model.level = level > model.level ? level : model.level * 0.82 + level * 0.18
    guard model.phase == .listening else { return }
    var levels = model.levels
    levels.append(min(1, max(0, model.level)))
    if levels.count > DictationHUDModel.waveformLength { levels.removeFirst(levels.count - DictationHUDModel.waveformLength) }
    model.levels = levels
  }

  // MARK: - Panel

  private func present() {
    let panel = ensurePanel()
    layout(panel)
    panel.orderFrontRegardless()
    startFollowing()
  }

  private func conceal() {
    panel?.orderOut(nil)
    stopFollowing()
  }

  private func ensurePanel() -> NSPanel {
    if let panel { return panel }
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 16, height: 88),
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
    panel.becomesKeyOnlyIfNeeded = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    // Yours only: kept out of screen sharing, screenshots and recordings.
    panel.sharingType = .none
    // Matter sizes the panel itself. Letting the hosting view drive the
    // window size (sizingOptions) resized it mid constraint pass when hover
    // grew the widget, and AppKit aborted with an update-constraints loop.
    let host = NSHostingView(rootView: DictationHUDView(model: model))
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel

    // The widget changes shape with its phase, on hover and with its edge;
    // re-anchor then.
    sizeObservation = model.$phase.removeDuplicates().map { _ in () }
      .merge(with: model.$locked.removeDuplicates().map { _ in () })
      .merge(with: model.$expanded.removeDuplicates().map { _ in () })
      .merge(with: model.$edge.removeDuplicates().map { _ in () })
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, let panel = self.panel, self.dragOffset == nil else { return }
        self.layout(panel)
      }
    return panel
  }

  /// Follows the pointer to another screen: two cheap checks a second, and
  /// only while the widget is on screen. Nothing runs per mouse move.
  private func startFollowing() {
    guard followTimer == nil else { return }
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.followPointer() }
    }
    timer.tolerance = 0.2
    RunLoop.main.add(timer, forMode: .common)
    followTimer = timer
  }

  private func stopFollowing() {
    followTimer?.invalidate()
    followTimer = nil
  }

  private static var reduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  private static func animate(_ duration: TimeInterval, _ changes: () -> Void) {
    guard !reduceMotion else { changes(); return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      changes()
    }
  }

  /// The screen under the pointer: the one you are working on.
  private static func pointerScreen() -> NSScreen? {
    screen(at: NSEvent.mouseLocation)
  }

  private static func screen(at point: CGPoint) -> NSScreen? {
    let screens = NSScreen.screens
    guard let i = DictationDock.screenIndex(for: point, in: screens.map(\.frame)) else { return NSScreen.main }
    return screens[i]
  }

  private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
    screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
  }

  private func followPointer() {
    guard let panel, panel.isVisible else { stopFollowing(); return }
    // A drag whose gesture was cut short (no end event): the button is up,
    // so finish it here rather than leave the widget frozen mid-drag.
    if dragOffset != nil {
      if NSEvent.pressedMouseButtons & 1 == 0 { drag(ended: true) }
      return
    }
    guard let screen = Self.pointerScreen() else { return }
    let moved = Self.displayID(screen) != screenID
    // Never leave it hanging off an edge (a screen change, a resize).
    let offscreen = !screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(panel.frame)
    guard moved || offscreen else { return }
    Self.animate(0.2) { layout(panel) }
  }

  /// Parks the widget on its edge of the pointer's screen, at its spot
  /// along that edge. It grows away from the edge.
  private func layout(_ panel: NSPanel) {
    guard let content = panel.contentView, let screen = Self.pointerScreen() else { return }
    screenID = Self.displayID(screen)
    let size = measure(content)
    let frame = DictationDock.frame(size: size, placement: placement, in: screen.visibleFrame, margin: Self.margin)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
  }

  /// The widget's size. A hosting view inside a window that once got a zero
  /// size can keep answering zero; then measure a fresh one, and never fall
  /// back to nothing (it would be placed as if it had no width).
  private func measure(_ content: NSView) -> CGSize {
    let size = content.fittingSize
    if size.width >= 1, size.height >= 1 { return size }
    let fresh = NSHostingView(rootView: DictationHUDView(model: model)).fittingSize
    if fresh.width >= 1, fresh.height >= 1 { return fresh }
    return model.edge.isVertical ? CGSize(width: 16, height: 88) : CGSize(width: 88, height: 16)
  }

  private static func loadPlacement() -> DictationDock.Placement {
    let defaults = UserDefaults.standard
    if let raw = defaults.string(forKey: placementKey), let placement = DictationDock.Placement(stored: raw) {
      return placement
    }
    // The older absolute position: keep its edge and spot.
    if let raw = defaults.string(forKey: legacyPositionKey) {
      let screens = NSScreen.screens
      if let placement = DictationDock.migrate(
        legacy: raw, frames: screens.map(\.frame), visibles: screens.map(\.visibleFrame)
      ) {
        defaults.set(placement.stored, forKey: placementKey)
        return placement
      }
    }
    return .standard
  }

  /// Follows the pointer with the widget's shape unchanged — swapping the
  /// view mid-drag would cancel the gesture. On release it docks on the
  /// nearest edge, where you let go.
  private func drag(ended: Bool) {
    guard let panel else { return }
    let mouse = NSEvent.mouseLocation
    if dragOffset == nil {
      dragOffset = CGPoint(x: mouse.x - panel.frame.midX, y: mouse.y - panel.frame.midY)
      model.dragging = true
    }
    guard let offset = dragOffset else { return }
    let center = CGPoint(x: mouse.x - offset.x, y: mouse.y - offset.y)
    let size = panel.frame.size
    panel.setFrame(NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), display: true)
    guard ended else { return }
    dragOffset = nil
    model.dragging = false

    let screens = NSScreen.screens
    guard let target = DictationDock.drop(
      at: center, frames: screens.map(\.frame), visibles: screens.map(\.visibleFrame)
    ) else { return }
    placement = target
    UserDefaults.standard.set(target.stored, forKey: Self.placementKey)
    model.edge = target.edge
    // The new shape is measured once SwiftUI has redrawn it.
    DispatchQueue.main.async { [weak self] in
      guard let self, let panel = self.panel else { return }
      Self.animate(0.18) { self.layout(panel) }
    }
  }
}

// MARK: - Style

/// The brand: black and chalk, hard edges, rec red only while recording.
private enum Voice {
  static let chalk = MenuPanelStyle.chalk
  static let rec = MenuPanelStyle.rec
  static let surface = Color(red: 8 / 255, green: 8 / 255, blue: 9 / 255).opacity(0.94)
  static let surfaceRaised = Color(red: 0x16 / 255, green: 0x16 / 255, blue: 0x18 / 255).opacity(0.96)
  static func ink(_ opacity: Double) -> Color { chalk.opacity(opacity) }
  static let hairline = ink(0.16)

  /// Instrument Sans' stand-in (the system face, as in the menu panel).
  static func sans(_ size: CGFloat, weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight) }
  /// Geist Mono's stand-in: numbers and keys.
  static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }

  /// The thin side of the bar and the status block.
  static let thickness: CGFloat = 22
  /// The live bar's length along the edge.
  static let liveLength: CGFloat = 132
  static let gap: CGFloat = 6
  /// Barely there, but enough for the window to take the pointer between
  /// the pieces (fully clear pixels let clicks fall through).
  static let catcher = Color.black.opacity(0.01)
}

/// A hard-edged box: fill and hairline.
private struct VoiceBox: ViewModifier {
  var fill: Color = Voice.surface
  var stroke: Color = Voice.hairline
  func body(content: Content) -> some View {
    content
      .background(Rectangle().fill(fill))
      .overlay(Rectangle().strokeBorder(stroke, lineWidth: 1))
  }
}

private extension View {
  func voiceBox(fill: Color = Voice.surface, stroke: Color = Voice.hairline) -> some View {
    modifier(VoiceBox(fill: fill, stroke: stroke))
  }
}

// MARK: - View

struct DictationHUDView: View {
  @ObservedObject var model: DictationHUDModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pointed: Launcher = .mic

  private enum Launcher { case mic, notes }

  private var vertical: Bool { model.edge.isVertical }

  var body: some View {
    content
      .fixedSize()
      .environment(\.colorScheme, .dark)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.phase)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.expanded)
  }

  @ViewBuilder private var content: some View {
    switch model.form {
    case .handle:
      handle
    case .launcher:
      docked(showsLabel: true) { launcher } label: { launcherLabel }
    case .live:
      docked(showsLabel: model.expanded) { liveBar } label: { statusLabel }
    case .status:
      docked(showsLabel: true) { statusBlock } label: { statusLabel }
    }
  }

  /// The bar on the edge, the label on the inward side of it.
  private func docked<Bar: View, Label: View>(
    showsLabel: Bool, @ViewBuilder bar: () -> Bar, @ViewBuilder label: () -> Label
  ) -> some View {
    let bar = bar()
    let label = label()
    return Group {
      switch model.edge {
      case .left:
        HStack(spacing: Voice.gap) { bar; if showsLabel { label } }
      case .right:
        HStack(spacing: Voice.gap) { if showsLabel { label }; bar }
      case .top:
        VStack(spacing: Voice.gap) { bar; if showsLabel { label } }
      case .bottom:
        VStack(spacing: Voice.gap) { if showsLabel { label }; bar }
      }
    }
    .background(Voice.catcher)
    .contentShape(Rectangle())
    .onHover { model.pointer(inside: $0) }
  }

  // MARK: Rest

  /// The slim handle hugging the edge, in a wider strip that is easy to hit.
  private var handle: some View {
    Rectangle()
      .fill(Voice.ink(0.55))
      .overlay(Rectangle().strokeBorder(Color.black.opacity(0.55), lineWidth: 1))
      .frame(width: vertical ? 6 : 64, height: vertical ? 64 : 6)
      .frame(width: vertical ? 14 : 88, height: vertical ? 88 : 14, alignment: edgeAlignment)
      .background(Voice.catcher)
      .contentShape(Rectangle())
      .onHover { model.pointer(inside: $0) }
      .gesture(dragGesture.exclusively(before: TapGesture().onEnded { model.onStartHandsFree() }))
      .help("Voice: hold ⌃ to dictate · click for hands-free · drag to another edge")
      .accessibilityElement()
      .accessibilityLabel("Voice")
      .accessibilityAddTraits(.isButton)
  }

  private var edgeAlignment: Alignment {
    switch model.edge {
    case .left: return .leading
    case .right: return .trailing
    case .top: return .top
    case .bottom: return .bottom
    }
  }

  // MARK: Launcher

  private var launcher: some View {
    let stack = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    return stack {
      micButton
      if model.onStartNotes != nil { notesButton }
    }
  }

  private var micButton: some View {
    let on = pointed == .mic
    return Image(systemName: "mic.fill")
      .font(.system(size: 17, weight: .medium))
      .foregroundStyle(Voice.ink(on ? 1 : 0.8))
      .frame(width: vertical ? 48 : 72, height: vertical ? 72 : 48)
      .voiceBox(fill: on ? Voice.surfaceRaised : Voice.surface, stroke: Voice.ink(on ? 0.4 : 0.16))
      .contentShape(Rectangle())
      .onHover { if $0 { pointed = .mic } }
      .gesture(dragGesture.exclusively(before: TapGesture().onEnded { model.onStartHandsFree() }))
      .help("Click for hands-free dictation · hold ⌃ anywhere · drag to move")
      .accessibilityElement()
      .accessibilityLabel("Dictate")
      .accessibilityAddTraits(.isButton)
  }

  private var notesButton: some View {
    let on = pointed == .notes
    return Button { model.onStartNotes?() } label: {
      Rectangle()
        .fill(Voice.rec)
        .frame(width: 12, height: 12)
        .frame(width: 48, height: 48)
        .voiceBox(fill: on ? Voice.surfaceRaised : Voice.surface, stroke: Voice.ink(on ? 0.4 : 0.16))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { if $0 { pointed = .notes } }
    .help("Record meeting notes")
    .accessibilityLabel("Take notes")
  }

  /// Names what the pointer is on, with its shortcut.
  private var launcherLabel: some View {
    HStack(spacing: 8) {
      if pointed == .notes {
        Text("Take notes").font(Voice.sans(12.5))
      } else {
        Text("Dictate").font(Voice.sans(12.5))
        Keycap("⌃")
      }
    }
    .labelBox()
  }

  // MARK: Live

  /// Listening (or taking notes): a thin bar, rec mark first, the voice drawn
  /// along it, and Stop when there is no key to let go of.
  private var liveBar: some View {
    let stack = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    let listening = model.phase == .listening
    let stoppable = model.phase == .meeting || model.locked
    return stack {
      RecMark(pulses: !reduceMotion)
      Waveform(levels: listening ? model.levels : [], vertical: vertical)
        .frame(width: vertical ? 14 : 84, height: vertical ? 84 : 14)
      if stoppable {
        stopButton(listening ? model.onStop : model.onStopMeeting, help: listening ? "Stop dictation" : "Stop and write the notes")
      }
    }
    .padding(vertical ? .vertical : .horizontal, 8)
    .frame(width: vertical ? Voice.thickness : nil, height: vertical ? nil : Voice.thickness)
    .frame(minWidth: vertical ? nil : Voice.liveLength, minHeight: vertical ? Voice.liveLength : nil)
    .voiceBox()
    .contentShape(Rectangle())
    .gesture(dragGesture)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(DictationHUDModel.statusTitle(for: model.phase, locked: model.locked))
  }

  private func stopButton(_ action: @escaping () -> Void, help: String) -> some View {
    Button(action: action) {
      Rectangle()
        .fill(Voice.chalk)
        .frame(width: 9, height: 9)
        .frame(width: 18, height: 18)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel("Stop")
  }

  // MARK: Status

  /// The passing states: a small block with the state's mark.
  private var statusBlock: some View {
    statusMark
      .frame(width: vertical ? Voice.thickness : 44, height: vertical ? 44 : Voice.thickness)
      .voiceBox()
      .contentShape(Rectangle())
      .gesture(dragGesture)
  }

  @ViewBuilder private var statusMark: some View {
    switch model.phase {
    case .transcribing, .refining:
      Working(vertical: vertical, animated: !reduceMotion)
    case .done:
      Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Voice.chalk)
    case .cancelled:
      Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Voice.ink(0.7))
    case .message:
      Text("!").font(Voice.mono(12).weight(.bold)).foregroundStyle(Voice.chalk)
    case .meetingSuggestion:
      Image(systemName: "video.fill").font(.system(size: 9)).foregroundStyle(Voice.ink(0.8))
    case .transcript:
      Image(systemName: "text.alignleft").font(.system(size: 9, weight: .semibold)).foregroundStyle(Voice.ink(0.8))
    case .idle, .listening, .meeting:
      EmptyView()
    }
  }

  /// The state in words, beside the bar.
  @ViewBuilder private var statusLabel: some View {
    let title = DictationHUDModel.statusTitle(for: model.phase, locked: model.locked)
    switch model.phase {
    case .listening:
      HStack(spacing: 8) {
        Text(title).font(Voice.sans(12.5))
        ElapsedTime(since: model.startedAt)
        if model.locked {
          Text("Stop").font(Voice.sans(11)).foregroundStyle(Voice.ink(0.5))
          Keycap("⌃")
        }
      }
      .labelBox()
    case .meeting:
      HStack(spacing: 8) {
        Text(title).font(Voice.sans(12.5))
        ElapsedTime(since: model.meetingStartedAt)
      }
      .labelBox()
    case .done(false):
      HStack(spacing: 8) {
        Text(title).font(Voice.sans(12.5))
        Keycap("⌘V")
      }
      .labelBox()
    case .cancelled(let until):
      cancelledLabel(title, until: until)
    case .meetingSuggestion:
      suggestionLabel(title)
    case .transcript(let text):
      TranscriptCard(text: text, refused: model.pasteRefused, onClose: model.onClose, onPaste: model.onPasteTranscript)
    case .message:
      Text(title).font(Voice.sans(12.5)).fixedSize().labelBox()
    default:
      Text(title).font(Voice.sans(12.5)).labelBox()
    }
  }

  /// Esc: nothing is pasted, but the dictation goes to History. Paste brings
  /// it back here and now; the line shows the time left to change your mind.
  private func cancelledLabel(_ title: String, until: Date) -> some View {
    let total = 5.0 // DictationController.undoWindow
    return HStack(spacing: 10) {
      Text(title).font(Voice.sans(12.5))
      Button(action: model.onUndoCancel) {
        Text("Paste")
          .font(Voice.sans(12))
          .foregroundStyle(Color.black)
          .padding(.horizontal, 10)
          .frame(height: 22)
          .background(Rectangle().fill(Voice.chalk))
      }
      .buttonStyle(.plain)
      .help("Transcribe and paste it after all")
    }
    .labelBox(trailing: 5)
    .overlay(alignment: .bottom) {
      TimelineView(.animation(minimumInterval: reduceMotion ? 0.5 : 1.0 / 30)) { context in
        let left = max(0, min(1, until.timeIntervalSince(context.date) / total))
        GeometryReader { geometry in
          Rectangle().fill(Voice.ink(0.7)).frame(width: geometry.size.width * left, height: 2)
        }
        .frame(height: 2)
      }
    }
  }

  /// A call started: offer to take notes. Never starts on its own.
  private func suggestionLabel(_ title: String) -> some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(Voice.sans(12.5)).fixedSize()
        Text("Take notes on this call?").font(Voice.sans(11, weight: .regular)).foregroundStyle(Voice.ink(0.55)).fixedSize()
      }
      Button(action: model.onAcceptMeeting) {
        Text("Start notes")
          .font(Voice.sans(12))
          .foregroundStyle(Color.black)
          .padding(.horizontal, 10)
          .frame(height: 24)
          .background(Rectangle().fill(Voice.chalk))
      }
      .buttonStyle(.plain)
      Button(action: model.onDismissMeeting) {
        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Voice.ink(0.6))
          .frame(width: 22, height: 22)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Not this time")
    }
    .labelBox(height: 44, trailing: 6)
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .global)
      .onChanged { _ in model.onDrag(false) }
      .onEnded { _ in model.onDrag(true) }
  }
}

private extension View {
  /// The label: one line of chalk on black, hard edges.
  func labelBox(height: CGFloat = 32, trailing: CGFloat = 12) -> some View {
    self
      .foregroundStyle(Voice.chalk)
      .lineLimit(1)
      .padding(.leading, 12)
      .padding(.trailing, trailing)
      .frame(height: height)
      .fixedSize()
      .voiceBox()
  }
}

/// A key, as printed on the keyboard.
private struct Keycap: View {
  let key: String
  init(_ key: String) { self.key = key }
  var body: some View {
    Text(key)
      .font(Voice.mono(10.5))
      .foregroundStyle(Voice.ink(0.8))
      .padding(.horizontal, 5)
      .frame(minWidth: 18, minHeight: 18)
      .overlay(Rectangle().strokeBorder(Voice.ink(0.25), lineWidth: 1))
  }
}

/// Recording: a red square, breathing slowly unless motion is reduced.
private struct RecMark: View {
  var pulses: Bool
  var body: some View {
    if pulses {
      TimelineView(.animation(minimumInterval: 1.0 / 20)) { context in
        let t = context.date.timeIntervalSinceReferenceDate
        Rectangle().fill(Voice.rec).frame(width: 6, height: 6).opacity(0.55 + 0.45 * (sin(t * 3) + 1) / 2)
      }
      .frame(width: 6, height: 6)
    } else {
      Rectangle().fill(Voice.rec).frame(width: 6, height: 6)
    }
  }
}

/// The voice along the bar: one hairline per moment, as long as the level,
/// oldest first (top to bottom upright, left to right flat).
private struct Waveform: View {
  var levels: [Float]
  var vertical: Bool

  var body: some View {
    Canvas { context, size in
      let count = max(levels.count, DictationHUDModel.waveformLength)
      let along = vertical ? size.height : size.width
      let across = vertical ? size.width : size.height
      let step = along / CGFloat(count)
      let line = max(1, min(1.5, step * 0.5))
      for i in 0..<count {
        let level = i < levels.count ? CGFloat(levels[i]) : 0
        let length = max(2, across * min(1, level * 1.4))
        let at = step * (CGFloat(i) + 0.5) - line / 2
        let rect = vertical
          ? CGRect(x: (across - length) / 2, y: at, width: length, height: line)
          : CGRect(x: at, y: (across - length) / 2, width: line, height: length)
        context.fill(Path(rect), with: .color(Voice.ink(level > 0.05 ? 0.95 : 0.35)))
      }
    }
  }
}

/// Transcribing: a chalk segment running along the block; still dots when
/// motion is reduced.
private struct Working: View {
  var vertical: Bool
  var animated: Bool

  var body: some View {
    if animated {
      TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
        let t = context.date.timeIntervalSinceReferenceDate
        let phase = CGFloat(t.truncatingRemainder(dividingBy: 1.1) / 1.1)
        GeometryReader { geometry in
          let along = vertical ? geometry.size.height : geometry.size.width
          let segment: CGFloat = 8
          let offset = (along + segment) * phase - segment
          Rectangle()
            .fill(Voice.chalk)
            .frame(width: vertical ? 2 : segment, height: vertical ? segment : 2)
            .offset(x: vertical ? (geometry.size.width - 2) / 2 : offset, y: vertical ? offset : (geometry.size.height - 2) / 2)
        }
        .clipped()
      }
      .padding(vertical ? .vertical : .horizontal, 6)
    } else {
      let stack = vertical ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
      stack {
        ForEach(0..<3, id: \.self) { _ in Rectangle().fill(Voice.ink(0.8)).frame(width: 2, height: 2) }
      }
    }
  }
}

/// m:ss under an hour; past it hours and minutes, no seconds ("1h 42m").
private struct ElapsedTime: View {
  let since: Date
  var body: some View {
    TimelineView(.periodic(from: since, by: 1)) { context in
      let seconds = max(0, Int(context.date.timeIntervalSince(since)))
      Text(Self.format(seconds))
        .font(Voice.mono(10.5))
        .foregroundStyle(Voice.ink(0.5))
        .monospacedDigit()
        .fixedSize()
    }
  }

  static func format(_ seconds: Int) -> String {
    guard seconds >= 3600 else { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
    let hours = seconds / 3600, minutes = (seconds % 3600) / 60
    return String(format: "%dh %02dm", hours, minutes)
  }
}

/// The text of a dictation that had nowhere to go: read it, copy it, or
/// click into a field and Paste — the card never takes the focus, so the
/// field you clicked keeps it.
private struct TranscriptCard: View {
  let text: String
  /// Paste found no field: the hint is spelled out.
  let refused: Bool
  let onClose: () -> Void
  let onPaste: (String) -> Void
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Text(refused ? "No text field in focus: click into one, then Paste" : "Click into a text field, then Paste")
          .font(Voice.sans(12, weight: refused ? .medium : .regular))
          .foregroundStyle(Voice.ink(refused ? 1 : 0.5))
        Spacer()
        Button(action: onClose) {
          Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            .frame(width: 24, height: 24)
            .overlay(Rectangle().strokeBorder(Voice.ink(0.2), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Close")
      }
      ScrollView {
        Text(text)
          .font(Voice.sans(14, weight: .regular))
          .foregroundStyle(Voice.ink(0.92))
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
      }
      .frame(maxHeight: 180)
      .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Spacer()
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
          copied = true
        } label: {
          Text(copied ? "Copied" : "Copy")
            .font(Voice.sans(13))
            .foregroundStyle(Voice.chalk)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .overlay(Rectangle().strokeBorder(Voice.ink(0.2), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        Button { onPaste(text) } label: {
          Text("Paste")
            .font(Voice.sans(13))
            .foregroundStyle(Color.black)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background(Rectangle().fill(Voice.chalk))
        }
        .buttonStyle(.plain)
        .help("Paste into the field you clicked")
      }
    }
    .padding(16)
    .frame(width: 400)
    .foregroundStyle(Voice.chalk)
    .voiceBox()
  }
}
