//
//  MatterSetupWindow.swift
//  Matter
//
//  Setup, for anyone who gets Matter as a zip: what it is, moving the app to
//  Applications by dragging it there (over an older copy, it's the update),
//  the packages to install — each with what it does and what it weighs — the
//  system permissions, and a first dictation.
//
//  Shown at launch on a new Mac, when the app runs from outside Applications
//  while an older copy is installed, and once after an update: then it lists
//  what the previous version left on this Mac and asks which packages to keep.
//  Reopened from the Wall to change the packages.
//

import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class MatterSetupWindowController: NSWindowController, NSWindowDelegate {
  static let shared = MatterSetupWindowController()
  static let completedKey = "setup.completed"
  static let stepKey = "setup.step"
  /// The version that last finished setup; a different one means an update.
  static let lastVersionKey = "setup.lastVersion"
  /// The version the drag replaced, for the page shown after the relaunch.
  static let updatedFromKey = "setup.updatedFrom"
  static let size = CGSize(width: 700, height: 620)

  private let model = MatterSetupModel()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: Self.size),
      styleMask: [.titled, .closable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isMovableByWindowBackground = false // the app icon is dragged inside it
    window.backgroundColor = NSColor(red: 0.04, green: 0.04, blue: 0.04, alpha: 1)
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.center()
    super.init(window: window)
    window.delegate = self
    window.contentView = NSHostingView(rootView: MatterSetupView(model: model) { [weak self] in self?.finish() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// At launch: a new Mac, an update to drag into place, or the first run
  /// of a new version. A Mac that is set up and unchanged never sees it.
  func showIfNeeded() {
    guard let flow = model.launchFlow() else { return }
    present(flow)
  }

  /// From the Wall: change the packages, check the permissions.
  func show() {
    if window?.isVisible == true {
      window?.makeKeyAndOrderFront(nil)
    } else {
      present(.reopened)
    }
  }

  private func present(_ flow: MatterSetupModel.Flow) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    model.begin(flow)
    model.start()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }

  private func finish() {
    model.markFinished()
    close()
    BaseWindowController.shared.show()
  }

  func windowWillClose(_ notification: Notification) {
    model.stop()
  }
}

// MARK: - Model

@MainActor
final class MatterSetupModel: ObservableObject {
  enum Step: String {
    case welcome, install, updated, packages, permissions, tryIt, done
  }

  enum Flow {
    /// Setup was never finished on this Mac.
    case firstRun
    /// A newer copy runs from outside Applications: drag it in.
    case update
    /// First launch of a version this Mac hasn't seen.
    case afterUpdate
    /// Set up, same version, but the packages were never chosen.
    case review
    /// Opened by hand from the Wall.
    case reopened
  }

  enum Grant { case granted, missing, denied }
  enum InstallPhase: Equatable { case idle, working, failed(String) }

  /// How far the app icon travels to land on Applications.
  static let dropDistance: CGFloat = 300

  @Published private(set) var flow: Flow = .firstRun
  @Published private(set) var steps: [Step] = [.welcome]
  @Published var step: Step = .welcome
  @Published private(set) var screen: Grant = .missing
  @Published private(set) var accessibility: Grant = .missing
  @Published private(set) var microphone: Grant = .missing
  @Published private(set) var camera: Grant = .missing
  @Published private(set) var speechReady = false
  @Published private(set) var lastDictation: String?
  @Published var screenAskedOnce = false
  @Published var drag: CGSize = .zero
  @Published private(set) var installPhase: InstallPhase = .idle
  @Published private(set) var inventory: MatterDataInventory?
  @Published private(set) var inventoryBefore: MatterDataInventory?

  let packages: MatterPackageStore
  let installPlan: MatterInstallPlan?
  let version: String
  private let defaults: UserDefaults
  private let dataRoot: URL
  private let settings: () -> [String: Any]
  /// What happens once the app is in Applications; the app relaunches from there.
  var onInstalled: (MatterInstallPlan) -> Void = { MatterInstaller.relaunch(from: $0.destination) }

  private var timer: Timer?
  private var packagesObserver: AnyCancellable?
  private var dictationsAtTry = 0

  init(
    packages: MatterPackageStore? = nil,
    installPlan: MatterInstallPlan? = MatterInstaller.offeredPlan(),
    version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
    defaults: UserDefaults = .standard,
    dataRoot: URL = MatterDataInventory.defaultRoot,
    settings: @escaping () -> [String: Any] = {
      UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
    }
  ) {
    let packages = packages ?? .shared
    self.packages = packages
    self.installPlan = installPlan
    self.version = version
    self.defaults = defaults
    self.dataRoot = dataRoot
    self.settings = settings
    packagesObserver = packages.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
  }

  // MARK: Flow

  var essentialsReady: Bool {
    refreshPermissions()
    packages.refresh()
    // Downloaded counts: at launch the model is still loading.
    return screen == .granted && accessibility == .granted && microphone == .granted
      && packages.status[.speech]?.installed == true
  }

  /// Which setup this launch needs, if any.
  func launchFlow() -> Flow? {
    var completed = defaults.bool(forKey: MatterSetupWindowController.completedKey)
    if let installPlan {
      if !completed { return .firstRun }
      // Set up already: only an older copy in Applications is worth interrupting for.
      if installPlan.isUpdate { return .update }
    }
    if !completed {
      guard essentialsReady else { return .firstRun }
      defaults.set(true, forKey: MatterSetupWindowController.completedKey)
      completed = true
    }
    if defaults.string(forKey: MatterSetupWindowController.lastVersionKey) != version { return .afterUpdate }
    return packages.hasChosen ? nil : .review
  }

  func begin(_ flow: Flow) {
    self.flow = flow
    packages.refresh()
    packages.resetWanted()
    switch flow {
    case .firstRun: steps = [.welcome] + (installPlan == nil ? [] : [.install]) + [.packages, .permissions, .tryIt, .done]
    case .update: steps = [.install]
    case .afterUpdate:
      // macOS can take an update for a new app (beta.4 and earlier were signed
      // ad hoc) and ask again: then the update shows the permissions too.
      let resumingPermissions = defaults.string(forKey: MatterSetupWindowController.stepKey) == Step.permissions.rawValue
      steps = [.updated] + (packages.hasChosen ? [] : [.packages])
        + (essentialPermissionsMissing || resumingPermissions ? [.permissions] : []) + [.done]
    case .review: steps = [.packages, .done]
    case .reopened: steps = [.packages, .permissions, .tryIt, .done]
    }
    // A first run, or an update asking for permissions, picks up where it
    // stopped (it restarts after the move to Applications and after Screen
    // Recording is allowed).
    let saved = defaults.string(forKey: MatterSetupWindowController.stepKey).flatMap(Step.init(rawValue:))
    step = (resumes ? saved : nil).flatMap { steps.contains($0) ? $0 : nil } ?? steps[0]
    installPhase = .idle
    drag = .zero
    if steps.contains(.updated) {
      inventory = MatterDataInventory.take(dataRoot: dataRoot, settings: settings())
      inventoryBefore = MatterDataInventory.saved(in: defaults)
    }
  }

  var updatedFrom: String? { defaults.string(forKey: MatterSetupWindowController.updatedFromKey) }

  var canGoBack: Bool { steps.first != step && installPhase != .working }

  func back() {
    guard let index = steps.firstIndex(of: step), index > 0 else { return }
    go(to: steps[index - 1])
  }

  func advance() {
    guard var index = steps.firstIndex(of: step) else { return }
    index += 1
    // Nothing to try without the speech package.
    if index < steps.count, steps[index] == .tryIt, !packages.isWanted(.speech) { index += 1 }
    go(to: steps[min(index, steps.count - 1)])
  }

  private func go(to next: Step) {
    step = next
    if resumes { defaults.set(next.rawValue, forKey: MatterSetupWindowController.stepKey) }
  }

  /// The flows that come back to their step after a relaunch.
  private var resumes: Bool { flow == .firstRun || flow == .afterUpdate }

  /// Screen Recording, Accessibility or the microphone isn't allowed (the camera is optional).
  var essentialPermissionsMissing: Bool {
    refreshPermissions()
    return screen != .granted || accessibility != .granted || microphone != .granted
  }

  func markFinished() {
    defaults.set(true, forKey: MatterSetupWindowController.completedKey)
    defaults.set(version, forKey: MatterSetupWindowController.lastVersionKey)
    for key in [MatterSetupWindowController.stepKey, MatterSetupWindowController.updatedFromKey, MatterDataInventory.savedKey] {
      defaults.removeObject(forKey: key)
    }
  }

  func start() {
    refresh()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  func enterTry() {
    dictationsAtTry = DictationController.shared.history.entries.count
    lastDictation = nil
  }

  func refresh() {
    refreshPermissions()
    packages.refresh()
    guard step == .tryIt else { return }
    speechReady = DictationController.shared.modelState == .ready
    let entries = DictationController.shared.history.entries
    if entries.count > dictationsAtTry { lastDictation = entries.first?.text }
  }

  private func refreshPermissions() {
    screen = CGPreflightScreenCaptureAccess() ? .granted : .missing
    accessibility = AXIsProcessTrusted() ? .granted : .missing
    microphone = Self.grant(AVCaptureDevice.authorizationStatus(for: .audio))
    camera = Self.grant(AVCaptureDevice.authorizationStatus(for: .video))
  }

  private static func grant(_ status: AVAuthorizationStatus) -> Grant {
    switch status {
    case .authorized: return .granted
    case .notDetermined: return .missing
    default: return .denied
    }
  }

  // MARK: Install

  /// The icon is over the Applications folder.
  var isOverApplications: Bool {
    drag.width > Self.dropDistance * 0.62 && abs(drag.height) < 96
  }

  func dropAppIcon() {
    guard isOverApplications else {
      drag = .zero
      return
    }
    drag = CGSize(width: Self.dropDistance, height: 0)
    install()
  }

  /// Replaces the copy in Applications with this one and reopens Matter from
  /// there. Only the app bundle is written; what the user made is counted
  /// first, so the next launch can show it's all still there.
  func install() {
    guard let plan = installPlan, installPhase != .working else { return }
    installPhase = .working
    drag = CGSize(width: Self.dropDistance, height: 0)
    MatterDataInventory.take(dataRoot: dataRoot, settings: settings()).save(to: defaults)
    if let from = plan.installedVersion { defaults.set(from, forKey: MatterSetupWindowController.updatedFromKey) }
    Task {
      await MatterInstaller.quitInstalledCopy(at: plan.destination)
      do {
        try await Task.detached { try MatterInstaller.install(plan) }.value
        if flow == .firstRun { defaults.set(Step.packages.rawValue, forKey: MatterSetupWindowController.stepKey) }
        onInstalled(plan)
      } catch {
        installPhase = .failed(error.localizedDescription)
        drag = .zero
      }
    }
  }

  func revealApplications() {
    guard let plan = installPlan else { return }
    NSWorkspace.shared.activateFileViewerSelecting([plan.source])
    NSWorkspace.shared.open(plan.destination.deletingLastPathComponent())
  }

  // MARK: Actions

  func requestScreen() {
    screenAskedOnce = true
    Task {
      // Switched on but not yet active needs only the restart; anything else
      // may be an older build's entry, cleared so macOS lists this build afresh.
      if await ScreenCaptureManager.shared.probeScreenCapturePermission() { return }
      StalePrivacyGrant.clear(.screenCapture)
      if !CGRequestScreenCaptureAccess() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
      }
    }
  }

  func requestAccessibility() {
    if !AXIsProcessTrusted() { StalePrivacyGrant.clear(.accessibility) }
    DictationController.shared.requestAccessibility()
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
  }

  func request(_ media: AVMediaType) {
    let status = AVCaptureDevice.authorizationStatus(for: media)
    if status == .notDetermined {
      AVCaptureDevice.requestAccess(for: media) { _ in }
    } else {
      let pane = media == .audio ? "Privacy_Microphone" : "Privacy_Camera"
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
  }

  /// Screen Recording only takes effect after a relaunch.
  func relaunch() {
    MatterInstaller.relaunch(from: Bundle.main.bundleURL)
  }
}

// MARK: - View

private let accent = Color(red: 0.18, green: 0.55, blue: 1)
private let removal = Color(red: 1, green: 0.45, blue: 0.38)
private let panel = Color(red: 0.02, green: 0.02, blue: 0.02)

private struct SetupPill: ButtonStyle {
  var primary = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12.5, weight: .medium))
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .foregroundStyle(primary ? Color.black : Color.white.opacity(0.9))
      .background(Capsule().fill(primary ? Color.white : Color.black.opacity(0.4)))
      .overlay(Capsule().strokeBorder(primary ? Color.white : Color.white.opacity(0.15)))
      .opacity(configuration.isPressed ? 0.8 : 1)
  }
}

