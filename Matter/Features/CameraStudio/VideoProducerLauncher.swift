//
//  VideoProducerLauncher.swift
//  Matter
//
//  Opens Video Producer, the separate web studio next to Matter, in a window of
//  Matter (VideoProducerWindowController).
//  If its server isn't answering on localhost:4321 yet, starts it first
//  (node studio/server.mjs in the chosen Video_Producer folder) and waits for it.
//  The server keeps running after Matter quits, like one started from a terminal.
//

import AppKit
import Foundation

@MainActor
enum VideoProducerLauncher {
  static let port = 4321
  private static var starting = false

  /// Opens `path` (e.g. "/", "/motions", "/p/<id>/") once the studio answers.
  static func open(path: String = "/") {
    guard let url = URL(string: "http://localhost:\(port)\(path)") else { return }
    Task {
      if await isRunning() {
        VideoProducerWindowController.shared.show(url)
        return
      }
      guard !starting else { return }
      starting = true
      defer { starting = false }
      do {
        try start()
      } catch {
        fail(error.localizedDescription)
        return
      }
      for _ in 0..<40 {
        try? await Task.sleep(for: .milliseconds(250))
        if await isRunning() {
          VideoProducerWindowController.shared.show(url)
          return
        }
      }
      fail("The studio didn't answer on localhost:\(port) after 10 seconds. Its log is in \(logURL.path).")
    }
  }

  private static func isRunning() async -> Bool {
    guard let url = URL(string: "http://127.0.0.1:\(port)/") else { return false }
    var request = URLRequest(url: url, timeoutInterval: 0.6)
    request.httpMethod = "HEAD"
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
    return (response as? HTTPURLResponse) != nil
  }

  private static var logURL: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("video-producer-studio.log")
  }

  private static func start() throws {
    guard let folder = VideoProducerLocation.url ?? VideoProducerLocation.choose() else {
      throw LaunchError("Choose the Video_Producer folder first.")
    }
    let server = folder.appendingPathComponent("studio/server.mjs")
    guard FileManager.default.fileExists(atPath: server.path) else {
      throw LaunchError("There's no studio/server.mjs in \(folder.path).")
    }
    guard let node = nodeURL() else {
      throw LaunchError("Node isn't installed, or it isn't in Volta, Homebrew or /usr/local.")
    }
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    let log = try FileHandle(forWritingTo: logURL)
    let process = Process()
    process.executableURL = node
    process.arguments = [server.path, "--port", String(port)]
    process.currentDirectoryURL = folder
    process.standardOutput = log
    process.standardError = log
    try process.run()
  }

  /// Apps launched from Finder don't get the shell's PATH, so look where node usually lives.
  private static func nodeURL() -> URL? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    let dirs = ["\(home)/.volta/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] + envPaths
    for dir in dirs {
      let url = URL(fileURLWithPath: dir).appendingPathComponent("node")
      if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    return nil
  }

  private static func fail(_ message: String) {
    let alert = NSAlert()
    alert.messageText = "Video Producer didn't open"
    alert.informativeText = message
    alert.runModal()
  }

  private struct LaunchError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
}
