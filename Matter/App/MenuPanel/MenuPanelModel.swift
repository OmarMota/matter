//
//  MenuPanelModel.swift
//  Matter
//
//  What the menu panel shows: its rows (built by AppStatusBarController from
//  the same shortcuts and visibility the classic menu uses), the recording
//  in progress with its mic level, and which row is highlighted.
//

import Combine
import SwiftUI

/// Everything a panel row, tile or button can do. The status bar controller
/// maps each one to the action the classic menu item runs.
enum MenuPanelAction: Hashable {
  case openBase
  case captureArea
  case captureAreaAnnotate
  case captureFullscreen
  case captureOCR
  case toggleMoreCaptures
  case captureActiveWindow
  case scrollingCapture
  case captureObjectCutout
  case captureSmartElement
  case captureDelayed
  case captureApplication
  case recordScreen
  case recordApplication
  case recordMeeting
  case pauseResumeRecording
  case stopRecording
  case browserStudio
  case cameraStudio
  case soundStudio
  case videoEditor
  case videoProducer
  case videoLibrary
  case history
  case clipboard
  case compress
  #if MATTER_PERSONAL || DEBUG
  case downloadVideo
  #endif
  case grantPermission
  case whatsNew
  case settings
  case quit

  /// Actions that change the panel itself instead of leaving it.
  var keepsPanelOpen: Bool {
    self == .toggleMoreCaptures || self == .pauseResumeRecording
  }
}

/// One row, tile or button.
struct MenuPanelItem: Identifiable, Equatable {
  let action: MenuPanelAction
  let icon: DotIconName
  let title: String
  /// What it does, in a sentence: shown under the list while hovered.
  var detail: String? = nil
  var keys = KeyCombo(groups: [])
  var isEnabled = true

  var id: MenuPanelAction { action }
}

/// The panel's fixed layout, filled from the user's menu bar settings:
/// items hidden there are left out here.
struct MenuPanelContent: Equatable {
  /// Capture rows; the Capture Area row is drawn as the primary row.
  var captures: [MenuPanelItem] = []
  /// The rest of the captures, under "More captures".
  var moreCaptures: [MenuPanelItem] = []
  var recordScreen: MenuPanelItem?
  var recordApplication: MenuPanelItem?
  /// Meeting notes: records the call's audio, both sides.
  var recordMeeting: MenuPanelItem?
  var studios: [MenuPanelItem] = []
  /// Matter's video editor, and Video Producer with its animation library.
  var video: [MenuPanelItem] = []
  /// Browser Studio, a slim row after the video tiles: the least used of the studios.
  var browserStudio: MenuPanelItem?
  var library: [MenuPanelItem] = []
  /// Slim rows above the foot when relevant (permission, What's New).
  var extras: [MenuPanelItem] = []
  var settings = MenuPanelItem(action: .settings, icon: .settings, title: "")
  var quit = MenuPanelItem(action: .quit, icon: .quit, title: "")
}

/// The recording the panel shows in place of Record Screen.
enum MenuPanelRecording: Equatable {
  case none
  /// The screen recorder: pausable.
  case screen(paused: Bool, elapsed: String)
  /// An audio recording (meeting notes, a Camera Studio take): stop only.
  case audio(title: String, elapsed: String)

  var isActive: Bool { self != .none }

  var isPaused: Bool {
    if case .screen(let paused, _) = self { return paused }
    return false
  }
}

/// A live reading the panel polls while it is open.
struct MenuPanelLiveState: Equatable {
  var recording: MenuPanelRecording = .none
  /// Microphone level in dBFS, nil when the mic isn't being recorded.
  var microphoneDecibels: Float?
}

@MainActor
final class MenuPanelModel: ObservableObject {
  enum Phase {
    /// Before the open animation (and after the close one).
    case entering
    case open
    case leaving
  }

  @Published var content = MenuPanelContent()
  @Published var phase: Phase = .entering
  @Published var isMoreExpanded = false
  /// The row under the pointer or chosen with the arrow keys.
  @Published var highlighted: MenuPanelAction?
  @Published private(set) var live = MenuPanelLiveState()
  /// The last mic levels, 0…1, oldest first.
  @Published private(set) var micHistory: [Float] = Array(repeating: 0, count: MenuPanelModel.micHistoryLength)
  /// "449 MB · 267 FILES", nil until measured.
  @Published var storageSummary: String?
  /// Where the panel grows from: the status item, in panel coordinates.
  @Published var anchor: UnitPoint = .topTrailing