struct MatterSetupView: View {
  @ObservedObject var model: MatterSetupModel
  var onFinish: () -> Void

  private var packages: MatterPackageStore { model.packages }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Group {
        switch model.step {
        case .welcome: welcome
        case .install: install
        case .updated: updated
        case .packages: packagesStep
        case .permissions: permissions
        case .tryIt: tryIt
        case .done: done
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      footer
    }
    .padding(.horizontal, 36)
    .padding(.top, 40)
    .padding(.bottom, 24)
    .foregroundStyle(.white)
    .frame(width: MatterSetupWindowController.size.width, height: MatterSetupWindowController.size.height)
    .background(Color(red: 0.04, green: 0.04, blue: 0.04))
  }

  private var header: some View {
    let index = model.steps.firstIndex(of: model.step) ?? 0
    return HStack(spacing: 6) {
      if model.steps.count > 1 {
        ForEach(Array(model.steps.enumerated()), id: \.offset) { offset, step in
          Capsule()
            .fill(offset <= index ? Color.white : Color.white.opacity(0.15))
            .frame(width: step == model.step ? 22 : 8, height: 4)
        }
      }
      Spacer()
      Text(model.steps.count > 1 ? "\(headerLabel) · \(index + 1) OF \(model.steps.count)" : headerLabel)
        .font(.system(size: 10.5, design: .monospaced))
        .tracking(0.8)
        .foregroundStyle(.white.opacity(0.4))
    }
    .padding(.bottom, 30)
    .animation(.easeOut(duration: 0.2), value: model.step)
  }

