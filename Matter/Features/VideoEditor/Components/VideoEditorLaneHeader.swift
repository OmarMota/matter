//
//  VideoEditorLaneHeader.swift
//  Matter
//
//  A sound track's header, in the timeline's left gutter: its name, M (mute)
//  and S (solo), and its level as a hairline meter with the dB under the name.
//  Click the name to select every sound on the track, double-click it (or
//  right-click → Rename) for the name, the level slider and Delete. Drag up or
//  down anywhere on the header to set the level (0.5 dB per point). Level,
//  mute and solo scale every clip on the track, in the preview and the export
//  alike; a soloed track silences the others that are not.
//

import SwiftUI

struct VideoEditorLaneHeader: View {
  @ObservedObject var state: VideoEditorState
  let track: VideoEditorSoundTrack
  let height: CGFloat

  @State private var isPopoverOpen = false
  @State private var dragStartDecibels: Double?
  @State private var name = ""

  private static let decibelsPerPoint = 0.5

  private var isMuted: Bool { state.isTrackMuted(track.id) }
  private var isSoloed: Bool { state.isTrackSoloed(track.id) }
  private var isAudible: Bool { state.isTrackAudible(track.id) }

  private var decibels: Double {
    VideoEditorDecibels.decibels(fromLinear: state.trackLevel(track.id))
  }