  static let micHistoryLength = 120

  /// The record disc: one dot matrix from Record Screen to the recording
  /// block and back, so it morphs instead of being swapped. It beats with
  /// the microphone.
  let recordEngine = DotMatrixEngine()

  init() {
    recordEngine.level = { [weak self] in Double(self?.micHistory.last ?? 0) }
  }

  /// The hovered item's one-line explanation.
  var highlightedDetail: String? {
    guard let highlighted else { return nil }
    let c = content
    let all = c.captures + c.moreCaptures + [c.recordScreen, c.recordApplication, c.recordMeeting, c.browserStudio].compactMap { $0 } + c.studios + c.library
    return all.first { $0.action == highlighted }?.detail
  }

  var perform: (MenuPanelAction) -> Void = { _ in }

  /// Reads the recording state and mic level; set by the status bar controller.
  var readLiveState: () -> MenuPanelLiveState = { MenuPanelLiveState() }
  private var pollTimer: Timer?

  // MARK: - Live state

  func startPolling() {
    poll()
    pollTimer?.invalidate()
    pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.poll() }
    }
  }

  func stopPolling() {
    pollTimer?.invalidate()
    pollTimer = nil
  }

  private func poll() {
    let state = readLiveState()
    if state.recording != live.recording {
      if !state.recording.isActive {
        micHistory = Array(repeating: 0, count: Self.micHistoryLength)
      }
      if let highlighted, !focusOrder.contains(highlighted) { self.highlighted = nil }
    }
    live = state
    guard state.recording.isActive else { return }
    var history = micHistory
    history.removeFirst()
    history.append(Self.normalizedLevel(state.recording.isPaused ? nil : state.microphoneDecibels))
    micHistory = history
  }

  /// Maps dBFS to the waveform's 0…1 (−55…−5 dB, like Camera Studio's meter).
  nonisolated static func normalizedLevel(_ decibels: Float?) -> Float {
    guard let decibels else { return 0 }
    return min(1, max(0, (decibels + 55) / 50))
  }

  /// Sets the live state directly (previews and rendering tests).
  func setLiveStateForPreview(_ state: MenuPanelLiveState, history: [Float]? = nil) {
    live = state
    if let history { micHistory = history }
  }

  // MARK: - Keyboard

  /// Highlightable items in reading order, for the arrow keys.
  var focusOrder: [MenuPanelAction] {
    var order = content.captures.map(\.action)
    if !content.moreCaptures.isEmpty {
      order.append(.toggleMoreCaptures)
      if isMoreExpanded { order += content.moreCaptures.map(\.action) }
    }
    if live.recording.isActive {
      if case .screen = live.recording { order.append(.pauseResumeRecording) }
      order.append(.stopRecording)
    } else {
      if let item = content.recordScreen { order.append(item.action) }
      if let item = content.recordApplication { order.append(item.action) }
      if let item = content.recordMeeting { order.append(item.action) }
    }
    order += content.studios.map(\.action)
    if let item = content.browserStudio { order.append(item.action) }
    order += content.library.map(\.action)
    order += content.extras.map(\.action)
    order += [content.settings.action, content.quit.action]
    return order.filter { isEnabled($0) }
  }

  func isEnabled(_ action: MenuPanelAction) -> Bool {
    let all = content.captures + content.moreCaptures + content.studios + content.library + content.extras
      + [content.recordScreen, content.recordApplication, content.recordMeeting, content.browserStudio].compactMap { $0 }
    return all.first { $0.action == action }?.isEnabled ?? true
  }

  /// Moves the highlight one step through `focusOrder`.
  func moveHighlight(by step: Int) {
    let order = focusOrder
    guard !order.isEmpty else { return }
    guard let current = highlighted, let index = order.firstIndex(of: current) else {
      highlighted = step > 0 ? order.first : order.last
      return
    }
    highlighted = order[(index + step + order.count) % order.count]
  }
}
