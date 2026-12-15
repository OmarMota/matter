//
//  MatterWidget.swift
//  Matter
//
//  The Matter widget: one small piece on a screen edge for recording and
//  for dictation, in Matter's dot language.
//  - At rest it is a slim tab flush against the edge, three grey dots.
//    Pointed at, it opens toward the middle of the screen with Record and
//    Dictate.
//  - One dot matrix lives through every state and morphs from one to the
//    next (see DotMatrix.swift); the shape grows and shrinks on a spring.
//    Recording: grey countdown, a red heart that beats with your voice
//    (click the time to stop, or Delete; Esc deletes), white orbit while
//    saving, green ripple when saved, a fold into the centre when deleted.
//    Dictation: a white heart that follows your voice, Tri Orbit while
//    transcribing, Radar Arc while polishing, a green ripple when pasted,
//    an amber bounce and the text to copy when there was nowhere to paste.
//  - Drag it to any edge and along it; it follows the pointer to the screen
//    you are working on. It never takes focus and is kept out of screen
//    sharing, screenshots and recordings.
//  The dictation still runs through DictationHUDController and its model;
//  this widget draws that model's states, and its own panel stays closed.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class MatterWidgetModel: ObservableObject {
  enum Recorder: Equatable {
    case idle, selecting, starting, recording, saving, saved, deleted
  }

  @Published var recorder: Recorder = .idle
  @Published var elapsed = "00:00"
  @Published var expanded = false
  @Published var dragging = false
  @Published var placement = DictationDock.Placement.standard
  @Published private(set) var hovering = false

  var onRecord: () -> Void = {}
  var onStop: () -> Void = {}
  var onDelete: () -> Void = {}
  var onDrag: (_ ended: Bool) -> Void = { _ in }

  private var collapseWork: DispatchWorkItem?

  /// Pointing at the widget opens it at once; leaving closes it a moment
  /// later, so crossing its edge does not make it flicker.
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

  /// A row was used: close, the way a menu does.
  func collapse() {
    collapseWork?.cancel()
    expanded = false
  }
}

@MainActor
final class MatterWidgetController {
  static let shared = MatterWidgetController()

  let model = MatterWidgetModel()
  private var panel: NSPanel?
  private var screenID: CGDirectDisplayID?
  private var followTimer: Timer?
  private var dragOffset: CGPoint?
  private var observations = Set<AnyCancellable>()
  private var screenObservation: NSObjectProtocol?
  private var lastState: RecordingState = .idle
  /// A Saved or Deleted moment is on screen until it ends.
  private var flashing = false
  private var flashWork: DispatchWorkItem?

  nonisolated private static let enabledKey = "matterWidget.enabled"
  private static let placementKey = "matterWidget.placement"

  /// The panel never changes size: the widget changes shape inside it, so a
  /// resize can never make it jump. The rest of it is clear, and clear
  /// pixels let clicks through to the windows below.
  static let canvas = CGSize(width: 460, height: 360)
  /// Room around the widget for its shadow (not on the docked side).
  static let room: CGFloat = 14
  /// The tab's length along the edge.
  static let tabLength: CGFloat = 44
  static let tabThickness: CGFloat = 9

  /// On by default. While it is on, the Voice widget's own panel and the
  /// floating bar under a recording stay hidden: this widget has both.
  nonisolated static var isEnabled: Bool {
    UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
  }

  private init() {
    let defaults = UserDefaults.standard
    // First run: where the Voice widget was.
    let stored = defaults.string(forKey: Self.placementKey) ?? defaults.string(forKey: "dictation.hud.placement")
    model.placement = stored.flatMap(DictationDock.Placement.init(stored:)) ?? .standard
    model.onDrag = { [weak self] ended in self?.drag(ended: ended) }
  }

  /// The voice level for the heart: the recording's while recording,
  /// otherwise the dictation's.
  static func voiceLevel() -> Double {
    let recorder = ScreenRecordingManager.shared
    if recorder.state == .recording { return Double(recorder.audioLevelMeter.level) }
    return Double(DictationController.shared.hud.model.level)
  }

