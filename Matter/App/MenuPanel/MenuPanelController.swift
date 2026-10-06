//
//  MenuPanelController.swift
//  Matter
//
//  Shows the menu panel under the status item, the way the system menu
//  opened there: a borderless, non-activating floating panel that drops in
//  (180 ms) and lifts out (140 ms), and closes on a click outside, Esc, or
//  when another app or window takes focus. Arrow keys move the highlight,
//  Return runs it.
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class MenuPanelController {
  let model = MenuPanelModel()

  /// Runs an action once the panel is out of the way (or right away for
  /// actions that keep it open). Set by the status bar controller.
  var performAction: (MenuPanelAction) -> Void = { _ in }
  /// Called with true when the panel opens and false when it starts closing.
  var onVisibilityChange: (Bool) -> Void = { _ in }

  private var panel: MenuPanelWindow?
  private var hostingView: NSHostingView<MenuPanelRoot>?
  private weak var anchorButton: NSStatusBarButton?
  private var eventMonitors: [Any] = []
  private var activationObserver: NSObjectProtocol?
  /// Bumped on every show/close so a stale close timer can't order out a
  /// panel that has been reopened.
  private var generation = 0
  /// When the panel last started closing; a click on the status item right
  /// after a close (that click caused it) doesn't reopen it.
  private(set) var lastClosedAt = Date.distantPast
  /// Top edge of the panel's content, in screen coordinates; resizes keep it.
  private var contentTop: CGFloat = 0
  private var contentMinX: CGFloat = 0
  /// The content's last measured height, for placing the panel before the
  /// first measurement lands (a brand-new hosting view measures zero).
  private var contentHeight: CGFloat = 640

  /// Room around the content for the shadow (and the open animation's lift).
  static let margins = EdgeInsets(top: 6, leading: 48, bottom: 84, trailing: 48)
  /// Gap between the menu bar and the panel.
  private static let gap: CGFloat = 6
  private static let openDuration: TimeInterval = 0.18
  private static let closeDuration: TimeInterval = 0.14

  private var reduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  init() {
    model.perform = { [weak self] action in self?.handle(action) }
  }

  /// Open, or still opening; false once it has started closing.
  var isShown: Bool {
    guard let panel else { return false }
    return panel.isVisible && model.phase != .leaving
  }

  // MARK: - Show

  func show(below button: NSStatusBarButton) {
    guard let buttonWindow = button.window else { return }
    generation += 1
    anchorButton = button
    model.highlighted = nil
    model.isMoreExpanded = false

    let panel = self.panel ?? makePanel()
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { model.phase = reduceMotion ? .open : .entering }

    // Place the content under the status item, its left edge with the
    // item's (as a status menu opens), kept on screen.
    let itemRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
    let screen = buttonWindow.screen ?? NSScreen.main
    let visible = screen?.visibleFrame ?? itemRect
    let width = MenuPanelStyle.width
    contentMinX = min(max(itemRect.minX, visible.minX + 8), visible.maxX - width - 8)
    contentTop = min(itemRect.minY, visible.maxY) - Self.gap
    let anchorX = (itemRect.midX - contentMinX) / width
    model.anchor = UnitPoint(x: min(1, max(0, anchorX)), y: 0)

    hostingView?.layoutSubtreeIfNeeded()
    let measured = (hostingView?.fittingSize.height ?? 0) - Self.margins.top - Self.margins.bottom
    // Always place the panel under the item, even before it can measure
    // itself; the size callback corrects the height once SwiftUI lays out.
    setContentHeight(measured > 0 ? measured : contentHeight, force: true)

    panel.makeKeyAndOrderFront(nil)
    installMonitors()
    model.startPolling()
    onVisibilityChange(true)

    guard !reduceMotion else { return }
    let opening = generation
    DispatchQueue.main.async { [weak self] in
      guard let self, opening == generation else { return }
      withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: Self.openDuration)) {
        self.model.phase = .open
      }
    }
  }

  // MARK: - Close

  /// Lifts the panel out, orders it out, then runs `completion`.
  func close(then completion: (() -> Void)? = nil) {
    guard isShown, let panel else {
      completion?()
      return
    }
    generation += 1
    let closing = generation
    removeMonitors()
    model.stopPolling()
    lastClosedAt = Date()
    onVisibilityChange(false)

    let duration = reduceMotion ? 0 : Self.closeDuration
    withAnimation(.easeIn(duration: duration)) { model.phase = .leaving }
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
      guard let self else { return }
      if closing == generation {
        panel.orderOut(nil)
        model.highlighted = nil
      }
      completion?()
    }
  }

  // MARK: - Actions

  private func handle(_ action: MenuPanelAction) {
    guard model.isEnabled(action) else { return }
    switch action {
    case .toggleMoreCaptures:
      model.isMoreExpanded.toggle()
    case _ where action.keepsPanelOpen:
      performAction(action)
    default:
      // Captures must not see the panel: run the action once it is gone.
      close { [weak self] in self?.performAction(action) }
    }
  }

  /// Arrow keys, Return, Esc, and the foot's ⌘, and ⌘Q.
  private func handleKey(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if modifiers.contains(.command) {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case ",": handle(.settings)
      case "q": handle(.quit)
      case "w", ".": close()
      default: return false
      }
      return true
    }
    switch Int(event.keyCode) {
    case kVK_Escape:
      close()
    case kVK_DownArrow, kVK_RightArrow, kVK_Tab where !modifiers.contains(.shift):
      model.moveHighlight(by: 1)
    case kVK_UpArrow, kVK_LeftArrow, kVK_Tab:
      model.moveHighlight(by: -1)
    case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space:
      if let highlighted = model.highlighted { handle(highlighted) }
    default:
      return false
    }
    return true
  }

  // MARK: - Window

  private func makePanel() -> MenuPanelWindow {
    let panel = MenuPanelWindow(
      contentRect: NSRect(x: 0, y: 0, width: 468, height: 600),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.isFloatingPanel = true
    panel.level = .popUpMenu
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.becomesKeyOnlyIfNeeded = false
    panel.acceptsMouseMovedEvents = true
    panel.animationBehavior = .none
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    panel.onResignKey = { [weak self] in self?.close() }

    let root = MenuPanelRoot(model: model, margins: Self.margins) { [weak self] size in
      self?.setContentHeight(size.height)
    }
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    panel.contentView = host
    hostingView = host
    self.panel = panel
    return panel
  }

  /// Sizes the window around content `height` tall, keeping its top edge.
  private func setContentHeight(_ height: CGFloat, force: Bool = false) {
    guard let panel, height > 0 else { return }
    contentHeight = height
    let m = Self.margins
    let frame = NSRect(
      x: contentMinX - m.leading,
      y: contentTop - height - m.bottom,
      width: MenuPanelStyle.width + m.leading + m.trailing,
      height: height + m.top + m.bottom
    )
    guard force || frame != panel.frame else { return }
    panel.setFrame(frame, display: true)
  }

  /// The panel's content (without the shadow margins), in screen coordinates.
  private var contentScreenRect: NSRect {
    guard let panel else { return .zero }
    let m = Self.margins
    return NSRect(
      x: panel.frame.minX + m.leading,
      y: panel.frame.minY + m.bottom,
      width: MenuPanelStyle.width,
      height: panel.frame.height - m.top - m.bottom
    )
  }

  // MARK: - Dismissal

  private func installMonitors() {
    removeMonitors()
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    // Clicks in other apps.
    if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
      MainActor.assumeIsolated { self?.close() }
    }) {
      eventMonitors.append(global)
    }

    // Clicks in Matter's other windows or in the panel's shadow. The status
    // item's own clicks are left to its action, which toggles the panel.
    if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
      guard let self else { return event }
      if let window = event.window, window === anchorButton?.window { return event }
      if event.window === panel {
        if !contentScreenRect.contains(NSEvent.mouseLocation) { close() }
        return event
      }
      close()
      return event
    }) {
      eventMonitors.append(local)
    }

    if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
      guard let self, event.window === panel else { return event }
      return handleKey(event) ? nil : event
    }) {
      eventMonitors.append(keys)
    }

    activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.close() }
    }
  }

  private func removeMonitors() {
    eventMonitors.forEach(NSEvent.removeMonitor)
    eventMonitors.removeAll()
    if let activationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
      self.activationObserver = nil
    }
  }
}