  private var headerLabel: String {
    switch model.flow {
    case .update, .afterUpdate: return "UPDATE"
    case .firstRun, .review, .reopened: return "SETUP"
    }
  }

  private func title(_ eyebrow: String, _ text: String, _ note: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(eyebrow.uppercased())
        .font(.system(size: 10.5, design: .monospaced)).tracking(0.8)
        .foregroundStyle(.white.opacity(0.5))
      Text(text)
        .font(.system(size: 30, weight: .medium)).tracking(-0.6)
      Text(note)
        .font(.system(size: 14))
        .foregroundStyle(.white.opacity(0.6))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 540, alignment: .leading)
    }
    .padding(.bottom, 22)
  }

  private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(spacing: 0, content: content)
      .background(RoundedRectangle(cornerRadius: 16).fill(panel))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1)))
  }

  private func meta(_ text: String, _ color: Color = .white.opacity(0.4)) -> some View {
    Text(text.uppercased())
      .font(.system(size: 10, design: .monospaced)).tracking(0.6)
      .foregroundStyle(color)
      .lineLimit(1)
  }

  // MARK: Steps

  private var welcome: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("Welcome", "Matter", "Captures, recordings and everything you save, in one visual library — plus dictation in any app. It all runs on this Mac, and you install only the parts you use.")
      VStack(alignment: .leading, spacing: 14) {
        feature("camera.viewfinder", "Capture and record", "Screenshots, scrolling captures, screen recordings, annotations.")
        feature("square.grid.2x2", "The Base", "A library for images, videos, links and documents, described by on-device AI.")
        feature("mic", "Voice", "Hold Ctrl anywhere and talk. Your words, cleaned up in your style, typed where you are.")
        feature("lock", "Private by design", "No account, no cloud. Packages are downloaded once, then nothing leaves your Mac.")
      }
    }
  }

  private func feature(_ symbol: String, _ name: String, _ note: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: symbol)
        .font(.system(size: 14))
        .frame(width: 34, height: 34)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.system(size: 14, weight: .medium))
        Text(note).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55))
      }
    }
  }

  // MARK: Install

  @ViewBuilder
  private var install: some View {
    if let plan = model.installPlan {
      VStack(alignment: .leading, spacing: 0) {
        if let old = plan.installedVersion {
          title("Update", "Drag Matter onto Applications", "This is Matter \(plan.newVersion); Applications has \(old). Drag the icon across: the old app is replaced and Matter reopens. Nothing you made is inside the app, so nothing is lost.")
        } else {
          title("Install", "Drag Matter onto Applications", "Matter is running from \(plan.source.deletingLastPathComponent().lastPathComponent). Drag the icon across to keep it in Applications; Matter reopens from there and setup continues.")
        }
        HStack(spacing: 0) {
          well(
            icon: NSWorkspace.shared.icon(forFile: plan.source.path), name: "Matter", note: "\(plan.newVersion) · new",
            lit: false, labelled: model.installPhase != .working
          )
          .scaleEffect(model.installPhase == .working ? 0.8 : 1)
          .opacity(model.installPhase == .working ? 0.6 : 1)
          .offset(model.drag)
          .zIndex(1)
          .gesture(
            DragGesture()
              .onChanged { if model.installPhase != .working { model.drag = $0.translation } }
              .onEnded { _ in withAnimation(.easeOut(duration: 0.22)) { model.dropAppIcon() } }
          )
          dragHint
            .frame(width: MatterSetupModel.dropDistance - 148)
          well(
            icon: NSWorkspace.shared.icon(forFile: "/Applications"), name: "Applications",
            note: plan.installedVersion.map { "has \($0)" } ?? "no Matter yet", lit: model.isOverApplications
          )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .background(RoundedRectangle(cornerRadius: 16).fill(panel))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1)))

        Group {
          switch model.installPhase {
          case .idle:
            Text(MatterInstaller.isSignedAdHoc(plan.destination)
              ? "Stays as it is: dictations, meetings, projects, the library, settings, shortcuts, linked folders and the packages already downloaded. macOS asks for the permissions once more: the next page shows which."
              : "Stays as it is: dictations, meetings, projects, the library, settings, shortcuts, linked folders, permissions and the packages already downloaded.")
              .foregroundStyle(.white.opacity(0.45))
          case .working:
            Text(plan.isUpdate ? "Replacing Matter \(plan.installedVersion ?? "") in Applications…" : "Copying Matter to Applications…")
              .foregroundStyle(.white.opacity(0.7))
          case .failed(let message):
            HStack(alignment: .top) {
              Text("Couldn't do it from here: \(message) Nothing was changed.").foregroundStyle(removal)
              Spacer()
              Button("Show in Finder", action: model.revealApplications).buttonStyle(SetupPill())
            }
          }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 14)
      }
    }
  }

  private func well(icon: NSImage, name: String, note: String, lit: Bool, labelled: Bool = true) -> some View {
    VStack(spacing: 8) {
      Image(nsImage: icon)
        .resizable()
        .interpolation(.high)
        .frame(width: 96, height: 96)
      Group {
        Text(name).font(.system(size: 13, weight: .medium))
        meta(note, lit ? accent : .white.opacity(0.4))
      }
      .opacity(labelled ? 1 : 0)
    }
    .frame(width: 148, height: 156)
    .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(lit ? 0.08 : 0)))
    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(lit ? accent : Color.clear, lineWidth: 1))
    .contentShape(Rectangle())
  }

  private var dragHint: some View {
    HStack(spacing: 5) {
      ForEach(0..<5, id: \.self) { index in
        Circle().fill(Color.white.opacity(0.12 + Double(index) * 0.07)).frame(width: 3, height: 3)
      }
      Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
    }
    .padding(.bottom, 44)
  }

  // MARK: Updated

  private var updated: some View {
    VStack(alignment: .leading, spacing: 0) {
      title(
        "Updated", "Matter \(model.version)",
        (model.updatedFrom.map { "It replaced \($0) in Applications. " } ?? "")
          + "Everything you made is where it was: it lives outside the app, so replacing the app doesn't touch it."
      )
      if let inventory = model.inventory {
        let missing = Set(model.inventoryBefore.map { inventory.missing(comparedTo: $0).map(\.id) } ?? [])
        card {
          ForEach(Array(inventory.lines.enumerated()), id: \.element.id) { index, line in
            if index > 0 { divider }
            HStack(spacing: 14) {
              Image(systemName: line.symbol).font(.system(size: 13)).frame(width: 22)
              Text(line.label).font(.system(size: 13.5, weight: .medium))
              Spacer()
              Text("\(line.count)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white.opacity(0.6))
              if missing.contains(line.id) {
                let before = model.inventoryBefore?.lines.first { $0.id == line.id }?.count ?? 0
                Label("\(before - line.count) missing", systemImage: "exclamationmark.triangle")
                  .font(.system(size: 12, weight: .medium)).foregroundStyle(removal)
                  .frame(width: 104, alignment: .trailing)
              } else {
                Label(model.inventoryBefore == nil ? "Found" : "Still here", systemImage: "checkmark")
                  .font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
                  .frame(width: 104, alignment: .trailing)
              }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
          }
        }
        Text(model.inventoryBefore == nil
          ? "Counted in ~/Library/Application Support/Matter and in Matter's preferences."
          : "Counted before the old app was replaced and again now.")
          .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
          .padding(.top, 12)
      }
    }
  }

  // MARK: Packages

  /// On a Mac that had Matter before the packages were a choice.
  private var isKeeping: Bool { !packages.hasChosen && !packages.installed.isEmpty }

  private var packagesStep: some View {
    VStack(alignment: .leading, spacing: 0) {
      if isKeeping {
        title("Already on this Mac", "Which packages do you keep?", "Matter found these from the version you had. Untick what you don't use: its files are deleted and the space comes back. Dictations, meetings, projects and the library aren't touched.")
      } else {
        title("Your setup", "Choose what Matter installs", "Nothing here is installed unless you tick it. Each package downloads once, then works offline. Change it whenever you want from the Wall's ··· menu.")
      }
      card {
        ForEach(Array(MatterPackage.all.enumerated()), id: \.element.id) { index, package in
          if index > 0 { divider }
          packageRow(package)
        }
      }
      HStack {
        meta("\(packages.wanted.count) of \(MatterPackage.all.count) ticked")
        Spacer()
        meta(packagesSummary)
      }
      .padding(.top, 12)
      .padding(.horizontal, 4)
    }
  }

  private var packagesSummary: String {
    var parts: [String] = []
    if packages.downloadBytes > 0 { parts.append("Download \(MatterPackage.size(packages.downloadBytes))") }
    if packages.freedBytes > 0 { parts.append("Frees \(MatterPackage.size(packages.freedBytes))") }
    if let free = packages.freeBytes { parts.append("\(MatterPackage.size(free)) free on this Mac") }
    return parts.joined(separator: " · ")
  }

  private func packageRow(_ package: MatterPackage) -> some View {
    let status = packages.status[package.id] ?? MatterPackageStatus()
    let wanted = packages.isWanted(package.id)
    let linkable = package.source == .linkedFolder && !status.installed
    return Button {
      if linkable { packages.linkVideoProducer() } else { packages.toggle(package.id) }
    } label: {
      VStack(spacing: 8) {
        HStack(alignment: .top, spacing: 12) {
          RoundedRectangle(cornerRadius: 5)
            .fill(wanted ? Color.white : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(wanted ? 1 : 0.3)))
            .overlay(Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.black).opacity(wanted ? 1 : 0))
            .frame(width: 17, height: 17)
            .padding(.top, 1)
          Image(systemName: package.symbol).font(.system(size: 14)).frame(width: 22).padding(.top, 1)
          VStack(alignment: .leading, spacing: 3) {
            Text(package.name).font(.system(size: 13.5, weight: .medium))
            Text(package.does).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
              .fixedSize(horizontal: false, vertical: true)
            meta(package.contents + (package.requires.map { " · needs \(MatterPackage.named($0).name)" } ?? ""), .white.opacity(0.32))
          }
          Spacer(minLength: 12)
          VStack(alignment: .trailing, spacing: 4) {
            Text(MatterPackage.size(packages.bytes(of: package.id)))
              .font(.system(size: 13, weight: .medium, design: .monospaced))
              .foregroundStyle(.white.opacity(wanted || status.installed ? 0.9 : 0.5))
            packageState(package, status, wanted: wanted, linkable: linkable)
          }
        }
        if let progress = status.progress {
          GeometryReader { geo in
            ZStack(alignment: .leading) {
              Capsule().fill(Color.white.opacity(0.12))
              Capsule().fill(Color.white).frame(width: geo.size.width * progress)
            }
          }
          .frame(height: 2)
          .padding(.leading, 63)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 11)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private func packageState(_ package: MatterPackage, _ status: MatterPackageStatus, wanted: Bool, linkable: Bool) -> some View {
    if let progress = status.progress {
      meta("Downloading \(Int(progress * 100))%", .white.opacity(0.7))
    } else if status.installed {
      if wanted {
        meta(status.message ?? "On this Mac", accent)
      } else {
        meta(package.source == .linkedFolder ? "Will be unlinked" : "Will be deleted", removal)
      }
    } else if let message = status.message {
      meta(message, removal).frame(maxWidth: 190, alignment: .trailing)
    } else if linkable {
      meta("Link its folder")
    } else {
      meta(wanted ? "Will download" : "Not installed", .white.opacity(wanted ? 0.7 : 0.4))
    }
  }

  // MARK: Permissions

  private var permissions: some View {
    VStack(alignment: .leading, spacing: 0) {
      title(
        "Permissions",
        model.flow == .afterUpdate ? "Allow Matter once more" : "Let Matter see, hear and type",
        model.flow == .afterUpdate
          ? "macOS asks again after this update, one last time: from now on updates keep them. Click Allow and switch Matter on in the pane that opens. Matter clears the old entry first, so the switch starts off: turn it on. This page updates by itself."
          : "macOS asks for each one separately. Click Allow, switch Matter on in the pane that opens, then come back — this page updates by itself."
      )
      card {
        permissionRow("rectangle.dashed", "Screen Recording", "Screenshots and recordings", model.screen, action: model.requestScreen)
        if model.screen != .granted && model.screenAskedOnce {
          HStack {
            Text("Switched it on? macOS applies it after Matter restarts.")
              .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
            Spacer()
            Button("Restart Matter", action: model.relaunch).buttonStyle(SetupPill())
          }
          .padding(.horizontal, 16).padding(.bottom, 12)
        }
        divider
        permissionRow("accessibility", "Accessibility", "Hear Ctrl, paste dictation, capture shortcuts", model.accessibility, action: model.requestAccessibility)
        divider
        permissionRow("mic", "Microphone", "Dictation and voice-overs", model.microphone) { model.request(.audio) }
        divider
        permissionRow("video", "Camera", "Optional — camera bubble in recordings", model.camera) { model.request(.video) }
      }
    }
  }

  private var divider: some View {
    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
  }

  private func permissionRow(_ symbol: String, _ name: String, _ note: String, _ grant: MatterSetupModel.Grant, action: @escaping () -> Void) -> some View {
    HStack(spacing: 14) {
      Image(systemName: symbol).font(.system(size: 14)).frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.system(size: 13.5, weight: .medium))
        Text(note).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
      }
      Spacer()
      switch grant {
      case .granted:
        Label("Allowed", systemImage: "checkmark")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(accent)
      case .missing:
        Button("Allow", action: action).buttonStyle(SetupPill(primary: true))
      case .denied:
        Button("Open Settings", action: action).buttonStyle(SetupPill())
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 13)
  }

  private var tryIt: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("Try it", "Hold Ctrl and talk", "Click in the box below, hold the Control key, say a sentence and let go. Double-tap Ctrl to keep listening hands-free; tap it again to stop.")
      if !model.speechReady {
        Text("The Voice package is still downloading or getting ready — wait a moment, or finish and try later.")
          .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
      } else {
        TryField()
          .frame(height: 120)
        if let text = model.lastDictation {
          Label("Dictated: \(text)", systemImage: "checkmark")
            .font(.system(size: 12.5)).foregroundStyle(accent)
            .padding(.top, 12)
            .lineLimit(2)
        }
      }
    }
    .onAppear { model.enterTry() }
  }

  private var done: some View {
    VStack(alignment: .leading, spacing: 0) {
      title("All set", "Matter is ready", "Find it in the menu bar and the Dock. The Wall is your library; Voice keeps every dictation. Reopen this setup from the Wall's ··· menu to add or remove a package.")
      VStack(alignment: .leading, spacing: 10) {
        shortcut("Ctrl", "Hold to dictate · double-tap for hands-free")
        shortcut("⌘V", "Paste into the Base · copy anything first")
        shortcut("Menu bar", "Capture, record and every tool")
      }
    }
  }

  private func shortcut(_ key: String, _ note: String) -> some View {
    HStack(spacing: 12) {
      Text(key)
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.2)))
      Text(note).font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
    }
  }

  // MARK: Footer

  private var footer: some View {
    HStack {
      if model.canGoBack {
        Button("Back", action: model.back).buttonStyle(SetupPill())
      }
      Spacer()
      switch model.step {
      case .done:
        Button("Open Matter", action: onFinish).buttonStyle(SetupPill(primary: true))
      case .install:
        if model.flow == .firstRun, model.installPhase != .working {
          skip("Keep it here for now")
        }
        Button(model.installPlan?.isUpdate == true ? "Update" : "Move to Applications", action: model.install)
          .buttonStyle(SetupPill(primary: true))
          .disabled(model.installPhase == .working)
          .opacity(model.installPhase == .working ? 0.4 : 1)
      case .packages:
        Button(packagesAction) {
          packages.apply()
          model.advance()
        }
        .buttonStyle(SetupPill(primary: true))
      case .permissions, .tryIt:
        skip("Skip for now")
        Button("Continue", action: model.advance).buttonStyle(SetupPill(primary: true))
      case .welcome, .updated:
        Button(model.step == .welcome ? "Get started" : "Continue", action: model.advance).buttonStyle(SetupPill(primary: true))
      }
    }
  }

  /// The button says what it is about to do to the disk.
  private var packagesAction: String {
    let deleted = packages.toRemove.filter { MatterPackage.named($0).source != .linkedFolder }.count
    if deleted > 0 {
      return "Delete \(deleted) package\(deleted == 1 ? "" : "s") · free \(MatterPackage.size(packages.freedBytes))"
    }
    if packages.downloadBytes > 0 { return "Download \(MatterPackage.size(packages.downloadBytes))" }
    return isKeeping ? "Keep them all" : "Continue"
  }

  private func skip(_ label: String) -> some View {
    Button(label, action: model.advance)
      .buttonStyle(.plain)
      .font(.system(size: 12.5))
      .foregroundStyle(.white.opacity(0.5))
      .padding(.trailing, 10)
  }
}

/// A plain text box to dictate into during setup.
private struct TryField: NSViewRepresentable {
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    if let text = scroll.documentView as? NSTextView {
      text.font = .systemFont(ofSize: 14)
      text.textColor = .white
      text.insertionPointColor = .white
      text.backgroundColor = NSColor(white: 1, alpha: 0.04)
      text.drawsBackground = true
      text.textContainerInset = NSSize(width: 10, height: 10)
      text.isRichText = false
    }
    scroll.wantsLayer = true
    scroll.layer?.cornerRadius = 12
    scroll.layer?.borderWidth = 1
    scroll.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
    return scroll
  }

  func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