  /// Puts the widget on screen and follows the recorder. `record` is the
  /// menu's Record Screen.
  func start(record: @escaping () -> Void) {
    guard Self.isEnabled, panel == nil else { return }
    model.onRecord = record
    model.onStop = { RecordingCoordinator.shared.stopFromStatusItem() }
    model.onDelete = { RecordingCoordinator.shared.deleteFromShortcut() }

    let recorder = ScreenRecordingManager.shared
    recorder.$state
      .combineLatest(RecordingCoordinator.shared.$isActive)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] state, active in self?.update(state: state, active: active) }
      .store(in: &observations)
    recorder.$elapsedSeconds
      .receive(on: DispatchQueue.main)
      .sink { [weak self] seconds in
        self?.model.elapsed = String(format: "%02d:%02d", seconds / 60, seconds % 60)
      }
      .store(in: &observations)

    screenObservation = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let panel = self.panel, self.dragOffset == nil else { return }
        self.layout(panel)
      }
    }

    let panel = makePanel()
    layout(panel)
    panel.orderFrontRegardless()
    startFollowing()
  }

  // MARK: - Recorder phase

  private func update(state: RecordingState, active: Bool) {
    let previous = lastState
    lastState = state
    switch state {
    case .preparing: setRecorder(.starting)
    case .recording, .paused: setRecorder(.recording)
    case .stopping: setRecorder(.saving)
    case .idle:
      // Saving goes through "stopping"; a deleted take goes straight to idle.
      if previous == .stopping {
        flash(.saved, for: 1.7)
      } else if previous == .recording || previous == .paused {
        flash(.deleted, for: 0.9)
      } else if !flashing {
        setRecorder(active ? .selecting : .idle)
      }
    }
  }

  private func setRecorder(_ phase: MatterWidgetModel.Recorder) {
    flashWork?.cancel()
    flashing = false
    if model.recorder != phase { model.recorder = phase }
  }

  /// Shows a closing moment, then settles back to rest.
  private func flash(_ phase: MatterWidgetModel.Recorder, for seconds: TimeInterval) {
    setRecorder(phase)
    flashing = true
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.flashing = false
      self.model.recorder = RecordingCoordinator.shared.isActive ? .selecting : .idle
    }
    flashWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  // MARK: - Panel

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: Self.canvas),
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
    let host = NSHostingView(rootView: MatterWidgetView(model: model, voice: DictationController.shared.hud.model))
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel
    return panel
  }

  /// Follows the pointer to another screen, two cheap checks a second.
  private func startFollowing() {
    guard followTimer == nil else { return }
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.followPointer() }
    }
    timer.tolerance = 0.2
    RunLoop.main.add(timer, forMode: .common)
    followTimer = timer
  }

  private func followPointer() {
    guard let panel else { return }
    // A drag whose gesture was cut short (no end event): the button is up,
    // so finish it here rather than leave the widget mid-drag.
    if dragOffset != nil {
      if NSEvent.pressedMouseButtons & 1 == 0 { drag(ended: true) }
      return
    }
    // Stay put while it is open: the pointer is on it.
    guard !model.expanded, let screen = Self.screen(at: NSEvent.mouseLocation) else { return }
    guard Self.displayID(screen) != screenID else { return }
    layout(panel)
  }

  private static func screen(at point: CGPoint) -> NSScreen? {
    let screens = NSScreen.screens
    guard let i = DictationDock.screenIndex(for: point, in: screens.map(\.frame)) else { return NSScreen.main }
    return screens[i]
  }

  private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
    screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
  }

  private func layout(_ panel: NSPanel) {
    guard let screen = Self.screen(at: NSEvent.mouseLocation) else { return }
    screenID = Self.displayID(screen)
    let frame = Self.frame(for: model.placement, in: screen.visibleFrame)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
  }

  /// The panel flush against its edge, placed so the tab sits at its spot
  /// along the edge; the widget grows from the tab toward the middle.
  static func frame(for placement: DictationDock.Placement, in visible: CGRect) -> CGRect {
    let size = canvas
    let half = tabLength / 2
    // Tab centre to the canvas end it is aligned to.
    let reach = half + room
    let inset: CGFloat = 4
    switch placement.edge {
    case .left, .right:
      let y = clamp(visible.minY + placement.fraction * visible.height, visible.minY + inset + half, visible.maxY - inset - half)
      let originY = growsTowardEnd(placement) ? y - reach : y + reach - size.height
      let originX = placement.edge == .left ? visible.minX : visible.maxX - size.width
      return CGRect(x: originX, y: originY, width: size.width, height: size.height)
    case .top, .bottom:
      let x = clamp(visible.minX + placement.fraction * visible.width, visible.minX + inset + half, visible.maxX - inset - half)
      let originX = growsTowardEnd(placement) ? x - reach : x + reach - size.width
      let originY = placement.edge == .bottom ? visible.minY : visible.maxY - size.height
      return CGRect(x: originX, y: originY, width: size.width, height: size.height)
    }
  }

  /// Which way along the edge the widget opens: toward the middle of the
  /// screen, so it never runs off the end. `towardEnd` is up on the side
  /// edges and right on the top and bottom ones.
  static func growsTowardEnd(_ placement: DictationDock.Placement) -> Bool {
    placement.fraction < 0.5
  }

  private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
    high < low ? low : min(max(value, low), high)
  }

  // MARK: - Drag

  /// Follows the pointer; on release it docks on the nearest edge of the
  /// screen you let go on, at that spot.
  private func drag(ended: Bool) {
    guard let panel else { return }
    let mouse = NSEvent.mouseLocation
    if dragOffset == nil {
      dragOffset = CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
      model.collapse()
      model.dragging = true
    }
    guard let offset = dragOffset else { return }
    panel.setFrameOrigin(CGPoint(x: mouse.x - offset.x, y: mouse.y - offset.y))
    guard ended else { return }
    dragOffset = nil
    model.dragging = false

    guard let screen = Self.screen(at: mouse) else { return }
    let target = DictationDock.Placement(nearest: mouse, in: screen.visibleFrame)
    UserDefaults.standard.set(target.stored, forKey: Self.placementKey)
    // The new edge and the new spot together: no animation in between.
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { model.placement = target }
    screenID = Self.displayID(screen)
    panel.setFrame(Self.frame(for: target, in: screen.visibleFrame), display: true)
  }
}

