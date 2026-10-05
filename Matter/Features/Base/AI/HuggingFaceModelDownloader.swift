//
//  HuggingFaceModelDownloader.swift
//  Matter
//
//  Downloads a model repository from Hugging Face into a folder, once, with
//  byte-accurate progress. Files land in a staging folder that is moved into
//  place only when everything arrived, so a half-downloaded model is never
//  loaded. This is the only time Matter's AI goes online.
//

import Foundation

enum HuggingFaceModelDownloader {
  private struct RepoInfo: Decodable {
    struct Sibling: Decodable {
      let rfilename: String
      let size: Int64?
    }
    let siblings: [Sibling]
  }

  /// `progress` is called on the main actor with 0…1.
  static func download(repo: String, to destination: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
    let api = URL(string: "https://huggingface.co/api/models/\(repo)?blobs=true")!
    let (data, _) = try await URLSession.shared.data(from: api)
    let files = try JSONDecoder().decode(RepoInfo.self, from: data).siblings
      .filter { !$0.rfilename.contains("/") && $0.rfilename != "README.md" && !$0.rfilename.hasPrefix(".") }
    let total = max(1, files.reduce(Int64(0)) { $0 + ($1.size ?? 0) })

    let fm = FileManager.default
    let staging = destination.deletingLastPathComponent()
      .appendingPathComponent(".staging-\(destination.lastPathComponent)", isDirectory: true)
    try? fm.removeItem(at: staging)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)

    var completed: Int64 = 0
    for file in files {
      let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(file.rfilename)")!
      let base = completed
      let temp = try await ByteProgressDownload.run(url) { written in
        let fraction = Double(base + written) / Double(total)
        Task { @MainActor in progress(min(fraction, 0.999)) }
      }
      try fm.moveItem(at: temp, to: staging.appendingPathComponent(file.rfilename))
      completed += file.size ?? 0
    }
    try? fm.removeItem(at: destination)
    try fm.moveItem(at: staging, to: destination)
    await MainActor.run { progress(1) }
  }
}

/// One URLSession download with a bytes-written callback.
nonisolated private final class ByteProgressDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let onBytes: @Sendable (Int64) -> Void
  private var continuation: CheckedContinuation<URL, Error>?

  private init(onBytes: @escaping @Sendable (Int64) -> Void) {
    self.onBytes = onBytes
  }

  static func run(_ url: URL, onBytes: @escaping @Sendable (Int64) -> Void) async throws -> URL {
    let delegate = ByteProgressDownload(onBytes: onBytes)
    let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    return try await withCheckedThrowingContinuation { continuation in
      delegate.continuation = continuation
      session.downloadTask(with: url).resume()
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                  totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    onBytes(totalBytesWritten)
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    // The system deletes `location` when this returns; keep a copy.
    let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do {
      if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, status != 200 {
        throw URLError(.badServerResponse)
      }
      try FileManager.default.moveItem(at: location, to: keep)
      continuation?.resume(returning: keep)
    } catch {
      continuation?.resume(throwing: error)
    }
    continuation = nil
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let error {
      continuation?.resume(throwing: error)
      continuation = nil
    }
  }
}
