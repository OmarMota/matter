//
//  AppStatusBarController.swift
//  Matter
//
//  Manages the NSStatusItem for menu-driven capture actions and live recording status.
//  A click opens Matter's menu panel (MenuPanel/) or, when chosen in
//  Settings › Menu Bar, the classic system menu built here.
//

import AppKit
import Carbon
import Combine
import SwiftUI

@MainActor
final class AppStatusBarController: ObservableObject {

  static let shared = AppStatusBarController()

  // MARK: - Properties

  private var statusItem: NSStatusItem?
  private var cancellables = Set<AnyCancellable>()
  private let recorder = ScreenRecordingManager.shared
  private let audioActivity = AudioRecordingActivity.shared
  /// Ticks the menu bar time while an audio-only recording runs.
  private var audioElapsedTimer: Timer?
  private let menuBarCustomizationStore = MenuBarCustomizationStore.shared
  private let menuBarIconRenderer = MenuBarIconRenderer.shared
  private var cachedIdleStatusImage: NSImage?
  private var cachedIdleStatusStyle: MenuBarIconStyle?
  private var cachedCustomIconDate: Date?
  /// 0 = the mark, 1 = the REC badge; animated between them when a
  /// recording starts or ends.
  private var recordingMorph: CGFloat = 0
  private var recordingMorphTimer: Timer?
  private var menu: NSMenu?
  /// The panel a click opens when the menu style is Panel.
  private lazy var menuPanel: MenuPanelController = makeMenuPanel()
  private var didDetectCrash = false

  // Dependencies injected after setup
  private var viewModel: ScreenCaptureViewModel?

  var screenCaptureViewModel: ScreenCaptureViewModel? {
    viewModel
  }

  // Track if we elevated activation policy for Settings window
  private var didElevateForSettings = false
  private weak var trackedPreferencesWindow: NSWindow?
  private var trackedPreferencesExcludedWindowID: CGWindowID?
  private var pendingPreferencesWindowTrackingWorkItem: DispatchWorkItem?

  // Processing indicator (OCR, etc.)
  private var processingSpinner: NSProgressIndicator?
  private(set) var isProcessing = false

  private init() {}

  // MARK: - Public API

  /// Setup the status bar item with required dependencies
  func setup(viewModel: ScreenCaptureViewModel, didCrash: Bool = false) {
    self.viewModel = viewModel
    self.didDetectCrash = didCrash

    syncStatusItemVisibility()
    buildMenu()
    observeRecordingState()
    MatterWidgetController.shared.start { [weak self] in self?.recordScreenAction() }

    // Pre-allocate area selection windows for instant activation (<150ms)
    AreaSelectionController.shared.prepareWindowPool()
    DiagnosticLogger.shared.log(
      .info,
      .ui,
      "Status bar item initialized",
      context: ["previousCrashPrompt": didCrash ? "true" : "false"]
    )
  }

  func stopRecording() {
    RecordingCoordinator.shared.stopFromStatusItem()
  }

  /// Show or hide a processing spinner on the menu bar icon (e.g. during OCR).
  /// The spinner runs on Core Animation so it stays animated even when the main thread is briefly busy.
  func setProcessing(_ active: Bool) {
    guard active != isProcessing else { return }
    isProcessing = active

    guard let button = statusItem?.button else { return }

    if active {
      // Swap to a transparent placeholder of the same size to preserve layout
      if let icon = button.image {
        let placeholder = NSImage(size: icon.size)
        placeholder.isTemplate = true
        button.image = placeholder
      }

      // Create a spinning indicator sized to match the icon
      let size: CGFloat = 16
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      spinner.isDisplayedWhenStopped = false
      spinner.frame = CGRect(
        x: (button.bounds.width - size) / 2,
        y: (button.bounds.height - size) / 2,
        width: size,
        height: size
      )
      spinner.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
      button.addSubview(spinner)
      spinner.startAnimation(nil)
      processingSpinner = spinner

      DiagnosticLogger.shared.log(.debug, .ui, "Status bar processing indicator started")
    } else {
      processingSpinner?.stopAnimation(nil)
      processingSpinner?.removeFromSuperview()
      processingSpinner = nil

      // Restore original icon
      button.image = idleStatusImage
      DiagnosticLogger.shared.log(.debug, .ui, "Status bar processing indicator stopped")
    }
  }

  // MARK: - Private Setup

  func setMenuBarIconVisible(_ visible: Bool) {
    UserDefaults.standard.set(visible, forKey: PreferencesKeys.showMenuBarIcon)
    syncStatusItemVisibility()
  }

  var isMenuBarIconVisible: Bool {
    statusItem != nil
  }

  private func syncStatusItemVisibility() {
    let shouldShow = UserDefaults.standard.object(forKey: PreferencesKeys.showMenuBarIcon) as? Bool ?? true

    if shouldShow {
      setupStatusItem()
    } else {
      removeStatusItem()
    }
  }

  private func setupStatusItem() {
    guard statusItem == nil else {
      renderStatusItem()
      return
    }

    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    if let button = statusItem?.button {
      button.imagePosition = .imageLeading
      button.target = self
      button.action = #selector(statusBarButtonClicked(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      renderStatusItem()
    }
  }

  private func removeStatusItem() {
    guard let statusItem else { return }
    processingSpinner?.stopAnimation(nil)
    processingSpinner?.removeFromSuperview()
    processingSpinner = nil
    isProcessing = false
    NSStatusBar.system.removeStatusItem(statusItem)
    self.statusItem = nil
  }

  @objc private func statusBarButtonClicked(_ sender: NSStatusBarButton) {
    guard let event = NSApp.currentEvent else { return }
    switch event.type {
    case .leftMouseUp:
      // With the hover bar hidden during recording, a left-click stops immediately
      // (macOS ⌘⇧5 parity). Right-click still opens the full menu.
      if isMenuBarActingAsStopControl {
        DiagnosticLogger.shared.log(.debug, .ui, "Status bar direct stop (hover bar hidden)")
        stopRecording()
        return
      }
      // While the screen records, the item is a stop button.
      if isScreenRecording {
        DiagnosticLogger.shared.log(.debug, .ui, "Status bar stop button clicked")
        stopRecording()
        return
      }
      showMenuOrPanel(trigger: "leftMouseUp")
    case .rightMouseUp:
      showMenuOrPanel(trigger: "rightMouseUp")
    default:
      break
    }
  }

  private func showMenuOrPanel(trigger: String) {
    let style = menuBarCustomizationStore.menuStyle
    DiagnosticLogger.shared.log(
      .debug, .ui, "Status bar menu opened", context: ["event": trigger, "style": style.rawValue]
    )
    switch style {
    case .panel: toggleMenuPanel()
    case .classic: showMenu()
    }
  }

  private func showMenu() {
    guard let button = statusItem?.button else { return }
    buildMenu()  // Rebuild to update state
    statusItem?.menu = menu
    button.performClick(nil)
    statusItem?.menu = nil  // Reset to allow custom click handling
  }

  // MARK: - Recording UI Preferences

