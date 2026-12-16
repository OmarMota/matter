//
//  StreamingWAVWriter.swift
//  Matter
//
//  Appends 16 kHz mono audio to a 16-bit WAV file as it arrives, so an
//  hour-long meeting never sits in memory. Sizes in the header are patched
//  on close (and on every flush, so a crash leaves a playable file).
//

import Foundation

nonisolated final class StreamingWAVWriter: @unchecked Sendable {
  let url: URL
  let sampleRate: Int
  private let handle: FileHandle
  private let lock = NSLock()
  private var dataBytes: UInt32 = 0
  private var pendingSinceFlush = 0
  private var closed = false

  /// When the first sample arrived, to line this track up with the other.
  private(set) var firstSampleAt: Date?

  init(url: URL, sampleRate: Int = 16_000) throws {
    self.url = url
    self.sampleRate = sampleRate
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: url.path, contents: Self.header(sampleRate: sampleRate, dataBytes: 0))
    handle = try FileHandle(forWritingTo: url)
    handle.seekToEndOfFile()
  }

  /// `startedAt`: when the first of these samples was heard, for audio
  /// recorded before the file existed (a dictation that became a meeting).
  func append(_ samples: [Float], startedAt: Date? = nil) {
    guard !samples.isEmpty else { return }
    var data = Data(capacity: samples.count * 2)
    for s in samples {
      var v = Int16(max(-1, min(1, s)) * 32_767).littleEndian
      withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
    lock.lock()
    defer { lock.unlock() }
    guard !closed else { return }
    if firstSampleAt == nil { firstSampleAt = startedAt ?? Date() }
    handle.write(data)
    dataBytes &+= UInt32(data.count)
    pendingSinceFlush += samples.count
    if pendingSinceFlush > sampleRate * 10 { // every ~10 s
      pendingSinceFlush = 0
      patchHeader()
    }
  }

  /// Silence at the current end — used to align a track that started late.
  func appendSilence(seconds: Double) {
    guard seconds > 0.01 else { return }
    append([Float](repeating: 0, count: Int(seconds * Double(sampleRate))))
  }

  func close() {
    lock.lock()
    defer { lock.unlock() }
    guard !closed else { return }
    closed = true
    patchHeader()
    try? handle.close()
  }

  var duration: Double {
    lock.lock()
    defer { lock.unlock() }
    return Double(dataBytes / 2) / Double(sampleRate)
  }

  /// Samples between two times of a 16 kHz 16-bit mono WAV written by this
  /// type, also while it is still being written.
  static func samples(_ url: URL, from start: Double, to end: Double, sampleRate: Int = 16_000) -> [Float] {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
    defer { try? handle.close() }
    let first = max(0, Int(start * Double(sampleRate)))
    let count = Int(end * Double(sampleRate)) - first
    guard count > 0 else { return [] }
    try? handle.seek(toOffset: UInt64(44 + first * 2))
    guard let data = try? handle.read(upToCount: count * 2) else { return [] }
    return data.withUnsafeBytes { raw in
      raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32_767 }
    }
  }

  private func patchHeader() {
    let position = handle.offsetInFile
    handle.seek(toFileOffset: 0)
    handle.write(Self.header(sampleRate: sampleRate, dataBytes: dataBytes))
    handle.seek(toFileOffset: position)
  }

  private static func header(sampleRate: Int, dataBytes: UInt32) -> Data {
    var data = Data()
    func put<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
    let rate = UInt32(sampleRate)
    data.append(contentsOf: Array("RIFF".utf8)); put((36 &+ dataBytes).littleEndian)
    data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16).littleEndian)
    put(UInt16(1).littleEndian); put(UInt16(1).littleEndian)
    put(rate.littleEndian); put((rate * 2).littleEndian)
    put(UInt16(2).littleEndian); put(UInt16(16).littleEndian)
    data.append(contentsOf: Array("data".utf8)); put(dataBytes.littleEndian)
    return data
  }
}
