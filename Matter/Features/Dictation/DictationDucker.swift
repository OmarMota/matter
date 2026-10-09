//
//  DictationDucker.swift
//  Matter
//
//  Turns whatever is playing down while you dictate, and back up after, so
//  your own voice sits on top of the music. It fades the output device's
//  volume rather than using macOS voice processing, whose ducking also puts
//  a Bluetooth headset into call mode (mono, 16 kHz).
//
//  The volume to come back to is kept in UserDefaults, so a crash mid-take
//  doesn't leave the Mac quiet: the next launch restores it.
//

import AppKit
import CoreAudio

final class DictationDucker {
  static let shared = DictationDucker()

  /// How loud the rest of the Mac stays while you speak, as a share of the
  /// volume it had.
  private static let duckedShare: Float = 0.25
  private static let fadeDown: TimeInterval = 0.25
  private static let fadeUp: TimeInterval = 0.6
  private static let savedKey = "dictationDuckedVolume"

  private var device: AudioDeviceID?
  private var original: Float?
  /// The last volume Matter set, to tell its own fade from a change by hand.
  private var lastSet: Float = 0
  private var fade: Timer?

  private init() {}

  /// Puts back a volume left low by a crash during dictation.
  func restoreAfterCrash() {
    let defaults = UserDefaults.standard
    guard let saved = defaults.object(forKey: Self.savedKey) as? Float else { return }
    defaults.removeObject(forKey: Self.savedKey)
    if let device = Self.defaultOutput() { Self.setVolume(saved, on: device) }
  }

  func duck() {
    guard original == nil, let device = Self.defaultOutput(), let volume = Self.volume(of: device), volume > 0.01 else { return }
    self.device = device
    original = volume
    lastSet = volume
    UserDefaults.standard.set(volume, forKey: Self.savedKey)
    animate(on: device, from: volume, to: volume * Self.duckedShare, over: Self.fadeDown)
  }

  func restore() {
    guard let original, let device else { return }
    self.original = nil
    self.device = nil
    UserDefaults.standard.removeObject(forKey: Self.savedKey)
    fade?.invalidate()
    // Changed by hand while dictating (keys, Control Centre): leave it be.
    guard let now = Self.volume(of: device), abs(now - lastSet) < 0.03 else { return }
    animate(on: device, from: now, to: original, over: Self.fadeUp)
  }

  private func animate(on device: AudioDeviceID, from start: Float, to end: Float, over duration: TimeInterval) {
    fade?.invalidate()
    let began = Date()
    let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        let t = Float(min(1, Date().timeIntervalSince(began) / duration))
        let volume = start + (end - start) * t
        Self.setVolume(volume, on: device)
        self?.lastSet = volume
        if t >= 1 {
          timer.invalidate()
          if self?.fade === timer { self?.fade = nil }
        }
      }
    }
    fade = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  // MARK: - Core Audio

  private static func defaultOutput() -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
          device != kAudioObjectUnknown else { return nil }
    return device
  }

  /// The elements that carry volume: the main one, or else each channel
  /// (some USB and Bluetooth devices only have per-channel volume).
  private static func volumeElements(of device: AudioDeviceID) -> [AudioObjectPropertyElement] {
    let candidates: [[AudioObjectPropertyElement]] = [[kAudioObjectPropertyElementMain], [1, 2]]
    for elements in candidates {
      let usable = elements.filter { element in
        var address = volumeAddress(element)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address)
          && AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
      }
      if !usable.isEmpty { return usable }
    }
    return []
  }

  private static func volumeAddress(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
  }

  private static func volume(of device: AudioDeviceID) -> Float? {
    let values = volumeElements(of: device).compactMap { element -> Float? in
      var address = volumeAddress(element)
      var value: Float32 = 0
      var size = UInt32(MemoryLayout<Float32>.size)
      return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
    return values.max()
  }

  private static func setVolume(_ volume: Float, on device: AudioDeviceID) {
    for element in volumeElements(of: device) {
      var address = volumeAddress(element)
      var value = Float32(max(0, min(1, volume)))
      AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }
  }
}