// MARK: - Window

final class MenuPanelWindow: NSPanel {
  var onResignKey: (() -> Void)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func resignKey() {
    super.resignKey()
    onResignKey?()
  }
}

// MARK: - Root

/// The panel with its shadow and open/close motion: it drops in from 6 pt
/// up at 97% (growing from the status item) and lifts out to 98%.
struct MenuPanelRoot: View {
  @ObservedObject var model: MenuPanelModel
  let margins: EdgeInsets
  let onContentSizeChange: (CGSize) -> Void

  var body: some View {
    MenuPanelView(model: model)
      .fixedSize(horizontal: false, vertical: true)
      .background(
        GeometryReader { proxy in
          Color.clear.preference(key: MenuPanelSizeKey.self, value: proxy.size)
        }
      )
      .onPreferenceChange(MenuPanelSizeKey.self) { size in
        onContentSizeChange(size)
      }
      .shadow(color: .black.opacity(0.6), radius: 30, x: 0, y: 24)
      .scaleEffect(scale, anchor: model.anchor)
      .offset(y: offset)
      .opacity(model.phase == .open ? 1 : 0)
      .padding(margins)
      .frame(maxHeight: .infinity, alignment: .top)
  }

  private var scale: CGFloat {
    switch model.phase {
    case .entering: return 0.97
    case .open: return 1
    case .leaving: return 0.98
    }
  }

  private var offset: CGFloat {
    switch model.phase {
    case .entering: return -6
    case .open: return 0
    case .leaving: return -4
    }
  }
}

private struct MenuPanelSizeKey: PreferenceKey {
  static let defaultValue: CGSize = .zero
  static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
    value = nextValue()
  }
}
