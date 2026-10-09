//
//  VideoEditorLaneHeader.swift
//  Matter
//
//  The Sounds and Music lanes' headers, in the timeline's left gutter: the
//  lane's icon, its level as a meter and a dB figure. Drag up or down on the
//  header to set the level (0.5 dB per point); click it for a dB slider and
//  the lane's mute. The level scales every clip on the lane, in the preview
//  and the export alike.
//

import SwiftUI

struct VideoEditorLaneHeader: View {
  enum Lane {
    case sounds
    case music
  }

  @ObservedObject var state: VideoEditorState
  let lane: Lane
  let height: CGFloat

  @State private var isPopoverOpen = false
  @State private var dragStartDecibels: Double?

  private static let decibelsPerPoint = 0.5

  private var level: Double {
    lane == .sounds ? state.laneMix.soundsLevel : state.laneMix.musicLevel
  }

  private var isMuted: Bool {
    lane == .sounds ? state.laneMix.soundsMuted : state.laneMix.musicMuted
  }

  private var decibels: Double {
    VideoEditorDecibels.decibels(fromLinear: level)
  }

  var body: some View {
    HStack(spacing: 4) {
      VStack(spacing: 1) {
        Image(systemName: icon)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(isMuted ? EditorBrand.ink40 : (isPopoverOpen || dragStartDecibels != nil ? EditorBrand.chalk : EditorBrand.ink60))
        if height >= 26 {
          Text(isMuted ? "OFF" : Self.shortLabel(decibels))
            .font(EditorBrand.mono(8.5))
            .foregroundStyle(EditorBrand.ink50)
            .monospacedDigit()
        }
      }
      .frame(maxWidth: .infinity)

      // The level as a meter: 0 dB at the top, -40 dB at the bottom.
      GeometryReader { geometry in
        let fraction = isMuted ? 0 : CGFloat((decibels - VideoEditorDecibels.floor) / -VideoEditorDecibels.floor)
        ZStack(alignment: .bottom) {
          Rectangle().fill(EditorBrand.ink(0.1))
          Rectangle().fill(EditorBrand.ink(0.7)).frame(height: geometry.size.height * fraction)
        }
      }
      .frame(width: 3)
      .padding(.vertical, 4)
    }
    .padding(.horizontal, 6)
    .frame(height: height)
    .contentShape(Rectangle())
    .gesture(levelDrag)
    .onTapGesture { isPopoverOpen = true }
    .popover(isPresented: $isPopoverOpen, arrowEdge: .trailing) { popover }
    .help(lane == .sounds ? L10n.VideoProject.soundsLaneHeaderHint : L10n.VideoProject.musicLaneHeaderHint)
    .accessibilityElement()
    .accessibilityLabel(lane == .sounds ? L10n.VideoProject.soundsCaption : L10n.VideoProject.musicCaption)
    .accessibilityValue(isMuted ? L10n.VideoProject.mute : Self.label(decibels))
  }

  private var icon: String {
    switch lane {
    case .sounds: isMuted ? "speaker.slash" : "speaker.wave.2"
    case .music: isMuted ? "speaker.slash" : "music.quarternote.3"
    }
  }

  private var levelDrag: some Gesture {
    DragGesture(minimumDistance: 2)
      .onChanged { value in
        if dragStartDecibels == nil { dragStartDecibels = decibels }
        let target = (dragStartDecibels ?? decibels) - Double(value.translation.height) * Self.decibelsPerPoint
        setDecibels(min(0, max(VideoEditorDecibels.floor, target)), coalescing: true)
      }
      .onEnded { _ in dragStartDecibels = nil }
  }

  private var popover: some View {
    VStack(alignment: .leading, spacing: 10) {
      EditorCaption(text: lane == .sounds ? L10n.VideoProject.soundsCaption : L10n.VideoProject.musicCaption)
      MatterSlider(
        label: L10n.VideoProject.soundsLevel,
        value: Binding(get: { decibels }, set: { setDecibels($0, coalescing: true) }),
        range: VideoEditorDecibels.floor ... 0,
        step: 0.5,
        format: Self.label,
        height: 30
      )
      Toggle(L10n.VideoProject.muteLane, isOn: Binding(
        get: { isMuted },
        set: { value in
          state.setLaneMix { mix in
            if lane == .sounds { mix.soundsMuted = value } else { mix.musicMuted = value }
          }
        }
      ))
      .toggleStyle(.checkbox)
      .font(EditorBrand.sans(12))
      Text(lane == .sounds ? L10n.VideoProject.soundsLevelHint : L10n.VideoProject.musicLevelHint)
        .font(EditorBrand.sans(11, weight: .regular))
        .foregroundStyle(EditorBrand.ink50)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(width: 260)
    .background(EditorBrand.panel)
    .environment(\.colorScheme, .dark)
  }

  private func setDecibels(_ value: Double, coalescing: Bool) {
    let linear = VideoEditorDecibels.linear(fromDecibels: value)
    state.setLaneMix(coalescingKey: coalescing ? "lane-\(lane)" : nil) { mix in
      if lane == .sounds { mix.soundsLevel = linear } else { mix.musicLevel = linear }
    }
  }

  static func label(_ decibels: Double) -> String {
    decibels <= VideoEditorDecibels.floor + 0.001
      ? "−∞ dB"
      : String(format: "%+.1f dB", decibels).replacingOccurrences(of: "-", with: "−")
  }

  static func shortLabel(_ decibels: Double) -> String {
    decibels <= VideoEditorDecibels.floor + 0.001
      ? "−∞"
      : String(format: "%.0f", decibels).replacingOccurrences(of: "-", with: "−")
  }
}