// MARK: - View

private enum Widget {
  static let surface = Color(red: 0x26 / 255, green: 0x26 / 255, blue: 0x28 / 255).opacity(0.97)
  static let hairline = Color.white.opacity(0.10)
  static let rowHover = Color.white.opacity(0.08)
  static let ink = Color.white.opacity(0.94)
  static let quiet = Color.white.opacity(0.5)
  static let chalk = MenuPanelStyle.chalk

  static let padding: CGFloat = 5
  static let rowHeight: CGFloat = 34
  static let icon: CGFloat = 20
  static let spring = Animation.spring(response: 0.34, dampingFraction: 0.86)

  static func title(_ size: CGFloat = 14) -> Font { .system(size: size, weight: .semibold) }
  static func mono(_ size: CGFloat = 14) -> Font { .system(size: size, weight: .semibold, design: .monospaced) }
}

struct MatterWidgetView: View {
  @ObservedObject var model: MatterWidgetModel
  @ObservedObject var voice: DictationHUDModel
  @State private var engine: DotMatrixEngine = {
    let engine = DotMatrixEngine()
    engine.level = { MatterWidgetController.voiceLevel() }
    return engine
  }()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// What the widget is showing: a recording comes first, then dictation.
  private enum Activity: Equatable {
    case rest
    case recorder(MatterWidgetModel.Recorder)
    case voice(DictationHUDModel.Phase)
  }

  private var activity: Activity {
    if model.recorder != .idle { return .recorder(model.recorder) }
    if voice.phase != .idle { return .voice(voice.phase) }
    return .rest
  }

  private enum Form { case tab, compact, open }

  private var form: Form {
    if activity == .rest { return model.expanded && !model.dragging ? .open : .tab }
    if model.expanded && !model.dragging { return .open }
    return alwaysLabelled ? .open : .compact
  }

  /// Passing dictation states say what happened without being pointed at.
  private var alwaysLabelled: Bool {
    guard case .voice(let phase) = activity else { return false }
    switch phase {
    case .listening: return voice.locked
    case .meeting: return false
    default: return true
    }
  }

  private var edge: DictationDock.Edge { model.placement.edge }
  private var vertical: Bool { edge.isVertical }

  // MARK: Body

