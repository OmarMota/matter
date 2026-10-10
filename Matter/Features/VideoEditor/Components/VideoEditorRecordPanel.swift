//
//  VideoEditorRecordPanel.swift
//  Matter
//
//  One place to record on the timeline and to clean what was recorded: the
//  armed track (the Voice, or an effect track for foley), the preset the take
//  is cleaned with, the 3-2-1 and whether the video plays its sound; the
//  Record button with the input meter; and the Audio Producer for the take
//  (the one just recorded, the selected one, or the one opened from its
//  right-click menu): input / room / output, preset, each step on or off,
//  Original, Apply.
//

import SwiftUI

struct VideoEditorRecordPanel: View {
  @ObservedObject var state: VideoEditorState

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      recordSection
      Rectangle().fill(EditorBrand.hairline).frame(height: 1)
      VideoEditorAudioProducerView(state: state)
    }
    .padding(14)
    .frame(width: 340)
    .background(EditorBrand.panel)
    .environment(\.colorScheme, .dark)
  }

  // MARK: - Record

  private var recordSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        EditorCaption(text: L10n.VideoProject.recordTitle)
        Spacer()
        if let status = statusText {
          Text(status)
            .font(EditorBrand.mono(10))
            .foregroundStyle(state.isRecording ? EditorBrand.selection : EditorBrand.ink50)
            .lineLimit(2)
            .multilineTextAlignment(.trailing)
        }
      }

      HStack(spacing: 8) {
        Text(L10n.VideoProject.recordOnto.uppercased())
          .font(EditorBrand.mono(9.5))
          .foregroundStyle(EditorBrand.ink50)
        Picker("", selection: $state.recordTarget) {
          ForEach(state.recordTargets) { track in
            Text(track.label).tag(track.id)
          }
        }
        .labelsHidden()
        .disabled(state.isRecording)
        Button {
          state.recordTarget = state.addSoundTrack()
        } label: {
          Text("+").font(EditorBrand.mono(12))
        }
        .buttonStyle(EditorIconButtonStyle(size: 24))
        .help(L10n.VideoProject.newTrack)
        .disabled(state.isRecording)
      }

      VideoEditorPresetPicker(
        presets: VideoEditorTakeProcessor.Preset.presets(for: state.recordKind),
        selection: Binding(get: { state.effectiveRecordPreset }, set: { state.recordPreset = $0 })
      )
      .disabled(state.isRecording)

      Toggle(L10n.VideoProject.recordCountdown, isOn: $state.recordUsesCountdown)
        .toggleStyle(.checkbox)
        .font(EditorBrand.sans(11.5, weight: .regular))
        .disabled(state.isRecording)
      Toggle(L10n.VideoProject.recordPlaysSound, isOn: $state.recordPlaysSound)
        .toggleStyle(.checkbox)
        .font(EditorBrand.sans(11.5, weight: .regular))
        .disabled(state.isRecording)

      HStack(spacing: 10) {
        Button {
          state.toggleRecording()
        } label: {
          HStack(spacing: 8) {
            Rectangle()
              .fill(state.isRecording ? EditorBrand.onSelection : EditorBrand.selection)
              .frame(width: 9, height: 9)
            Text(state.isRecording ? L10n.VideoProject.recordStop : L10n.VideoProject.recordStart)
              .font(EditorBrand.mono(10.5))
              .textCase(.uppercase)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            EditorKbd(keys: ["R"])
          }
          .padding(.horizontal, 10)
          .frame(height: 30)
          .foregroundStyle(state.isRecording ? EditorBrand.onSelection : EditorBrand.chalk)
          .background(state.isRecording ? EditorBrand.selection : EditorBrand.ink(0.08))
          .overlay(Rectangle().strokeBorder(state.isRecording ? EditorBrand.selection : EditorBrand.ink(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(state.recordingSession?.phase == .processing || state.project == nil)

        // The input level while the mic is open.
        GeometryReader { geometry in
          ZStack(alignment: .leading) {
            Rectangle().fill(EditorBrand.ink(0.1))
            Rectangle()
              .fill(EditorBrand.ink(0.8))
              .frame(width: geometry.size.width * CGFloat(meterFraction))
          }
        }
        .frame(width: 70, height: 3)
      }

      HStack(spacing: 6) {
        EditorKbd(keys: ["R"])
        Text("·").foregroundStyle(EditorBrand.ink40)
        EditorKbd(keys: ["Space"])
        Text("·").foregroundStyle(EditorBrand.ink40)
        EditorKbd(keys: ["Esc"])
        Spacer()
      }
      Text(L10n.VideoProject.recordHint)
        .font(EditorBrand.sans(11, weight: .regular))
        .foregroundStyle(EditorBrand.ink50)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var meterFraction: Double {
    guard let level = state.recordingSession?.level, level > 0 else { return 0 }
    // -60…0 dBFS
    return max(0, min(1, (20 * log10(Double(level)) + 60) / 60))
  }

  private var statusText: String? {
    guard let session = state.recordingSession else { return state.recordStatus }
    switch session.phase {
    case .countdown(let n): return n > 0 ? L10n.VideoProject.countdown(n) : nil
    case .recording:
      return L10n.VideoProject.recordStatusRecording + " · " + EditorBrand.clockTenths(max(0, session.current - session.startSequence))
    case .processing: return L10n.VideoProject.recordStatusProcessing
    }
  }
}

// MARK: - Audio Producer

/// The cleaning of one recorded take: what it measured as recorded, the
/// preset, every step on or off, Original (all off) and Apply (clean the raw
/// recording again).
struct VideoEditorAudioProducerView: View {
  @ObservedObject var state: VideoEditorState
  @State private var preset: VideoEditorTakeProcessor.Preset = .podcast
  @State private var disabled: Set<VideoEditorTakeProcessor.Step> = []
  @State private var shownTakeID: String?
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      EditorCaption(text: L10n.VideoProject.audioProducer)
      if let clip = state.producerTake, let take = clip.take {
        content(clip, take)
          .onAppear { load(clip, take) }
          .onChange(of: clip.id) { _ in load(clip, take) }
      } else {
        Text(L10n.VideoProject.producerNoTake)
          .font(EditorBrand.sans(11.5, weight: .regular))
          .foregroundStyle(EditorBrand.ink50)
      }
    }
  }

  private func load(_ clip: VideoEditorSoundClip, _ take: VideoEditorTakeInfo) {
    guard shownTakeID != clip.id else { return }
    shownTakeID = clip.id
    preset = take.preset
    disabled = Set(take.disabled)
    error = nil
  }

  @ViewBuilder
  private func content(_ clip: VideoEditorSoundClip, _ take: VideoEditorTakeInfo) -> some View {
    let busy = state.processingTakeIDs.contains(clip.id)
    let settings = VideoEditorTakeProcessor.settings(for: preset)
    Text(clip.name)
      .font(EditorBrand.sans(13, weight: .semibold))
      .foregroundStyle(EditorBrand.chalk)

    HStack(spacing: 2) {
      meter(L10n.VideoProject.producerInput, take.inputLoudness.map { String(format: "%.1f", $0) }, "LUFS")
      meter(L10n.VideoProject.producerRoom, take.room.map { String(format: "%.1f", $0) }, "dB")
      meter(
        L10n.VideoProject.producerOutput,
        disabled.contains(.loudness) ? nil : settings.loudness.map { String(format: "%.0f", $0) } ?? "−1",
        settings.loudness == nil ? "dBFS" : "LUFS",
        on: !disabled.contains(.loudness)
      )
    }

    VideoEditorPresetPicker(presets: VideoEditorTakeProcessor.Preset.presets(for: take.kind), selection: $preset)

    VStack(spacing: 0) {
      ForEach(VideoEditorTakeProcessor.Step.steps(for: take.kind), id: \.self) { step in
        let on = !disabled.contains(step)
        HStack(spacing: 10) {
          Button {
            if on { disabled.insert(step) } else { disabled.remove(step) }
          } label: {
            Text(on ? "ON" : "OFF")
              .font(EditorBrand.mono(9.5))
              .foregroundStyle(on ? EditorBrand.on : EditorBrand.ink40)
              .frame(width: 30, alignment: .leading)
          }
          .buttonStyle(.plain)
          Text(L10n.VideoProject.stepTitle(step))
            .font(EditorBrand.sans(12, weight: .regular))
            .foregroundStyle(on ? EditorBrand.ink80 : EditorBrand.ink40)
          Spacer()
          Text(Self.detail(step, settings, take))
            .font(EditorBrand.mono(9.5))
            .foregroundStyle(on ? EditorBrand.ink50 : EditorBrand.ink(0.25))
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(EditorBrand.hairline).frame(height: 1) }
      }
    }

    if let error {
      Text(error).font(EditorBrand.sans(11, weight: .regular)).foregroundStyle(EditorBrand.selection)
    }
    Text(L10n.VideoProject.producerHint)
      .font(EditorBrand.sans(11, weight: .regular))
      .foregroundStyle(EditorBrand.ink50)
      .fixedSize(horizontal: false, vertical: true)

    HStack {
      Button(L10n.VideoProject.producerOriginal) {
        disabled = Set(VideoEditorTakeProcessor.Step.allCases)
      }
      .buttonStyle(.plain)
      .font(EditorBrand.mono(10.5))
      .foregroundStyle(EditorBrand.ink80)
      Button(L10n.VideoProject.play) { state.auditionSound(id: clip.id) }
        .buttonStyle(.plain)
        .font(EditorBrand.mono(10.5))
        .foregroundStyle(EditorBrand.ink80)
      Spacer()
      Button {
        Task { @MainActor in
          do {
            error = nil
            try await state.reprocessTake(id: clip.id, preset: preset, disabled: disabled)
          } catch {
            self.error = error.localizedDescription
          }
        }
      } label: {
        Text(busy ? L10n.VideoProject.recordStatusProcessing : L10n.VideoProject.producerApply)
          .font(EditorBrand.mono(10.5))
          .textCase(.uppercase)
          .padding(.horizontal, 12)
          .frame(height: 26)
          .foregroundStyle(Color.black)
          .background(EditorBrand.chalk)
      }
      .buttonStyle(.plain)
      .disabled(busy || (preset == take.preset && disabled == Set(take.disabled)))
    }
  }

  private func meter(_ title: String, _ value: String?, _ unit: String, on: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title.uppercased()).font(EditorBrand.mono(8.5)).foregroundStyle(EditorBrand.ink50)
      Text((value ?? "—").replacingOccurrences(of: "-", with: "−"))
        .font(EditorBrand.mono(14))
        .foregroundStyle(on ? EditorBrand.on : EditorBrand.chalk)
        .monospacedDigit()
      Text(unit).font(EditorBrand.mono(8.5)).foregroundStyle(EditorBrand.ink40)
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.black.opacity(0.45))
  }

  static func detail(
    _ step: VideoEditorTakeProcessor.Step,
    _ s: VideoEditorTakeProcessor.Settings,
    _ take: VideoEditorTakeInfo
  ) -> String {
    switch step {
    case .highPass: return "\(Int(s.highPass)) Hz"
    case .noise: return s.noiseRangeDB > 0 ? "−\(Int(s.noiseRangeDB)) dB · " + (take.noise != nil ? "3-2-1" : "auto") : "—"
    case .gate: return s.gateRangeDB.map { "−\(Int($0)) dB" } ?? "—"
    case .deEss: return s.deEss.map { "\(Int($0 * 100)) %" } ?? "—"
    case .eq:
      guard let eq = s.eq else { return "—" }
      return String(format: "%+.1f · %+.1f · %+.1f", eq.low, eq.presence, eq.air).replacingOccurrences(of: "-", with: "−")
    case .compressor: return s.compressor.ratio > 1 ? "\(Int(s.compressor.ratio)):1" : "—"
    case .loudness: return s.loudness.map { "\(Int($0)) LUFS".replacingOccurrences(of: "-", with: "−") } ?? "peak −1 dB"
    }
  }
}

/// A segmented row of presets, the selected one in chalk.
struct VideoEditorPresetPicker: View {
  let presets: [VideoEditorTakeProcessor.Preset]
  @Binding var selection: VideoEditorTakeProcessor.Preset

  var body: some View {
    HStack(spacing: 2) {
      ForEach(presets, id: \.self) { preset in
        Button {
          selection = preset
        } label: {
          Text(L10n.VideoProject.presetTitle(preset).uppercased())
            .font(EditorBrand.mono(9.5))
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .foregroundStyle(selection == preset ? Color.black : EditorBrand.ink60)
            .background(selection == preset ? EditorBrand.chalk : Color.clear)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(2)
    .background(Color.black.opacity(0.45))
  }
}
