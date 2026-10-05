//
//  DiagnosticReportExporter.swift
//  Matter
//
//  "Export report": one zip on the Desktop with what's needed to debug a
//  tester's problem — crash summaries, the last diagnostics logs and a short
//  system summary. Sent by hand (chat, email); Matter uploads nothing.
//  Dictation history, recordings and the library are never included.
//

import AppKit
import Foundation

enum DiagnosticReportExporter {
  @discardableResult
  static func export() -> URL? {
    let fm = FileManager.default
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    let staging = fm.temporaryDirectory.appendingPathComponent("Matter-report-\(stamp)", isDirectory: true)
    try? fm.createDirectory(at: staging, withIntermediateDirectories: true)

    if fm.fileExists(atPath: CrashLogCollector.directory.path) {
      try? fm.copyItem(at: CrashLogCollector.directory, to: staging.appendingPathComponent("Crashes"))
    }
    let logs = DiagnosticLogger.shared.logDirectoryURL
    if let files = try? fm.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.contentModificationDateKey]) {
      let recent = files.sorted {
        let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return a > b
      }.prefix(5)
      let dest = staging.appendingPathComponent("Logs", isDirectory: true)
      try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
      for file in recent { try? fm.copyItem(at: file, to: dest.appendingPathComponent(file.lastPathComponent)) }
    }
    try? systemSummary().write(to: staging.appendingPathComponent("system.txt"), atomically: true, encoding: .utf8)

    let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
    let zip = desktop.appendingPathComponent("Matter-report-\(stamp).zip")
    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = ["-c", "-k", "--keepParent", staging.path, zip.path]
    do {
      try ditto.run()
      ditto.waitUntilExit()
    } catch {
      return nil
    }
    try? fm.removeItem(at: staging)
    guard ditto.terminationStatus == 0 else { return nil }
    NSWorkspace.shared.activateFileViewerSelecting([zip])
    return zip
  }

  @MainActor
  private static func systemSummary() -> String {
    let info = Bundle.main.infoDictionary ?? [:]
    let version = info["CFBundleShortVersionString"] as? String ?? "?"
    let build = info["CFBundleVersion"] as? String ?? "?"
    var size = 0
    sysctlbyname("hw.memsize", nil, &size, nil, 0)
    var memory: UInt64 = 0
    sysctlbyname("hw.memsize", &memory, &size, nil, 0)
    var chipSize = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &chipSize, nil, 0)
    var chip = [CChar](repeating: 0, count: max(chipSize, 1))
    sysctlbyname("machdep.cpu.brand_string", &chip, &chipSize, nil, 0)
    return """
    Matter \(version) (\(build))
    macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
    \(String(cString: chip)), \(memory / 1_073_741_824) GB
    Screen Recording: \(CGPreflightScreenCaptureAccess())
    Accessibility: \(AXIsProcessTrusted())
    Speech model: \(DictationController.shared.modelState)
    Polish model: \(DictationTextModel.shared.state)
    Vision model: \(AIModelManager.shared.state)
    """
  }
}