  var body: some View {
    HStack(spacing: 6) {
      VStack(alignment: .leading, spacing: 2) {
        Text(track.label.uppercased())
          .font(EditorBrand.mono(11).weight(.medium))
          .tracking(1.1)
          .foregroundStyle(isAudible ? EditorBrand.ink80 : EditorBrand.ink40)
          .strikethrough(!isAudible, color: EditorBrand.ink40)
          .lineLimit(1)
          .truncationMode(.tail)
          .contentShape(Rectangle())
          .onTapGesture(count: 2) { openPopover() }
          .onTapGesture { selectTrack(extending: NSEvent.modifierFlags.contains(.shift)) }
        if height >= 40 {
          Text(L10n.VideoProject.clipCount(state.soundCount(onTrack: track.id)) + " · " + (isMuted ? "OFF" : VideoEditorLaneHeaderLabel.short(decibels) + " dB"))
            .font(EditorBrand.mono(9.5))
            .foregroundStyle(dragStartDecibels != nil ? EditorBrand.chalk : EditorBrand.ink40)
            .monospacedDigit()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 4) {
        if !track.isMusic {
          toggle("R", isOn: state.recordTarget == track.id, color: EditorBrand.selection, help: L10n.VideoProject.armTrack) {
            state.recordTarget = track.id
          }
          .disabled(state.isRecording)
        }
        toggle("M", isOn: isMuted, color: EditorBrand.chalk, help: L10n.VideoProject.muteTrack) { state.toggleTrackMuted(track.id) }
        toggle("S", isOn: isSoloed, color: EditorBrand.on, help: L10n.VideoProject.soloTrack) { state.toggleTrackSolo(track.id) }
      }
    }
    .padding(.leading, 12)
    .padding(.trailing, 10)
    // Room under the name and the count for the level bar.
    .padding(.bottom, 8)
    .frame(height: height)
    // The armed track: an orange edge, as the take will land here.
    .overlay(alignment: .leading) {
      if !track.isMusic, state.recordTarget == track.id {
        Rectangle().fill(EditorBrand.selection).frame(width: 2)
      }
    }
    .overlay(alignment: .bottom) { Rectangle().fill(EditorBrand.ink(0.06)).frame(height: 1) }
    // The level as a hairline along the bottom: 0 dB full, -40 dB empty.
    .overlay(alignment: .bottomLeading) {
      GeometryReader { geometry in
        let fraction = isMuted ? 0 : CGFloat((decibels - VideoEditorDecibels.floor) / -VideoEditorDecibels.floor)
        ZStack(alignment: .leading) {
          Rectangle().fill(EditorBrand.ink(0.1))
          Rectangle().fill(EditorBrand.ink(dragStartDecibels != nil ? 1 : 0.6)).frame(width: geometry.size.width * fraction)
        }
      }
      .frame(height: 3)
      .padding(.leading, 12)
      .padding(.trailing, 10)
      .padding(.bottom, 3)
      .allowsHitTesting(false)
    }
    .contentShape(Rectangle())
    .gesture(levelDrag)
    .popover(isPresented: $isPopoverOpen, arrowEdge: .trailing) { popover }
    .contextMenu { menu }
    .help(L10n.VideoProject.trackHeaderHint)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(track.label)
    .accessibilityValue(isMuted ? L10n.VideoProject.mute : VideoEditorLaneHeaderLabel.full(decibels))
  }

  private func toggle(_ letter: String, isOn: Bool, color: Color, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(letter)
        .font(EditorBrand.mono(10).weight(.medium))
        .frame(width: 20, height: 20)
        .foregroundStyle(isOn ? (color == EditorBrand.selection ? EditorBrand.onSelection : Color.black) : EditorBrand.ink50)
        .background(isOn ? color : Color.clear)
        .overlay(Rectangle().strokeBorder(isOn ? color : EditorBrand.hairline, lineWidth: 1))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
  }

  private func selectTrack(extending: Bool) {
    let ids = Set(state.soundClips.filter { $0.trackID == track.id }.map(\.id))
    guard !ids.isEmpty else { return }
    state.selectedSoundIds = extending ? state.selectedSoundIds.union(ids) : ids
    if state.selectedSoundId == nil || !state.selectedSoundIds.contains(state.selectedSoundId ?? "") {
      state.selectedSoundId = state.soundClips.first { ids.contains($0.id) }?.id
    }
  }

  private func openPopover() {
    name = track.label
    isPopoverOpen = true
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

  @ViewBuilder
  private var menu: some View {
    Button(L10n.VideoProject.renameTrack) { openPopover() }
    Button(L10n.VideoProject.selectTrack) { selectTrack(extending: false) }
      .disabled(state.soundCount(onTrack: track.id) == 0)
    Button(isMuted ? L10n.VideoProject.unmute : L10n.VideoProject.mute) { state.toggleTrackMuted(track.id) }
    if !track.isMusic {
      Divider()
      Button(L10n.VideoProject.newTrack) { state.addSoundTrack() }
      Button(L10n.VideoProject.deleteTrack, role: .destructive) { state.deleteTrack(track.id) }
        .disabled(!state.canDeleteTrack(track.id))
    }
  }

  private var popover: some View {
    VStack(alignment: .leading, spacing: 10) {
      EditorCaption(text: L10n.VideoProject.trackName)
      TextField(L10n.VideoProject.trackName, text: $name)
        .textFieldStyle(.roundedBorder)
        .font(EditorBrand.sans(12))
        .onSubmit { commitName() }
      MatterSlider(
        label: L10n.VideoProject.soundsLevel,
        value: Binding(get: { decibels }, set: { setDecibels($0, coalescing: true) }),
        range: VideoEditorDecibels.floor ... 0,
        step: 0.5,
        format: VideoEditorLaneHeaderLabel.full,
        height: 30
      )
      HStack {
        Toggle(L10n.VideoProject.muteLane, isOn: Binding(get: { isMuted }, set: { _ in state.toggleTrackMuted(track.id) }))
          .toggleStyle(.checkbox)
          .font(EditorBrand.sans(12))
        Spacer()
        if !track.isMusic {
          Button(L10n.VideoProject.deleteTrack, role: .destructive) {
            state.deleteTrack(track.id)
            isPopoverOpen = false
          }
          .disabled(!state.canDeleteTrack(track.id))
          .help(L10n.VideoProject.deleteTrackHint)
        }
      }
      Text(track.isMusic ? L10n.VideoProject.musicLevelHint : L10n.VideoProject.soundsLevelHint)
        .font(EditorBrand.sans(11, weight: .regular))
        .foregroundStyle(EditorBrand.ink50)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(width: 260)
    .background(EditorBrand.panel)
    .environment(\.colorScheme, .dark)
    .onDisappear { commitName() }
  }

  private func commitName() {
    if name.trimmingCharacters(in: .whitespacesAndNewlines) != track.label, !name.isEmpty {
      state.renameTrack(track.id, to: name)
    }
  }

  private func setDecibels(_ value: Double, coalescing: Bool) {
    state.setTrackLevel(track.id, VideoEditorDecibels.linear(fromDecibels: value), coalescing: coalescing)
  }
}

/// dB labels shared by the headers and the selection toolbar.
enum VideoEditorLaneHeaderLabel {
  static func full(_ decibels: Double) -> String {
    decibels <= VideoEditorDecibels.floor + 0.001
      ? "−∞ dB"
      : String(format: "%+.1f dB", decibels).replacingOccurrences(of: "-", with: "−")
  }

  static func short(_ decibels: Double) -> String {
    decibels <= VideoEditorDecibels.floor + 0.001
      ? "−∞"
      : String(format: "%.0f", decibels).replacingOccurrences(of: "-", with: "−")
  }
}