  /// Whether the floating recording controls bar is shown during recording.
  /// When hidden, the menu bar becomes the primary stop control (macOS ⌘⇧5 parity).
  /// Shared source of truth with `RecordingCoordinator` via `RecordingToolbarPreferences`.
  private var isHoverBarVisible: Bool {
    RecordingToolbarPreferences.hoverBarVisible()
  }

  /// Whether the elapsed recording time is shown next to the menu bar icon. Defaults to `true`.
  private var showsRecordingTimeOnMenuBar: Bool {
    RecordingToolbarPreferences.showTimeOnMenuBar()
  }

  /// Screen recording is running (or paused).
  private var isScreenRecording: Bool {
    recorder.state == .recording || recorder.state == .paused
  }

  /// An audio recording that shows in the menu bar (a Camera Studio take).
  /// Meeting notes don't: the badge would give them away in a shared screen.
  private var isShowingAudioRecording: Bool {
    audioActivity.current?.showsInMenuBar == true
  }

  /// Something is being recorded: the screen, or audio such as a take.
  /// Either one turns the menu bar item into the red REC badge.
  private var isShowingRecording: Bool {
    isScreenRecording || isShowingAudioRecording
  }

  /// The state and time the menu bar shows: the screen recorder's, else the
  /// audio recording's.
  private var displayedRecording: (state: RecordingState, duration: String) {
    if !isScreenRecording, isShowingAudioRecording {
      return (.recording, audioActivity.formattedDuration)
    }
    return (recorder.state, recorder.formattedDuration)
  }

  /// True while the menu bar item acts as the direct stop control
  /// (recording/paused AND the hover bar is hidden).
  private var isMenuBarActingAsStopControl: Bool {
    (recorder.state == .recording || recorder.state == .paused) && !isHoverBarVisible
  }

  // MARK: - State Observation

  private func observeRecordingState() {
    recorder.$state
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.renderStatusItem()
        self?.syncTrackedPreferencesWindowExclusion()
      }
      .store(in: &cancellables)