  var body: some View {
    let shape = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
    VStack(alignment: .leading, spacing: 2) {
      primaryRow
      extraRows
    }
    .padding(Widget.padding)
    .opacity(form == .tab ? 0 : 1)
    .frame(
      width: form == .tab ? (vertical ? MatterWidgetController.tabThickness : MatterWidgetController.tabLength) : nil,
      height: form == .tab ? (vertical ? MatterWidgetController.tabLength : MatterWidgetController.tabThickness) : nil,
      alignment: .topLeading
    )
    .overlay { tabDots.opacity(form == .tab ? 1 : 0) }
    .background(shape.fill(Widget.surface))
    // The hairline's docked side sits just past the screen edge.
    .overlay(shape.inset(by: 0.5).stroke(Widget.hairline, lineWidth: 1).padding(edgeSide, -1))
    .clipShape(shape)
    .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
    .contentShape(Rectangle().inset(by: form == .tab ? -4 : 0))
    .onHover { model.pointer(inside: $0) }
    .gesture(dragGesture)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Matter")
    .animation(reduceMotion ? nil : Widget.spring, value: form)
    .animation(reduceMotion ? nil : Widget.spring, value: activity)
    .animation(reduceMotion ? nil : Widget.spring, value: voice.locked)
    .padding(roomEdges, MatterWidgetController.room)
    .frame(
      width: MatterWidgetController.canvas.width, height: MatterWidgetController.canvas.height,
      alignment: canvasAlignment
    )
    .environment(\.colorScheme, .dark)
  }

  // MARK: Rows

  private struct Primary {
    var motion: DotMatrixMotion
    var ink: DotMatrixInk
    var title: String
    var monospaced = false
    var action: (() -> Void)?
    var help: String?
  }

  private var primary: Primary {
    switch activity {
    case .rest:
      return Primary(motion: .disc, ink: .rec, title: "Record", action: model.onRecord, help: "Record the screen")
    case .recorder(let phase):
      switch phase {
      case .idle, .selecting: return Primary(motion: .disc, ink: .quiet, title: "Choose an area…")
      case .starting: return Primary(motion: .fill, ink: .quiet, title: "Starting…")
      case .recording:
        return Primary(motion: .heart, ink: .rec, title: model.elapsed, monospaced: true, action: model.onStop, help: "Stop recording")
      case .saving: return Primary(motion: .orbit, ink: .chalk, title: "Saving…")
      case .saved: return Primary(motion: .ripple, ink: .ok, title: "Saved")
      case .deleted: return Primary(motion: .vanish, ink: .quiet, title: "Deleted")
      }
    case .voice(let phase):
      let title = DictationHUDModel.statusTitle(for: phase, locked: voice.locked)
      switch phase {
      case .idle: return Primary(motion: .disc, ink: .quiet, title: title)
      case .listening: return Primary(motion: .heart, ink: .chalk, title: title)
      case .meeting: return Primary(motion: .heart, ink: .rec, title: title)
      case .transcribing: return Primary(motion: .orbit, ink: .chalk, title: title)
      case .refining: return Primary(motion: .radar, ink: .chalk, title: title)
      case .done: return Primary(motion: .ripple, ink: .ok, title: title)
      case .cancelled: return Primary(motion: .vanish, ink: .quiet, title: title)
      case .message: return Primary(motion: .disc, ink: .warn, title: title)
      case .meetingSuggestion: return Primary(motion: .disc, ink: .chalk, title: title)
      case .transcript: return Primary(motion: .miss, ink: .warn, title: title)
      }
    }
  }

