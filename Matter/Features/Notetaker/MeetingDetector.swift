//
//  MeetingDetector.swift
//  Matter
//
//  Notices a call starting, without listening to it: the camera or the
//  microphone in use by another app, plus a meeting window on screen
//  (Zoom, Teams, FaceTime, Webex, a Slack huddle, or a browser tab on Meet,
//  Zoom, Teams, Whereby, Jitsi). Window titles are readable thanks to the
//  Screen Recording permission. Polls every few seconds; cheap system calls.
//

import AppKit
import CoreAudio
import CoreMediaIO

@MainActor
final class MeetingDetector {
  struct Signal: Equatable {
    var app: String
  }

  /// Fires when a meeting looks like it started, and with nil when it ended.
  var onChange: (Signal?) -> Void = { _ in }
  /// Matter's own microphone use (dictation, meeting notes) doesn't count.
  var isOwnMicrophoneBusy: () -> Bool = { false }

  private var timer: Timer?
  private var current: Signal?
  private var streak = 0
  private var quietStreak = 0

  func start() {
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.poll() }
    }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    current = nil
  }

  private func poll() {
    let detected = Self.detect(ownMicBusy: isOwnMicrophoneBusy())
    if let detected {
      quietStreak = 0
      streak += 1
      // Two polls in a row (~6 s): not a blip, not a voice memo.
      if current == nil, streak >= 2 {
        current = detected
        onChange(detected)
      }
    } else {
      streak = 0
      quietStreak += 1
      // Calls have quiet moments; call it over after ~30 s without signals.
      if current != nil, quietStreak >= 10 {
        current = nil
        onChange(nil)
      }
    }
  }

  static func detect(ownMicBusy: Bool) -> Signal? {
    let camera = isCameraInUse()
    let microphone = !ownMicBusy && isMicrophoneInUse()
    let window = meetingWindow()
    if let window, camera || microphone { return Signal(app: window) }
    if camera && microphone { return Signal(app: "a call") }
    return nil
  }

  // MARK: - Windows

  private static let meetingApps: [(owner: String, label: String, titleHint: String?)] = [
    ("zoom.us", "Zoom", nil),
    ("Microsoft Teams", "Microsoft Teams", nil),
    ("FaceTime", "FaceTime", nil),
    ("Webex", "Webex", nil),
    ("Slack", "a Slack huddle", "huddle"),
    ("Discord", "Discord", nil),
    ("WhatsApp", "WhatsApp", nil),
  ]

  private static let browsers: Set<String> = [
    "Google Chrome", "Safari", "Arc", "Dia", "Brave Browser", "Microsoft Edge", "Firefox", "Opera", "Vivaldi", "Chromium",
  ]

  private static let webMeetings: [(hint: String, label: String)] = [
    ("meet.google.com", "Google Meet"), ("Meet -", "Google Meet"), ("Meet –", "Google Meet"), ("Google Meet", "Google Meet"),
    ("zoom.us", "Zoom"), ("Zoom Meeting", "Zoom"), ("teams.microsoft", "Microsoft Teams"), ("| Microsoft Teams", "Microsoft Teams"),
    ("whereby", "Whereby"), ("Jitsi", "Jitsi"), ("Around", "Around"),
  ]

  static func meetingWindow() -> String? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
      return nil
    }
    for window in list {
      guard (window[kCGWindowLayer as String] as? Int) == 0 else { continue }
      let owner = window[kCGWindowOwnerName as String] as? String ?? ""
      let title = window[kCGWindowName as String] as? String ?? ""
      if let app = meetingApps.first(where: { $0.owner == owner }) {
        if let hint = app.titleHint {
          if title.localizedCaseInsensitiveContains(hint) { return app.label }
        } else {
          return app.label
        }
      }
      if browsers.contains(owner), let web = webMeetings.first(where: { title.localizedCaseInsensitiveContains($0.hint) }) {
        return web.label
      }
    }
    return nil
  }

  // MARK: - Devices

  static func isMicrophoneInUse() -> Bool {
    var deviceID = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr else {
      return false
    }
    var running = UInt32(0)
    size = UInt32(MemoryLayout<UInt32>.size)
    address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &running) == noErr else { return false }
    return running != 0
  }

  static func isCameraInUse() -> Bool {
    var address = CMIOObjectPropertyAddress(
      mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
      mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
      mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
    )
    var size = UInt32(0)
    guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else {
      return false
    }
    var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
    var used = UInt32(0)
    guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &devices) == noErr else {
      return false
    }
    for device in devices {
      var running = UInt32(0)
      var runningAddress = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
      )
      var runningUsed = UInt32(0)
      if CMIOObjectGetPropertyData(device, &runningAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &runningUsed, &running) == noErr,
         running != 0 {
        return true
      }
    }
    return false
  }
}