    recorder.$elapsedSeconds
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.renderStatusItem()
      }
      .store(in: &cancellables)

    audioActivity.$current
      .receive(on: RunLoop.main)
      .sink { [weak self] recording in
        guard let self else { return }
        audioElapsedTimer?.invalidate()
        audioElapsedTimer = nil
        if recording != nil {
          audioElapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderStatusItem() }
          }
        }
        renderStatusItem()
      }
      .store(in: &cancellables)

    // Re-render when recording UI preferences change (e.g. toggled in Settings mid-recording).
    NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.scheduleRenderStatusItem()
      }
      .store(in: &cancellables)
  }

  private var isStatusItemRenderScheduled = false

  /// Coalesce bursts of UserDefaults changes (e.g. slider drags) into one
  /// status-item render per runloop (see issue #335).
  private func scheduleRenderStatusItem() {
    guard !isStatusItemRenderScheduled else { return }
    isStatusItemRenderScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      isStatusItemRenderScheduled = false
      renderStatusItem()
    }
  }

  private func renderStatusItem() {
    guard let button = statusItem?.button else { return }
    // While recording, the mark turns into the red REC badge (it is also the stop
    // control when the hover bar is hidden: a click stops, as with ⌘⇧5).
    // Audio recordings show the same badge, except meeting notes.
    animateRecordingMorph(to: isShowingRecording ? 1 : 0)
    if recordingMorph > 0 {
      // A screen recording turns it into a stop button instead (left click
      // stops, right click opens the menu): narrow, so it isn't pushed behind
      // the notch next to macOS's own recording indicator.
      button.image = isScreenRecording
        ? menuBarIconRenderer.stopButton(progress: recordingMorph)
        : menuBarIconRenderer.recordingBadge(progress: recordingMorph, paused: recorder.state == .paused)
    } else {
      button.image = idleStatusImage
    }
    // The item (stop button included) never shows up in a screen recording,
    // even when Matter's own windows are let into it.
    button.window?.sharingType = isScreenRecording ? .none : .readOnly
    button.contentTintColor = nil
    let shown = displayedRecording
    button.attributedTitle = statusItemAttributedTitle(for: shown.state, duration: shown.duration)
    button.toolTip = statusItemTooltip(for: shown.state, duration: shown.duration)
  }

  /// Pure decision for the menu bar title text. Empty when the time display is off or there is
  /// nothing to show. Extracted for deterministic testing of the optional-time gating.
  nonisolated static func menuBarTitleString(
    for state: RecordingState,
    duration: String,
    showTime: Bool
  ) -> String {
    guard showTime else { return "" }
    switch state {
    case .recording:
      return duration
    case .paused:
      return "|| \(duration)"
    case .idle, .preparing, .stopping:
      return ""
    }
  }

  private func statusItemAttributedTitle(for state: RecordingState, duration: String) -> NSAttributedString {
    let title = Self.menuBarTitleString(
      for: state,
      duration: duration,
      // Not next to the screen recording's stop button: the widget has the
      // time, and the menu bar has no room for it beside the notch.
      showTime: showsRecordingTimeOnMenuBar && !isScreenRecording
    )

    guard !title.isEmpty else {
      return NSAttributedString(string: "")
    }

    let menuBarFont = NSFont.menuBarFont(ofSize: 0)
    let monospacedDigitsFont = NSFont.monospacedDigitSystemFont(
      ofSize: menuBarFont.pointSize,
      weight: .regular
    )

    return NSAttributedString(
      string: title,
      attributes: [
        .font: monospacedDigitsFont,
        .foregroundColor: NSColor.labelColor,
      ]
    )
  }

  private func statusItemTooltip(for state: RecordingState, duration: String) -> String {
    // When the menu bar is the stop control, tell the user a click stops the recording.
    if isScreenRecording {
      return L10n.RecordingToolbar.clickToStop(recorder.formattedDuration)
    }
    switch state {
    case .recording:
      return "\(L10n.RecordingToolbar.recordingInProgress) (\(duration))"
    case .paused:
      return "\(L10n.RecordingToolbar.recordingPaused) (\(duration))"
    case .preparing:
      return "Matter"
    case .stopping:
      return "Matter"
    case .idle:
      return "Matter"
    }
  }

  /// Idle menu bar icon for the configured style. Cached per style + custom
  /// icon file date; recomputed when the user changes icon preferences.
  private var idleStatusImage: NSImage? {
    let style = menuBarCustomizationStore.iconStyle
    let customDate = style == .custom ? menuBarIconRenderer.customIconModificationDate : nil

    if let cachedIdleStatusImage,
       cachedIdleStatusStyle == style,
       cachedCustomIconDate == customDate {
      return cachedIdleStatusImage
    }

    let image = menuBarIconRenderer.statusImage(for: style)
    cachedIdleStatusImage = image
    cachedIdleStatusStyle = style
    cachedCustomIconDate = customDate
    return image
  }

  /// Distinct "stop" glyph shown on the menu bar item while recording with the hover bar hidden.
  /// Signals that a click stops the recording (macOS ⌘⇧5 parity).
  /// Steps the mark ⇄ REC badge transition at 30 fps over 0.7 s.
  private func animateRecordingMorph(to target: CGFloat) {
    guard recordingMorph != target, recordingMorphTimer == nil else { return }
    recordingMorphTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else { timer.invalidate(); return }
        let goal: CGFloat = self.isShowingRecording ? 1 : 0
        let step: CGFloat = 1.0 / (30 * 0.7)
        self.recordingMorph = goal > self.recordingMorph
          ? min(goal, self.recordingMorph + step) : max(goal, self.recordingMorph - step)
        if self.recordingMorph == goal {
          timer.invalidate()
          self.recordingMorphTimer = nil
        }
        self.renderStatusItem()
      }
    }
  }

  // MARK: - Menu Building

  private func buildMenu() {
    menu = NSMenu()
    menu?.autoenablesItems = false

    guard let viewModel = viewModel else {
      DiagnosticLogger.shared.log(.warning, .ui, "Status bar menu requested before view model setup")
      return
    }
    let shortcutManager = KeyboardShortcutManager.shared

    // Recording status indicator (when recording)
    if recorder.state == .recording || recorder.state == .paused {
      let stopItem = NSMenuItem(
        title: L10n.Menu.stopRecording(recorder.formattedDuration),
        action: #selector(stopRecordingAction),
        keyEquivalent: ""
      )
      stopItem.target = self
      stopItem.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
      stopItem.isEnabled = true
      menu?.addItem(stopItem)

      let pauseResumeItem = NSMenuItem(
        title: recorder.isPaused ? L10n.RecordingToolbar.resumeRecording : L10n.RecordingToolbar.pauseRecording,
        action: #selector(togglePauseRecordingAction),
        keyEquivalent: ""
      )
      pauseResumeItem.target = self
      pauseResumeItem.image = NSImage(
        systemSymbolName: recorder.isPaused ? "play.fill" : "pause.fill",
        accessibilityDescription: nil
      )
      pauseResumeItem.isEnabled = recorder.state == .recording || recorder.state == .paused
      menu?.addItem(pauseResumeItem)

      menu?.addItem(NSMenuItem.separator())
    } else if audioActivity.current != nil {
      let stopItem = NSMenuItem(
        title: L10n.Menu.stopRecording(audioActivity.formattedDuration),
        action: #selector(stopAudioRecordingAction),
        keyEquivalent: ""
      )
      stopItem.target = self
      stopItem.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
      menu?.addItem(stopItem)
      menu?.addItem(NSMenuItem.separator())
    } else {
      let meetingItem = NSMenuItem(
        title: L10n.MenuPanel.recordMeeting,
        action: #selector(recordMeetingAction),
        keyEquivalent: ""
      )
      meetingItem.target = self
      meetingItem.image = NSImage(systemSymbolName: "mic", accessibilityDescription: nil)
      menu?.addItem(meetingItem)
      menu?.addItem(NSMenuItem.separator())
    }

    // Customizable groups (Capture → Recording → Tools): user-ordered, hidden
    // items filtered out, separators only between non-empty groups.
    for group in MenuBarItemGroup.allCases {
      let groupItems = menuBarCustomizationStore.orderedVisibleItems(for: group).map {
        makeMenuItem(for: $0, viewModel: viewModel, shortcutManager: shortcutManager)
      }
      guard !groupItems.isEmpty else { continue }
      groupItems.forEach { menu?.addItem($0) }
      menu?.addItem(NSMenuItem.separator())
    }

    #if MATTER_PERSONAL || DEBUG
    // Personal tool, never in the tester build (VideoDownloader.swift).
    let downloadItem = NSMenuItem(
      title: "Download Video…",
      action: #selector(downloadVideoAction),
      keyEquivalent: ""
    )
    downloadItem.target = self
    downloadItem.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
    menu?.addItem(downloadItem)
    menu?.addItem(NSMenuItem.separator())
    #endif

    // Permission (if not granted)
    if !viewModel.hasPermission {
      let permissionItem = NSMenuItem(
        title: L10n.Menu.grantPermission,
        action: #selector(grantPermissionAction),
        keyEquivalent: ""
      )
      permissionItem.target = self
      permissionItem.image = NSImage(
        systemSymbolName: "lock.shield", accessibilityDescription: nil)
      permissionItem.isEnabled = true
      menu?.addItem(permissionItem)
      menu?.addItem(NSMenuItem.separator())
    }

    // What's New
    if let campaign = FeatureIntroManager.shared.getPendingCampaign() {
      let whatsNewItem = NSMenuItem(
        title: campaign.menuTitle ?? "What's New",
        action: #selector(showPendingFeatureIntroAction),
        keyEquivalent: ""
      )
      whatsNewItem.target = self
      whatsNewItem.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
      whatsNewItem.isEnabled = true
      menu?.addItem(whatsNewItem)
    }

    // Preferences
    let prefsItem = NSMenuItem(
      title: L10n.Menu.preferences,
      action: #selector(openPreferencesAction),
      keyEquivalent: ","
    )
    prefsItem.keyEquivalentModifierMask = .command
    prefsItem.target = self
    prefsItem.image = NSImage(systemSymbolName: "gear", accessibilityDescription: nil)
    prefsItem.isEnabled = true
    menu?.addItem(prefsItem)

    #if DEBUG
    // Liquid Glass Playground
    let playgroundItem = NSMenuItem(
      title: "Liquid Glass Playground",
      action: #selector(openLiquidGlassPlaygroundAction),
      keyEquivalent: ""
    )
    playgroundItem.target = self
    playgroundItem.image = NSImage(systemSymbolName: "slider.horizontal.below.square.and.square.filled", accessibilityDescription: nil)
    playgroundItem.isEnabled = true
    menu?.addItem(playgroundItem)
    #endif

    menu?.addItem(NSMenuItem.separator())

    // Quit
    let quitItem = NSMenuItem(
      title: L10n.Menu.quitMatter,
      action: #selector(quitAction),
      keyEquivalent: "q"
    )
    quitItem.keyEquivalentModifierMask = .command
    quitItem.target = self
    quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
    quitItem.isEnabled = true
    menu?.addItem(quitItem)
  }

  // MARK: - Menu Item Factory

  /// Builds a configured menu entry for a customizable item. Titles, icons,
  /// actions, shortcuts, and enabled states are identical to the original
  /// fixed menu regardless of user ordering or visibility.
  private func makeMenuItem(
    for kind: MenuBarItemKind,
    viewModel: ScreenCaptureViewModel,
    shortcutManager: KeyboardShortcutManager
  ) -> NSMenuItem {
    switch kind {
    case .captureArea:
      let item = NSMenuItem(
        title: L10n.Actions.captureArea,
        action: #selector(captureAreaAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .area, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureAreaAnnotate:
      let item = NSMenuItem(
        title: L10n.Actions.captureAreaAnnotate,
        action: #selector(captureAreaAnnotateAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .areaAnnotate, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "pencil.and.scribble", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureApplication:
      let item = NSMenuItem(
        title: L10n.PreferencesShortcuts.applicationCaptureTitle,
        action: #selector(captureApplicationAction),
        keyEquivalent: ""
      )
      configureOverlayMenuItem(
        item,
        base: L10n.PreferencesShortcuts.applicationCaptureTitle,
        shortcut: CaptureOverlayShortcutSettings.applicationCaptureShortcut,
        parentKind: .area,
        using: shortcutManager
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureFullscreen:
      let item = NSMenuItem(
        title: L10n.Actions.captureFullscreen,
        action: #selector(captureFullscreenAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .fullscreen, using: shortcutManager)
      item.target = self
      item.image = NSImage(
        systemSymbolName: "rectangle.dashed", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureDelayed:
      let item = NSMenuItem(
        title: L10n.Menu.delayedCapture(CaptureDelayOption.current().seconds),
        action: #selector(captureDelayedAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .delayedCapture, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureActiveWindow:
      let item = NSMenuItem(
        title: L10n.Actions.captureActiveWindow,
        action: #selector(captureActiveWindowAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .activeWindow, using: shortcutManager)
      item.target = self
      item.image = NSImage(
        systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .scrollingCapture:
      let item = NSMenuItem(
        title: L10n.Actions.scrollingCapture,
        action: #selector(captureScrollingAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .scrollingCapture, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission && !ScrollingCaptureCoordinator.shared.isActive
      return item

    case .captureOCR:
      let item = NSMenuItem(
        title: L10n.Actions.captureTextOCR,
        action: #selector(captureOCRAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .ocr, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureSmartElement:
      let item = NSMenuItem(
        title: L10n.Actions.captureSmartElement,
        action: #selector(captureSmartElementAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .smartElement, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "dot.viewfinder", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureObjectCutout:
      let item = NSMenuItem(
        title: GlobalShortcutKind.objectCutout.displayName,
        action: #selector(captureObjectCutoutAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .objectCutout, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "person.crop.rectangle", accessibilityDescription: nil)
      if #available(macOS 14.0, *) {
        item.isEnabled = viewModel.hasPermission
      } else {
        item.isEnabled = false
      }
      return item

    case .recordScreen:
      let item = NSMenuItem(
        title: L10n.Menu.recordScreen,
        action: #selector(recordScreenAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .recording, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission && !recorder.isActive
      return item

    case .recordApplication:
      let item = NSMenuItem(
        title: L10n.PreferencesShortcuts.applicationRecordingTitle,
        action: #selector(recordApplicationAction),
        keyEquivalent: ""
      )
      configureOverlayMenuItem(
        item,
        base: L10n.PreferencesShortcuts.applicationRecordingTitle,
        shortcut: CaptureOverlayShortcutSettings.recordingApplicationCaptureShortcut,
        parentKind: .recording,
        using: shortcutManager
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
      item.isEnabled = viewModel.hasPermission && !recorder.isActive
      return item

    case .openAnnotate:
      let item = NSMenuItem(
        title: L10n.Actions.openAnnotate,
        action: #selector(openAnnotateAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .annotate, using: shortcutManager)
      item.target = self
      item.image = NSImage(
        systemSymbolName: "pencil.and.outline", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .combineImages:
      let item = NSMenuItem(
        title: L10n.Combine.open,
        action: #selector(openCombineImagesAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(
        systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .editVideo:
      let item = NSMenuItem(
        title: L10n.Menu.editVideo,
        action: #selector(editVideoAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .videoEditor, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .editFile:
      let item = NSMenuItem(
        title: "Edit a File…",
        action: #selector(editFileAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .browserStudio:
      let item = NSMenuItem(
        title: "Browser Studio…",
        action: #selector(browserStudioAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .cameraStudio:
      let item = NSMenuItem(
        title: "Camera Studio…",
        action: #selector(cameraStudioAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "video", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .soundStudio:
      let item = NSMenuItem(
        title: "Sound Studio…",
        action: #selector(soundStudioAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .videoProducer:
      let item = NSMenuItem(
        title: "Video Producer…",
        action: #selector(videoProducerAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "film.stack", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .videoLibrary:
      let item = NSMenuItem(
        title: "Video Library…",
        action: #selector(videoLibraryAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .compressPDF:
      let item = NSMenuItem(
        title: "Compress…",
        action: #selector(compressPDFAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .openBase:
      let item = NSMenuItem(
        title: "Open Matter",
        action: #selector(openBaseAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .openHistory:
      let item = NSMenuItem(
        title: L10n.Actions.openHistory,
        action: #selector(openHistoryAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .history, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    case .shortcutList:
      let item = NSMenuItem(
        title: L10n.Menu.keyboardShortcuts,
        action: #selector(showShortcutListAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .shortcutList, using: shortcutManager)
      item.target = self
      item.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: nil)
      item.isEnabled = true
      return item

    }
  }

  // MARK: - Menu Panel

  private func makeMenuPanel() -> MenuPanelController {
    let controller = MenuPanelController()
    controller.performAction = { [weak self] action in self?.performMenuPanelAction(action) }
    // The status item stays highlighted while its panel is open, as with a menu.
    controller.onVisibilityChange = { [weak self] visible in self?.statusItem?.button?.highlight(visible) }
    controller.model.readLiveState = { [weak self] in self?.menuPanelLiveState() ?? MenuPanelLiveState() }
    return controller
  }

  private func toggleMenuPanel() {
    guard let button = statusItem?.button else { return }
    if menuPanel.isShown {
      menuPanel.close()
      return
    }
    // The click that just closed the panel (focus moved to the status item)
    // must not open it again.
    guard Date().timeIntervalSince(menuPanel.lastClosedAt) > 0.25 else { return }
    guard let content = makeMenuPanelContent() else { return }
    menuPanel.model.content = content
    refreshMenuPanelStorage()
    menuPanel.show(below: button)
  }

  /// The panel's rows: the classic menu's items, titles from the panel
  /// design, the same configured shortcuts and enabled states, and the
  /// items hidden in Settings › Menu Bar left out. The order is the panel's.
  private func makeMenuPanelContent() -> MenuPanelContent? {
    guard let viewModel else {
      DiagnosticLogger.shared.log(.warning, .ui, "Status bar panel requested before view model setup")
      return nil
    }
    let shortcuts = KeyboardShortcutManager.shared
    let canCapture = viewModel.hasPermission
    let store = menuBarCustomizationStore
    func keys(_ kind: GlobalShortcutKind) -> KeyCombo { panelKeys(for: kind, using: shortcuts) }
    func visible(_ entries: [(MenuBarItemKind, MenuPanelItem)]) -> [MenuPanelItem] {
      entries.filter { !store.isHidden($0.0) }.map(\.1)
    }

    var content = MenuPanelContent()
    content.captures = visible([
      (.captureArea, MenuPanelItem(
        action: .captureArea, icon: .area, title: L10n.MenuPanel.captureArea, detail: L10n.MenuPanelHelp.captureArea,
        keys: keys(.area), isEnabled: canCapture)),
    ])
    // Capture Area stays on top; the rest of the captures, these three first,
    // open under More captures, so the panel stays short.
    content.moreCaptures = visible([
      (.captureAreaAnnotate, MenuPanelItem(
        action: .captureAreaAnnotate, icon: .markup, title: L10n.MenuPanel.captureMarkup, detail: L10n.MenuPanelHelp.captureMarkup,
        keys: keys(.areaAnnotate), isEnabled: canCapture)),
      (.captureFullscreen, MenuPanelItem(
        action: .captureFullscreen, icon: .full, title: L10n.MenuPanel.fullscreen, detail: L10n.MenuPanelHelp.fullscreen,
        keys: keys(.fullscreen), isEnabled: canCapture)),
      (.captureOCR, MenuPanelItem(
        action: .captureOCR, icon: .text, title: L10n.MenuPanel.textFromScreen, detail: L10n.MenuPanelHelp.textFromScreen,
        keys: keys(.ocr), isEnabled: canCapture)),
      (.captureActiveWindow, MenuPanelItem(
        action: .captureActiveWindow, icon: .full, title: L10n.MenuPanel.activeWindow, detail: L10n.MenuPanelHelp.activeWindow,
        keys: keys(.activeWindow), isEnabled: canCapture)),
      (.scrollingCapture, MenuPanelItem(
        action: .scrollingCapture, icon: .markup, title: L10n.MenuPanel.scrolling, detail: L10n.MenuPanelHelp.scrolling,
        keys: keys(.scrollingCapture), isEnabled: canCapture && !ScrollingCaptureCoordinator.shared.isActive)),
      (.captureObjectCutout, MenuPanelItem(
        action: .captureObjectCutout, icon: .area, title: L10n.MenuPanel.subject, detail: L10n.MenuPanelHelp.subject,
        keys: keys(.objectCutout), isEnabled: canCapture)),
      (.captureSmartElement, MenuPanelItem(
        action: .captureSmartElement, icon: .text, title: L10n.MenuPanel.smartElement, detail: L10n.MenuPanelHelp.smartElement,
        keys: keys(.smartElement), isEnabled: canCapture)),
      (.captureApplication, MenuPanelItem(
        action: .captureApplication, icon: .app, title: L10n.MenuPanel.application, detail: L10n.MenuPanelHelp.application,
        keys: panelOverlayKeys(CaptureOverlayShortcutSettings.applicationCaptureShortcut, parentKind: .area, using: shortcuts),
        isEnabled: canCapture)),
      (.captureDelayed, MenuPanelItem(
        action: .captureDelayed, icon: .history, title: L10n.MenuPanel.delayed(CaptureDelayOption.current().seconds), detail: L10n.MenuPanelHelp.delayed,
        keys: keys(.delayedCapture), isEnabled: canCapture)),
    ])
    let canRecord = canCapture && !recorder.isActive
    content.recordScreen = visible([
      (.recordScreen, MenuPanelItem(
        action: .recordScreen, icon: .rec, title: L10n.MenuPanel.recordScreen, detail: L10n.MenuPanelHelp.recordScreen,
        keys: keys(.recording), isEnabled: canRecord)),
    ]).first
    content.recordApplication = visible([
      (.recordApplication, MenuPanelItem(
        action: .recordApplication, icon: .app, title: L10n.MenuPanel.recordApp, detail: L10n.MenuPanelHelp.recordApp,
        keys: panelOverlayKeys(
          CaptureOverlayShortcutSettings.recordingApplicationCaptureShortcut, parentKind: .recording, using: shortcuts
        ),
        isEnabled: canRecord)),
    ]).first
    // Meeting notes have no classic menu entry to hide them with.
    content.recordMeeting = MenuPanelItem(
      action: .recordMeeting, icon: .voice, title: L10n.MenuPanel.recordMeeting, detail: L10n.MenuPanelHelp.recordMeeting,
      isEnabled: audioActivity.current == nil)
    content.studios = visible([
      (.cameraStudio, MenuPanelItem(action: .cameraStudio, icon: .camera, title: L10n.MenuPanel.cameraStudio, detail: L10n.MenuPanelHelp.cameraStudio)),
      (.soundStudio, MenuPanelItem(action: .soundStudio, icon: .sound, title: L10n.MenuPanel.soundStudio, detail: L10n.MenuPanelHelp.soundStudio)),
    ])
    content.video = visible([
      (.editVideo, MenuPanelItem(action: .videoEditor, icon: .film, title: L10n.MenuPanel.videoEditor, detail: L10n.MenuPanelHelp.videoEditor, keys: keys(.videoEditor))),
      (.videoProducer, MenuPanelItem(action: .videoProducer, icon: .producer, title: L10n.MenuPanel.videoProducer, detail: L10n.MenuPanelHelp.videoProducer)),
      (.videoLibrary, MenuPanelItem(action: .videoLibrary, icon: .motion, title: L10n.MenuPanel.videoLibrary, detail: L10n.MenuPanelHelp.videoLibrary)),
    ])
    content.browserStudio = visible([
      (.browserStudio, MenuPanelItem(action: .browserStudio, icon: .browser, title: L10n.MenuPanel.browserStudio, detail: L10n.MenuPanelHelp.browserStudio)),
    ]).first
    // Clipboard history has no classic menu entry, so nothing hides it.
    content.library = visible([
      (.openHistory, MenuPanelItem(action: .history, icon: .history, title: L10n.MenuPanel.history, detail: L10n.MenuPanelHelp.history, keys: keys(.history))),
    ]) + [
      MenuPanelItem(action: .clipboard, icon: .clip, title: L10n.MenuPanel.clipboard, detail: L10n.MenuPanelHelp.clipboard, keys: keys(.clipboardHistory)),
    ]
    #if MATTER_PERSONAL || DEBUG
    content.library.append(MenuPanelItem(
      action: .downloadVideo, icon: .download, title: "Downloader", detail: "Save a video from an Instagram, Pinterest or LinkedIn link."))
    #endif

    if !viewModel.hasPermission {
      content.extras.append(MenuPanelItem(action: .grantPermission, icon: .settings, title: L10n.Menu.grantPermission))
    }
    if let campaign = FeatureIntroManager.shared.getPendingCampaign() {
      content.extras.append(MenuPanelItem(
        action: .whatsNew, icon: .more, title: campaign.menuTitle ?? L10n.MenuPanel.whatsNew
      ))
    }
    content.settings = MenuPanelItem(
      action: .settings, icon: .settings, title: L10n.MenuPanel.settings, keys: KeyCombo(["⌘", ","])
    )
    content.quit = MenuPanelItem(action: .quit, icon: .quit, title: L10n.Menu.quitMatter, keys: KeyCombo(["⌘", "Q"]))
    return content
  }

  /// The recording the panel shows, read about 20 times a second while it
  /// is open: the screen recorder's, else an audio recording's.
  private func menuPanelLiveState() -> MenuPanelLiveState {
    if isScreenRecording {
      // A mic that hasn't delivered audio yet reads as silence, not "off".
      let decibels = recorder.isCapturingMicrophone ? (recorder.audioLevelMeter.microphoneDecibels ?? -160) : nil
      return MenuPanelLiveState(
        recording: .screen(paused: recorder.isPaused, elapsed: recorder.formattedDuration),
        microphoneDecibels: decibels
      )
    }
    if let audio = audioActivity.current {
      // Meeting notes and Camera Studio takes always record the microphone.
      return MenuPanelLiveState(
        recording: .audio(title: audio.title ?? L10n.MenuPanel.recording, elapsed: audioActivity.formattedDuration),
        microphoneDecibels: audioActivity.microphoneDecibels ?? -160
      )
    }
    return MenuPanelLiveState()
  }

  /// What Matter keeps (the export folder the Wall's storage pill measures).
  /// The last reading shows at once; a fresh one replaces it when ready.
  private func refreshMenuPanelStorage() {
    let folder = SandboxFileAccessManager.shared.resolvedExportDirectoryURL()
    let model = menuPanel.model
    Task { @MainActor in
      let storage = await StorageDTO.measure(folder)
      let size = ByteCountFormatter.string(fromByteCount: storage.bytes, countStyle: .file)
      model.storageSummary = L10n.MenuPanel.storage(size, storage.files)
    }
  }

  private func performMenuPanelAction(_ action: MenuPanelAction) {
    switch action {
    case .openBase: openBaseAction()
    case .captureArea: captureAreaAction()
    case .captureAreaAnnotate: captureAreaAnnotateAction()
    case .captureFullscreen: captureFullscreenAction()
    case .captureOCR: captureOCRAction()
    case .toggleMoreCaptures: break
    case .captureActiveWindow: captureActiveWindowAction()
    case .scrollingCapture: captureScrollingAction()
    case .captureObjectCutout: captureObjectCutoutAction()
    case .captureSmartElement: captureSmartElementAction()
    case .captureDelayed: captureDelayedAction()
    case .captureApplication: captureApplicationAction()
    case .recordScreen: recordScreenAction()
    case .recordApplication: recordApplicationAction()
    case .recordMeeting: recordMeetingAction()
    case .pauseResumeRecording: togglePauseRecordingAction()
    case .stopRecording:
      if isScreenRecording {
        stopRecordingAction()
      } else {
        stopAudioRecordingAction()
      }
    case .browserStudio: browserStudioAction()
    case .cameraStudio: cameraStudioAction()
    case .soundStudio: soundStudioAction()
    case .videoEditor: editVideoAction()
    case .videoProducer: videoProducerAction()
    case .videoLibrary: videoLibraryAction()
    case .history: openHistoryAction()
    case .clipboard:
      logMenuAction("openClipboardHistory")
      ClipboardHistoryPicker.shared.toggle()
    case .compress: compressPDFAction()
    #if MATTER_PERSONAL || DEBUG
    case .downloadVideo: downloadVideoAction()
    #endif
    case .grantPermission: grantPermissionAction()
    case .whatsNew: showPendingFeatureIntroAction()
    case .settings: openPreferencesAction()
    case .quit: quitAction()
    }
  }

  /// Keycaps for a global shortcut, empty when it is off or unset.
  private func panelKeys(for kind: GlobalShortcutKind, using manager: KeyboardShortcutManager) -> KeyCombo {
    guard manager.isShortcutEnabled(for: kind), let config = manager.shortcut(for: kind) else {
      return KeyCombo(groups: [])
    }
    return KeyCombo(config)
  }

  /// Keycaps for an application-mode shortcut: its own, or the parent
  /// shortcut followed by the key pressed in the overlay (⇧⌘4, then A).
  private func panelOverlayKeys(
    _ shortcut: CaptureOverlayShortcut?,
    parentKind: GlobalShortcutKind,
    using manager: KeyboardShortcutManager
  ) -> KeyCombo {
    guard let shortcut else { return KeyCombo(groups: []) }
    if let config = shortcut.independentShortcutConfig { return KeyCombo(config) }
    guard manager.isShortcutEnabled(for: parentKind), let parent = manager.shortcut(for: parentKind) else {
      return KeyCombo(groups: [])
    }
    return KeyCombo(groups: [KeyCombo.keys(modifiers: parent.modifiers, keyCode: parent.keyCode), shortcut.displayParts])
  }

  // MARK: - Menu Actions

  @objc private func stopRecordingAction() {
    logMenuAction("stopRecording", context: ["state": "\(recorder.state)"])
    stopRecording()
  }

  @objc private func stopAudioRecordingAction() {
    logMenuAction("stopAudioRecording")
    audioActivity.current?.stop()
  }

  @objc private func togglePauseRecordingAction() {
    logMenuAction("togglePauseRecording", context: ["state": "\(recorder.state)"])
    recorder.togglePause()
  }

  @objc private func captureAreaAction() {
    logMenuAction("captureArea")
    viewModel?.captureArea()
  }

  @objc private func captureAreaAnnotateAction() {
    logMenuAction("captureAreaAnnotate")
    viewModel?.captureAreaAnnotate()
  }

  @objc private func captureApplicationAction() {
    logMenuAction("captureApplication")
    viewModel?.captureApplication()
  }

  @objc private func captureFullscreenAction() {
    logMenuAction("captureFullscreen")
    viewModel?.captureFullscreen()
  }

  @objc private func captureDelayedAction() {
    logMenuAction("captureDelayed")
    viewModel?.captureDelayed()
  }

  @objc private func captureActiveWindowAction() {
    logMenuAction("captureActiveWindow")
    viewModel?.captureActiveWindow()
  }

  @objc private func captureScrollingAction() {
    logMenuAction("captureScrolling")
    viewModel?.captureScrolling()
  }

  @objc private func captureOCRAction() {
    logMenuAction("captureOCR")
    viewModel?.captureOCR()
  }

  @objc private func captureSmartElementAction() {
    logMenuAction("captureSmartElement")
    SmartElementCaptureController.shared.startCapture()
  }

  @objc private func captureObjectCutoutAction() {
    logMenuAction("captureObjectCutout")
    viewModel?.captureObjectCutout()
  }

  @objc private func recordScreenAction() {
    logMenuAction("recordScreen")
    viewModel?.startRecordingFlow()
  }

  @objc private func recordMeetingAction() {
    logMenuAction("recordMeeting")
    NotetakerController.shared.start()
  }

  @objc private func recordApplicationAction() {
    logMenuAction("recordApplication")
    viewModel?.startApplicationRecordingFlow()
  }

  @objc private func openAnnotateAction() {
    logMenuAction("openAnnotate")
    AnnotateManager.shared.openEmptyAnnotation()
  }

  @objc private func openCombineImagesAction() {
    logMenuAction("openCombineImages")
    CombineImagesCoordinator.shared.presentPicker()
  }

  @objc private func editVideoAction() {
    logMenuAction("editVideo")
    VideoEditorManager.shared.openEmptyEditor()
  }

  @objc private func editFileAction() {
    logMenuAction("editFile")
    MediaOpenRouter.presentOpenPanel()
  }

  @objc private func browserStudioAction() {
    logMenuAction("browserStudio")
    StudioWindowController.shared.show()
  }

  @objc private func cameraStudioAction() {
    logMenuAction("cameraStudio")
    CameraStudioWindowController.shared.show()
  }

  @objc private func soundStudioAction() {
    logMenuAction("soundStudio")
    SoundStudioWindowController.shared.show()
  }

  @objc private func videoProducerAction() {
    logMenuAction("videoProducer")
    VideoProducerLauncher.open()
  }

  @objc private func videoLibraryAction() {
    logMenuAction("videoLibrary")
    VideoProducerLauncher.open(path: "/motions")
  }

  @objc private func compressPDFAction() {
    logMenuAction("compressPDF")
    PDFCompressorWindowController.shared.show()
  }

  #if MATTER_PERSONAL || DEBUG
  @objc private func downloadVideoAction() {
    logMenuAction("downloadVideo")
    VideoDownloaderWindowController.shared.show()
  }
  #endif

  @objc private func openBaseAction() {
    logMenuAction("openBase")
    BaseWindowController.shared.toggle()
  }

  @objc private func openHistoryAction() {
    logMenuAction("openHistory")
    HistoryFloatingManager.shared.toggle()
  }

  @objc private func showShortcutListAction() {
    logMenuAction("showShortcutList")
    ShortcutOverlayManager.shared.toggle()
  }

  @objc private func grantPermissionAction() {
    logMenuAction("grantPermission")
    viewModel?.requestPermission()
  }

  @objc private func showPendingFeatureIntroAction() {
    logMenuAction("showPendingFeatureIntro")
    if let campaign = FeatureIntroManager.shared.getPendingCampaign() {
      FeatureIntroManager.shared.showCampaign(campaign)
    }
  }

  @objc private func reportProblemAction() {
    logMenuAction("reportProblem")
    CrashReportService.presentAlert()
    didDetectCrash = false
  }

  @objc private func openPreferencesAction() {
    logMenuAction("openPreferences")
    openPreferencesWindow()
  }

  #if DEBUG
  @objc private func openLiquidGlassPlaygroundAction() {
    logMenuAction("openLiquidGlassPlayground")
    LiquidGlassPlaygroundWindowController.shared.show()
  }
  #endif

  func openPreferencesWindow(tab: PreferencesTab? = nil) {
    if let tab {
      PreferencesNavigationState.shared.select(tab)
    }
    DiagnosticLogger.shared.log(
      .info,
      .preferences,
      "Preferences window requested",
      context: ["tab": tab.map { "\($0)" } ?? "current"]
    )
    presentPreferencesWindow(tab: tab)
  }

  private func presentPreferencesWindow(tab: PreferencesTab? = nil) {
    // Elevate to regular app so Matter appears in top-left menu bar
    if !didElevateForSettings {
      NSApp.setActivationPolicy(.regular)
      didElevateForSettings = true
      DiagnosticLogger.shared.log(.debug, .ui, "Activation policy elevated for preferences window")

      // Observe when Settings window closes to revert policy
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(windowDidClose(_:)),
        name: NSWindow.willCloseNotification,
        object: nil
      )
    }

    PreferencesWindowController.shared.show(tab: tab)

    if let window = PreferencesWindowController.shared.window {
      trackedPreferencesWindow = window
      syncTrackedPreferencesWindowExclusion()
    }
  }

  // MARK: - Settings Scene Trigger

  /// The app menu can lag behind the activation policy transition, so the
  /// Settings menu item lookup retries a few times before falling back.
  private static let settingsTriggerMaxAttempts = 5
  private static let settingsTriggerRetryDelay: TimeInterval = 0.1

  /// Physical key that macOS binds to the "Settings…" app menu item.
  private static let settingsShortcutKeyCode = UInt16(kVK_ANSI_Comma)

  private func attemptToTriggerSettings(remainingAttempts: Int) {
    if let mainMenu = NSApp.mainMenu,
       let settingsItem = Self.findSettingsMenuItem(
         in: mainMenu,
         shortcutCharacter: Self.settingsShortcutCharacter()
       ),
       let parentMenu = settingsItem.menu,
       let itemIndex = parentMenu.items.firstIndex(of: settingsItem) {
      parentMenu.performActionForItem(at: itemIndex)
      return
    }

    if remainingAttempts > 1 {
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.settingsTriggerRetryDelay) { [weak self] in
        self?.attemptToTriggerSettings(remainingAttempts: remainingAttempts - 1)
      }
    } else {
      DiagnosticLogger.shared.log(
        .warning,
        .preferences,
        "Settings menu item not found; falling back to responder-chain action"
      )
      NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
  }

  /// Finds the "Settings…" menu item created by the SwiftUI `Settings` scene.
  ///
  /// The scene item uses a private action (`menuAction:`), so when no standard
  /// action selector matches, it is identified by its shortcut: Command plus
  /// the character the physical comma key produces on the active keyboard
  /// layout. AppKit mirrors the item's key equivalent to that character
  /// ("," on U.S., "ö" on Turkish Q), which is why matching must be
  /// layout-aware (issue #311). The shortcut match is scoped to the
  /// application menu to avoid colliding with unrelated items.
  static func findSettingsMenuItem(in mainMenu: NSMenu, shortcutCharacter: String) -> NSMenuItem? {
    if let actionMatch = findMenuItem(in: mainMenu, where: { item in
      item.action == Selector(("showSettingsWindow:"))
        || item.action == Selector(("showPreferencesWindow:"))
    }) {
      return actionMatch
    }

    guard let appMenu = mainMenu.items.first?.submenu else { return nil }
    return appMenu.items.first { item in
      item.keyEquivalentModifierMask.contains(.command)
        && !item.keyEquivalent.isEmpty
        && (item.keyEquivalent == shortcutCharacter || item.keyEquivalent == ",")
    }
  }

  private static func findMenuItem(in menu: NSMenu, where predicate: (NSMenuItem) -> Bool) -> NSMenuItem? {
    for item in menu.items {
      if predicate(item) { return item }
      if let submenu = item.submenu, let found = findMenuItem(in: submenu, where: predicate) {
        return found
      }
    }
    return nil
  }

  /// Character produced by the physical comma key on the active keyboard
  /// layout; falls back to "," when the layout cannot be translated.
  private static func settingsShortcutCharacter() -> String {
    guard let inputSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let layoutDataRef = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData)
    else { return "," }

    let layoutData = Unmanaged<CFData>.fromOpaque(layoutDataRef).takeUnretainedValue() as Data
    let translated = layoutData.withUnsafeBytes { buffer -> String? in
      guard let baseAddress = buffer.baseAddress else { return nil }
      let keyboardLayout = UnsafePointer<UCKeyboardLayout>(OpaquePointer(baseAddress))
      var deadKeyState: UInt32 = 0
      var chars = [UniChar](repeating: 0, count: 4)
      var length = 0
      let status = UCKeyTranslate(
        keyboardLayout,
        settingsShortcutKeyCode,
        UInt16(kUCKeyActionDown),
        0,
        UInt32(LMGetKbdType()),
        OptionBits(kUCKeyTranslateNoDeadKeysBit),
        &deadKeyState,
        chars.count,
        &length,
        &chars
      )
      guard status == noErr, length > 0 else { return nil }
      return String(utf16CodeUnits: chars, count: length)
    }

    return translated ?? ","
  }

  @objc private func windowDidClose(_ notification: Notification) {
    let closingWindow = notification.object as? NSWindow
    if let window = closingWindow, trackedPreferencesWindow === window {
      DiagnosticLogger.shared.log(.debug, .preferences, "Tracked preferences window closed")
      trackedPreferencesWindow = nil
      removeTrackedPreferencesWindowExclusion()
    }

    // Check if any visible windows remain (excluding status bar popover and the closing window)
    let visibleWindows = NSApp.windows.filter { window in
      window.isVisible &&
      window !== closingWindow &&
      window.className != "NSStatusBarWindow" &&
      window.level == .normal
    }

    // Matter now keeps a permanent Dock icon, so this no longer drops back
    // to .accessory — it only clears the elevation flag it was gating.
    if visibleWindows.isEmpty && didElevateForSettings {
      didElevateForSettings = false
      DiagnosticLogger.shared.log(.debug, .ui, "Preferences closed (Dock icon stays, per current design)")
      NotificationCenter.default.removeObserver(
        self,
        name: NSWindow.willCloseNotification,
        object: nil
      )
    }
  }

  @objc private func quitAction() {
    logMenuAction("quit")
    NSApp.terminate(nil)
  }

  private func logMenuAction(_ action: String, context: [String: String]? = nil) {
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Menu action invoked",
      context: {
        var values = context ?? [:]
        values["action"] = action
        return values
      }()
    )
  }

  private func applyConfiguredShortcut(
    _ item: NSMenuItem,
    for kind: GlobalShortcutKind,
    using manager: KeyboardShortcutManager
  ) {
    guard manager.isShortcutEnabled(for: kind) else {
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    let config = manager.shortcut(for: kind)
    guard let config, let keyEquivalent = config.menuKeyEquivalent else {
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    item.keyEquivalent = keyEquivalent
    item.keyEquivalentModifierMask = config.menuModifierFlags
  }

  private func configureOverlayMenuItem(
    _ item: NSMenuItem,
    base: String,
    shortcut: CaptureOverlayShortcut?,
    parentKind: GlobalShortcutKind,
    using manager: KeyboardShortcutManager
  ) {
    guard let shortcut else {
      item.title = base
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    if shortcut.isIndependent {
      item.title = base
      guard let config = shortcut.independentShortcutConfig,
            let keyEquivalent = config.menuKeyEquivalent else {
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []
        return
      }

      item.keyEquivalent = keyEquivalent
      item.keyEquivalentModifierMask = config.menuModifierFlags
      return
    }

    let childDisplay = CaptureOverlayShortcut.inlineDisplay(parts: shortcut.displayParts)
    guard manager.isShortcutEnabled(for: parentKind),
          let parentConfig = manager.shortcut(for: parentKind),
          let parentKeyEquivalent = parentConfig.menuKeyEquivalent else {
      item.title = base
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    item.title = "\(base) \(childDisplay)"
    item.keyEquivalent = parentKeyEquivalent
    item.keyEquivalentModifierMask = parentConfig.menuModifierFlags
  }

  private func schedulePreferencesWindowTracking(excludingWindowNumbers existingWindowNumbers: Set<Int>) {
    pendingPreferencesWindowTrackingWorkItem?.cancel()
    DiagnosticLogger.shared.log(
      .debug,
      .preferences,
      "Preferences window tracking scheduled",
      context: ["existingWindows": "\(existingWindowNumbers.count)"]
    )

    let workItem = DispatchWorkItem { [weak self] in
      self?.trackPreferencesWindow(excludingWindowNumbers: existingWindowNumbers, remainingAttempts: 12)
    }
    pendingPreferencesWindowTrackingWorkItem = workItem
    DispatchQueue.main.async(execute: workItem)
  }

  private func trackPreferencesWindow(excludingWindowNumbers existingWindowNumbers: Set<Int>, remainingAttempts: Int) {
    pendingPreferencesWindowTrackingWorkItem = nil

    if let trackedPreferencesWindow, trackedPreferencesWindow.isVisible {
      syncTrackedPreferencesWindowExclusion()
      return
    }

    if let candidate = NSApp.windows.first(where: {
      $0.isVisible &&
      $0.level == .normal &&
      $0.className != "NSStatusBarWindow" &&
      !existingWindowNumbers.contains($0.windowNumber)
    }) {
      trackedPreferencesWindow = candidate
      DiagnosticLogger.shared.log(
        .debug,
        .preferences,
        "Preferences window tracked",
        context: ["windowNumber": "\(candidate.windowNumber)"]
      )
      syncTrackedPreferencesWindowExclusion()
      return
    }

    guard remainingAttempts > 1 else {
      DiagnosticLogger.shared.log(.warning, .preferences, "Preferences window tracking timed out")
      return
    }

    let workItem = DispatchWorkItem { [weak self] in
      self?.trackPreferencesWindow(
        excludingWindowNumbers: existingWindowNumbers,
        remainingAttempts: remainingAttempts - 1
      )
    }
    pendingPreferencesWindowTrackingWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: workItem)
  }

  private func syncTrackedPreferencesWindowExclusion() {
    guard let trackedPreferencesWindow, trackedPreferencesWindow.isVisible else {
      removeTrackedPreferencesWindowExclusion()
      return
    }

    let windowID = CGWindowID(trackedPreferencesWindow.windowNumber)

    guard recorder.isActive else {
      removeTrackedPreferencesWindowExclusion()
      return
    }

    guard trackedPreferencesExcludedWindowID != windowID else { return }

    let previousWindowID = trackedPreferencesExcludedWindowID
    trackedPreferencesExcludedWindowID = windowID
    DiagnosticLogger.shared.log(
      .debug,
      .recording,
      "Preferences window added to runtime recording exclusion",
      context: ["windowID": "\(windowID)"]
    )

    Task { @MainActor [weak self] in
      guard let self else { return }
      if let previousWindowID, previousWindowID != windowID {
        await self.recorder.removeRuntimeExcludedWindow(windowID: previousWindowID)
      }
      await self.recorder.addRuntimeExcludedWindow(windowID: windowID)
    }
  }

  private func removeTrackedPreferencesWindowExclusion() {
    guard let windowID = trackedPreferencesExcludedWindowID else { return }
    trackedPreferencesExcludedWindowID = nil
    DiagnosticLogger.shared.log(
      .debug,
      .recording,
      "Preferences window removed from runtime recording exclusion",
      context: ["windowID": "\(windowID)"]
    )

    Task { @MainActor [weak self] in
      guard let self else { return }
      await self.recorder.removeRuntimeExcludedWindow(windowID: windowID)
    }
  }

  #if DEBUG
    var didElevateForSettingsForTesting: Bool {
      get { didElevateForSettings }
      set { didElevateForSettings = newValue }
    }

    var trackedPreferencesWindowForTesting: NSWindow? {
      get { trackedPreferencesWindow }
      set { trackedPreferencesWindow = newValue }
    }

    func simulateWindowDidClose(notification: Notification) {
      windowDidClose(notification)
    }

    var isHoverBarVisibleForTesting: Bool { isHoverBarVisible }
    var showsRecordingTimeOnMenuBarForTesting: Bool { showsRecordingTimeOnMenuBar }
  #endif
}