  /// The first row: the one dot matrix that lives through every state.
  private var primaryRow: some View {
    let row = primary
    // Even on both sides while it is only the dots.
    return RowView(enabled: row.action != nil, help: row.help ?? row.title, trailing: form == .open ? 10 : 7) {
      model.collapse()
      row.action?()
    } label: {
      DotMatrixView(engine: engine, motion: row.motion, ink: row.ink, size: Widget.icon)
      if form == .open {
        Text(row.title)
          .font(row.monospaced ? Widget.mono() : Widget.title())
          .foregroundStyle(row.action == nil && activity != .rest ? Widget.ink.opacity(0.75) : Widget.ink)
          .contentTransition(.numericText())
          .lineLimit(1)
          .fixedSize()
          .transition(.opacity)
        trailing.transition(.opacity)
      }
    }
    .accessibilityLabel(row.monospaced ? "Stop recording, \(row.title)" : row.title)
    // Esc: the time left to change your mind, under the row. An overlay, so
    // it takes the row's width and never widens the widget.
    .overlay(alignment: .bottomLeading) {
      if case .voice(.cancelled(let until)) = activity, form == .open {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.5 : 1.0 / 30)) { context in
          let left = max(0, min(1, until.timeIntervalSince(context.date) / 5))
          GeometryReader { geometry in
            Capsule().fill(Widget.quiet).frame(width: geometry.size.width * left, height: 2)
          }
        }
        .frame(height: 2)
        .padding(.horizontal, 7)
        .offset(y: 1)
      }
    }
  }

  /// What sits after the title on the first row.
  @ViewBuilder private var trailing: some View {
    switch activity {
    case .rest:
      EmptyView()
    case .recorder:
      EmptyView()
    case .voice(let phase):
      switch phase {
      case .listening:
        ElapsedTime(since: voice.startedAt)
      case .meeting:
        ElapsedTime(since: voice.meetingStartedAt)
      case .done(false):
        KeycapGroup("⌘", "V")
      case .cancelled:
        Button(action: voice.onUndoCancel) { pill("Paste") }
          .buttonStyle(.plain)
          .help("Transcribe and paste it after all")
      default:
        EmptyView()
      }
    }
  }

  @ViewBuilder private var extraRows: some View {
    if form == .open {
      switch activity {
      case .rest:
        if voice.available {
          RowView(enabled: true, help: "Click for hands-free dictation · hold ⌃ anywhere") {
            model.collapse()
            voice.onStartHandsFree()
          } label: {
            symbol("mic.fill")
            Text("Dictate").font(Widget.title()).foregroundStyle(Widget.ink).fixedSize()
            Keycap("⌃")
          }
          .accessibilityLabel("Dictate")
          .transition(.opacity)
        }
      case .recorder(.recording):
        RowView(enabled: true, help: "Delete recording") {
          model.collapse()
          model.onDelete()
        } label: {
          symbol("trash")
          Text("Delete").font(Widget.title()).foregroundStyle(Widget.ink).fixedSize()
        }
        .accessibilityLabel("Delete recording")
        .transition(.opacity)
      case .recorder:
        EmptyView()
      case .voice(let phase):
        voiceRows(phase)
      }
    }
  }

  @ViewBuilder private func voiceRows(_ phase: DictationHUDModel.Phase) -> some View {
    switch phase {
    case .listening where voice.locked:
      RowView(enabled: true, help: "Stop dictation") {
        voice.onStop()
      } label: {
        stopMark
        Text("Stop").font(Widget.title()).foregroundStyle(Widget.ink).fixedSize()
        Keycap("⌃")
      }
      .accessibilityLabel("Stop dictation")
      .transition(.opacity)
    case .meeting:
      RowView(enabled: true, help: "Stop and write the notes") {
        model.collapse()
        voice.onStopMeeting()
      } label: {
        stopMark
        Text("Stop and write notes").font(Widget.title()).foregroundStyle(Widget.ink).fixedSize()
      }
      .accessibilityLabel("Stop and write the notes")
      .transition(.opacity)
    case .meetingSuggestion:
      VStack(alignment: .leading, spacing: 8) {
        Text("Take notes on this call?")
          .font(.system(size: 12)).foregroundStyle(Widget.quiet).fixedSize()
        HStack(spacing: 8) {
          Button(action: voice.onAcceptMeeting) { pill("Start notes") }.buttonStyle(.plain)
          Button(action: voice.onDismissMeeting) {
            Text("Not now").font(.system(size: 12, weight: .medium)).foregroundStyle(Widget.quiet)
              .padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 7)
      .padding(.bottom, 5)
      .transition(.opacity)
    case .transcript(let text):
      NowhereToPasteCard(text: text, refused: voice.pasteRefused, onClose: voice.onClose, onPaste: voice.onPasteTranscript)
        .transition(.opacity)
    default:
      EmptyView()
    }
  }

  // MARK: Pieces

  private var tabDots: some View {
    let stack = vertical ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
    return stack {
      ForEach(0..<3, id: \.self) { _ in Circle().fill(Widget.quiet).frame(width: 3, height: 3) }
    }
  }

  private func symbol(_ name: String) -> some View {
    Image(systemName: name)
      .font(.system(size: 15, weight: .medium))
      .foregroundStyle(Widget.ink)
      .frame(width: Widget.icon, height: Widget.icon)
  }

  private var stopMark: some View {
    RoundedRectangle(cornerRadius: 2).fill(Widget.ink).frame(width: 10, height: 10)
      .frame(width: Widget.icon, height: Widget.icon)
  }

  private func pill(_ title: String) -> some View {
    Text(title)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(Color.black)
      .padding(.horizontal, 10)
      .frame(height: 24)
      .background(Capsule().fill(Widget.chalk))
      .contentShape(Capsule())
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .global)
      .onChanged { _ in model.onDrag(false) }
      .onEnded { _ in model.onDrag(true) }
  }

  // MARK: Geometry

  /// Square on the docked side, rounded away from it.
  private var radii: RectangleCornerRadii {
    let r: CGFloat = switch form {
    case .tab: 6
    case .compact: (Widget.rowHeight + Widget.padding * 2) / 2
    case .open: 14
    }
    switch edge {
    case .left: return RectangleCornerRadii(topLeading: 0, bottomLeading: 0, bottomTrailing: r, topTrailing: r)
    case .right: return RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: 0, topTrailing: 0)
    case .top: return RectangleCornerRadii(topLeading: 0, bottomLeading: r, bottomTrailing: r, topTrailing: 0)
    case .bottom: return RectangleCornerRadii(topLeading: r, bottomLeading: 0, bottomTrailing: 0, topTrailing: r)
    }
  }

  private var edgeSide: Edge.Set {
    switch edge {
    case .left: .leading
    case .right: .trailing
    case .top: .top
    case .bottom: .bottom
    }
  }

  /// Shadow room on every side but the docked one.
  private var roomEdges: Edge.Set { Edge.Set.all.subtracting(edgeSide) }

  /// Against the docked edge, at the end of the canvas the tab sits at.
  private var canvasAlignment: Alignment {
    let towardEnd = MatterWidgetController.growsTowardEnd(model.placement)
    switch edge {
    case .left: return towardEnd ? .bottomLeading : .topLeading
    case .right: return towardEnd ? .bottomTrailing : .topTrailing
    case .top: return towardEnd ? .topLeading : .topTrailing
    case .bottom: return towardEnd ? .bottomLeading : .bottomTrailing
    }
  }

  private struct RowView<Label: View>: View {
    let enabled: Bool
    let help: String
    var trailing: CGFloat = 10
    let perform: () -> Void
    @ViewBuilder let label: Label

    @State private var hovered = false

    var body: some View {
      HStack(spacing: 10) { label }
        .padding(.leading, 7)
        .padding(.trailing, trailing)
        .frame(height: Widget.rowHeight)
        .background(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(hovered && enabled ? Widget.rowHover : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { if enabled { perform() } }
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(enabled ? .isButton : [])
    }
  }
}

/// A dictation with nowhere to go: read it, copy it, or click into a field
/// and Paste (the widget never takes the focus, so the field you clicked
/// keeps it). Rounded like the widget it sits in; the close button, Copy and
/// Paste line up on the same right edge.
private struct NowhereToPasteCard: View {
  let text: String
  /// Paste found no field: the hint is spelled out.
  let refused: Bool
  let onClose: () -> Void
  let onPaste: (String) -> Void
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 10) {
        Text(refused ? "No text field in focus: click into one, then Paste" : "Click into a text field, then Paste")
          .font(.system(size: 12, weight: refused ? .semibold : .regular))
          .foregroundStyle(Widget.ink.opacity(refused ? 1 : 0.55))
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Widget.ink.opacity(0.7))
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.white.opacity(0.08)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Close")
        .accessibilityLabel("Close")
      }
      ScrollView {
        Text(text)
          .font(.system(size: 14))
          .foregroundStyle(Widget.ink)
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
          .padding(12)
      }
      .frame(maxHeight: 180)
      .fixedSize(horizontal: false, vertical: true)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.25)))
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
          copied = true
        } label: {
          Text(copied ? "Copied" : "Copy")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Widget.ink)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Capsule().fill(Color.white.opacity(0.10)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        Button { onPaste(text) } label: {
          Text("Paste")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.black)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Capsule().fill(Widget.chalk))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Paste into the field you clicked")
      }
    }
    .padding(.horizontal, 7)
    .padding(.top, 4)
    .padding(.bottom, 7)
    .frame(width: 380)
  }
}
