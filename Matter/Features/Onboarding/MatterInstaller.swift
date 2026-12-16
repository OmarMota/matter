//
//  MatterInstaller.swift
//  Matter
//
//  Putting a new Matter.app in Applications from inside the app: setup shows
//  the app and the Applications folder, the user drags one onto the other,
//  and the copy that was there is replaced. Only the app bundle changes —
//  everything the user made lives in Application Support and in the app's
//  preferences, which the new version reads as they are. `MatterDataInventory`
//  counts those things before and after, so setup can show nothing is gone.
//

import AppKit
import Foundation
import Security

struct MatterInstallPlan: Equatable, Sendable {
  /// The Matter.app that is running, somewhere outside Applications.
  let source: URL
  let destination: URL
  let newVersion: String
  /// The version already in Applications; nil when there's none.
  let installedVersion: String?

  var isUpdate: Bool { installedVersion != nil }
}

enum MatterInstaller {
  /// `MATTER_INSTALL_DIR` points it elsewhere, to try an update without
  /// touching the real Applications folder.
  static var applicationsDirectory: URL {
    if let override = ProcessInfo.processInfo.environment["MATTER_INSTALL_DIR"], !override.isEmpty {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    return URL(fileURLWithPath: "/Applications", isDirectory: true)
  }

  static func version(of app: URL) -> String? {
    let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    return info?["CFBundleShortVersionString"] as? String
  }

  /// The copy at `app` is signed ad hoc (tester builds up to 2.1.0-beta.4): macOS
  /// keyed its permissions to that exact binary, so they don't carry over to this one.
  static func isSignedAdHoc(_ app: URL) -> Bool {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32
    else { return false }
    return flags & SecCodeSignatureFlags.adhoc.rawValue != 0
  }

  /// Nil when this copy already runs from Applications.
  static func plan(running source: URL, applications: URL) -> MatterInstallPlan? {
    let destination = applications.appendingPathComponent("Matter.app", isDirectory: true)
    guard source.resolvingSymlinksInPath().path != destination.resolvingSymlinksInPath().path,
          let newVersion = version(of: source) else { return nil }
    return MatterInstallPlan(source: source, destination: destination, newVersion: newVersion, installedVersion: version(of: destination))
  }

  /// The plan setup offers at launch. Builds run from Xcode stay where they are.
  static func offeredPlan() -> MatterInstallPlan? {
    let source = Bundle.main.bundleURL
    guard !source.path.contains("/DerivedData/"), !source.path.contains("/Build/Products/") else { return nil }
    return plan(running: source, applications: applicationsDirectory)
  }

  enum InstallError: LocalizedError {
    case incompleteCopy

    var errorDescription: String? { "The copy in Applications is incomplete. Nothing was replaced." }
  }

  /// Copies the app next to its destination, checks the copy, then swaps it
  /// in. The old app is only replaced once the new one is whole.
  static func install(_ plan: MatterInstallPlan) throws {
    let fm = FileManager.default
    let folder = plan.destination.deletingLastPathComponent()
    let staging = folder.appendingPathComponent(".Matter-installing-\(UUID().uuidString.prefix(8)).app", isDirectory: true)
    do {
      try fm.copyItem(at: plan.source, to: staging)
      guard version(of: staging) == plan.newVersion else { throw InstallError.incompleteCopy }
      // The user already chose to open this copy; the installed one shouldn't ask again.
      removeQuarantine(staging)
      if fm.fileExists(atPath: plan.destination.path) {
        _ = try fm.replaceItemAt(plan.destination, withItemAt: staging)
      } else {
        try fm.moveItem(at: staging, to: plan.destination)
      }
    } catch {
      try? fm.removeItem(at: staging)
      throw error
    }
  }

  private static func removeQuarantine(_ app: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
    process.arguments = ["-dr", "com.apple.quarantine", app.path]
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
  }

  /// The Matter that runs from the destination has to quit before its files
  /// are replaced. Returns once it's gone, or after five seconds.
  @MainActor
  static func quitInstalledCopy(at destination: URL) async {
    let path = destination.resolvingSymlinksInPath().path
    let mine = ProcessInfo.processInfo.processIdentifier
    let others = NSWorkspace.shared.runningApplications.filter {
      $0.processIdentifier != mine && $0.bundleURL?.resolvingSymlinksInPath().path == path
    }
    guard !others.isEmpty else { return }
    others.forEach { $0.terminate() }
    for _ in 0..<25 {
      try? await Task.sleep(for: .milliseconds(200))
      if others.allSatisfy(\.isTerminated) { return }
    }
  }

  @MainActor
  static func relaunch(from app: URL) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, _ in
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }
}

/// What the user made with Matter, counted. Taken before an update and again
/// after it: the two have to match.
struct MatterDataInventory: Codable, Equatable {
  struct Line: Codable, Equatable, Identifiable {
    var id: String
    var symbol: String
    var label: String
    var count: Int
  }

  var lines: [Line]

  static let savedKey = "setup.inventoryBeforeUpdate"

  nonisolated static var defaultRoot: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Matter", isDirectory: true)
  }

  /// `settings`: the app's saved preferences (shortcuts, folders, links to
  /// other folders such as Video Producer).
  static func take(dataRoot: URL = defaultRoot, settings: [String: Any]) -> MatterDataInventory {
    let fm = FileManager.default
    func folders(_ name: String, holding file: String) -> Int {
      let root = dataRoot.appendingPathComponent(name, isDirectory: true)
      let entries = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
      return entries.filter { fm.fileExists(atPath: root.appendingPathComponent($0).appendingPathComponent(file).path) }.count
    }
    let history = dataRoot.appendingPathComponent("Dictation/history.json")
    let dictations = (try? JSONSerialization.jsonObject(with: Data(contentsOf: history)) as? [Any])?.count ?? 0
    let audio = (try? fm.contentsOfDirectory(atPath: dataRoot.appendingPathComponent("Dictation/Audio").path)) ?? []
    let links = settings.keys.filter { $0.lowercased().hasSuffix("bookmark") }.count
    return MatterDataInventory(lines: [
      Line(id: "dictations", symbol: "mic", label: "Dictations", count: dictations),
      Line(id: "recordings", symbol: "waveform", label: "Voice recordings", count: audio.filter { $0.hasSuffix(".wav") }.count),
      Line(id: "meetings", symbol: "person.2", label: "Meetings", count: folders("Meetings", holding: "meeting.json")),
      Line(id: "projects", symbol: "film", label: "Video projects", count: folders("Projects", holding: "project.json")),
      Line(id: "settings", symbol: "slider.horizontal.3", label: "Settings and shortcuts", count: settings.count - links),
      Line(id: "links", symbol: "link", label: "Linked folders", count: links),
    ])
  }

  /// The lines that have fewer items than `before`.
  func missing(comparedTo before: MatterDataInventory) -> [Line] {
    lines.filter { line in (before.lines.first { $0.id == line.id }?.count ?? 0) > line.count }
  }

  func save(to defaults: UserDefaults) {
    if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.savedKey) }
  }

  static func saved(in defaults: UserDefaults) -> MatterDataInventory? {
    defaults.data(forKey: savedKey).flatMap { try? JSONDecoder().decode(MatterDataInventory.self, from: $0) }
  }
}
