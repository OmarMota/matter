//
//  VideoEditorSoundInspector.swift
//  Matter
//
//  One sound's settings, in a popover on its block: volume (with its dB), mute,
//  Sound Studio's presets (Original plus every SoundDSP variant) and its mix,
//  fades for the music bed, Play, Reset, Delete and "apply to all clicks".
//  Every change goes through the editor state, so it is undoable and saved
//  with the project.
//

import SwiftUI

struct VideoEditorSoundInspector: View {
  @ObservedObject var state: VideoEditorState
  let soundId: String
  var onClose: () -> Void

  var body: some View {
    Group {
      if let clip = state.soundClips.first(where: { $0.id == soundId }) {
        content(clip)
      } else {
        Text(L10n.VideoProject.soundRemoved)
          .font(EditorBrand.sans(12))
          .foregroundStyle(EditorBrand.ink60)
          .padding(16)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .environment(\.colorScheme, .dark)
  }

  // MARK: - Content

  private func content(_ clip: VideoEditorSoundClip) -> some View {
    let effect = clip.effect ?? VideoEditorSoundEffect()
    return VStack(alignment: .leading, spacing: 10) {
      header(clip)

      VStack(spacing: 6) {
        // In dB, so a step is a step you hear (linear gain crowds the top).
        MatterSlider(
          label: L10n.VideoProject.volume,
          value: Binding(
            get: { VideoEditorDecibels.decibels(fromLinear: clip.volume) },
            set: { state.setSoundVolume(id: clip.id, VideoEditorDecibels.linear(fromDecibels: $0)) }
          ),
          range: VideoEditorDecibels.floor ... 6,
          step: 0.5,
          format: VideoEditorLaneHeaderLabel.full,
          height: 40,
          rounded: true
        )
        if clip.isMusic {
          MatterSlider(
            label: L10n.VideoProject.fadeIn,
            value: Binding(get: { clip.fadeIn }, set: { state.setSoundFades(id: clip.id, fadeIn: $0) }),
            range: 0 ... VideoEditorSoundClip.maxFade,
            step: 0.1,
            format: { String(format: "%.1f s", $0) },
            height: 40,
            rounded: true
          )
          MatterSlider(
            label: L10n.VideoProject.fadeOut,
            value: Binding(get: { clip.fadeOut }, set: { state.setSoundFades(id: clip.id, fadeOut: $0) }),
            range: 0 ... VideoEditorSoundClip.maxFade,
            step: 0.1,
            format: { String(format: "%.1f s", $0) },
            height: 40,
            rounded: true
          )
        }
      }

      if clip.isMusic {
        duckingSection(clip)
      }

      EditorCaption(text: L10n.VideoProject.preset)
      presetGrid(selected: effect.variant, clipID: clip.id)
      Text(VideoEditorSoundEffect.detail(for: effect.variant))
        .font(EditorBrand.sans(11, weight: .regular))
        .foregroundStyle(EditorBrand.ink50)

      EditorCaption(text: L10n.VideoProject.mix)
      mixSliders(clip, effect: effect)

      actions(clip)
    }
    .padding(14)
  }

  private func header(_ clip: VideoEditorSoundClip) -> some View {
    HStack(spacing: 8) {
      Image(systemName: VideoEditorSoundLaneView.symbol(for: clip))
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(EditorBrand.chalk)
      VStack(alignment: .leading, spacing: 1) {
        Text(clip.name)
          .font(EditorBrand.sans(13, weight: .semibold))
          .foregroundStyle(EditorBrand.chalk)
          .lineLimit(1)
        Text(subtitle(clip))
          .font(EditorBrand.sans(12))
          .foregroundStyle(EditorBrand.ink40)
          .lineLimit(1)
      }
      Spacer(minLength: 6)
      if state.renderingSoundIDs.contains(clip.id) {
        ProgressView().controlSize(.small)
          .help(L10n.VideoProject.rendering)
      }
      Button {
        state.toggleSoundMuted(id: clip.id)
      } label: {
        Image(systemName: clip.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
          .font(.system(size: 11, weight: .semibold))
      }
      .buttonStyle(EditorIconButtonStyle(size: 28, isOn: clip.isMuted))
      .help(clip.isMuted ? L10n.VideoProject.unmute : L10n.VideoProject.mute)
      Button {
        state.auditionSound(id: clip.id)
      } label: {
        Image(systemName: "play.fill").font(.system(size: 10, weight: .semibold))
      }
      .buttonStyle(EditorIconButtonStyle(size: 28))
      .help(L10n.VideoProject.play)
    }
  }

  private func subtitle(_ clip: VideoEditorSoundClip) -> String {
    let time = state.soundSequenceStart(for: clip).map { EditorBrand.clockTenths($0) } ?? "—"
    let length = String(format: "%.2f s", state.soundDuration(for: clip))
    return "\(clip.kind.capitalized) · \(time) · \(length)"
  }

  // MARK: - Ducking

  private func duckingSection(_ clip: VideoEditorSoundClip) -> some View {
    let ducking = clip.ducking
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        EditorCaption(text: L10n.VideoProject.ducking)
        Spacer()
        Toggle("", isOn: Binding(
          get: { ducking.isEnabled },
          set: { value in state.setDucking(id: clip.id) { $0.isEnabled = value } }
        ))
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
        .help(L10n.VideoProject.duckingHint)
      }
      if ducking.isEnabled {
        MatterSlider(
          label: L10n.VideoProject.duckDepth,
          value: Binding(
            get: { ducking.depth },
            set: { value in state.setDucking(id: clip.id, coalescingKey: "depth") { $0.depth = value } }
          ),
          range: VideoEditorDucking.depthRange,
          step: 1,
          format: { String(format: "%.0f dB", $0).replacingOccurrences(of: "-", with: "−") },
          height: 40,
          rounded: true
        )
        duckTime(clip, "attack", L10n.VideoProject.attack, ducking.attack, VideoEditorDucking.attackRange, 0.005) {
          $0.attack = $1
        }
        duckTime(clip, "hold", L10n.VideoProject.hold, ducking.hold, VideoEditorDucking.holdRange, 0.01) {
          $0.hold = $1
        }
        duckTime(clip, "release", L10n.VideoProject.release, ducking.release, VideoEditorDucking.releaseRange, 0.01) {
          $0.release = $1
        }
        Toggle(isOn: Binding(
          get: { ducking.followsVideoAudio },
          set: { value in state.setDucking(id: clip.id) { $0.followsVideoAudio = value } }
        )) {
          Text(L10n.VideoProject.duckUnderVideoAudio)
            .font(EditorBrand.sans(11.5))
            .foregroundStyle(EditorBrand.ink80)
        }
        .toggleStyle(.checkbox)
        .help(L10n.VideoProject.duckUnderVideoAudioHint)
      }
    }
  }

  private func duckTime(
    _ clip: VideoEditorSoundClip,
    _ key: String,
    _ label: String,
    _ value: TimeInterval,
    _ range: ClosedRange<TimeInterval>,
    _ step: Double,
    _ apply: @escaping (inout VideoEditorDucking, TimeInterval) -> Void
  ) -> some View {
    MatterSlider(
      label: label,
      value: Binding(
        get: { value },
        set: { newValue in state.setDucking(id: clip.id, coalescingKey: key) { apply(&$0, newValue) } }
      ),
      range: range,
      step: step,
      format: { "\(Int(($0 * 1000).rounded())) ms" },
      height: 40,
      rounded: true
    )
  }

  // MARK: - Presets

  private func presetGrid(selected: String, clipID: String) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
      ForEach(VideoEditorSoundEffect.choices, id: \.self) { variant in
        let isOn = selected == variant
          || (variant == VideoEditorSoundEffect.original && SoundDSP.Variant(rawValue: selected) == nil)
        Button {
          state.setSoundVariant(id: clipID, variant)
        } label: {
          Text(VideoEditorSoundEffect.title(for: variant))
            .font(EditorBrand.sans(11))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .foregroundStyle(isOn ? EditorBrand.chalkInk : EditorBrand.soft)
            .background(isOn ? EditorBrand.chalk : EditorBrand.ink(0.06), in: Radius.controlRect(forHeight: 26))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(VideoEditorSoundEffect.detail(for: variant))
      }
    }
  }

  // MARK: - Mix

  @ViewBuilder
  private func mixSliders(_ clip: VideoEditorSoundClip, effect: VideoEditorSoundEffect) -> some View {
    let mix = effect.mix
    let remade = !effect.isOriginal
    VStack(spacing: 4) {
      slider(clip, "pitch", L10n.VideoProject.pitch, mix.pitch, -12 ... 12, 1,
             { $0 == 0 ? "0 st" : String(format: "%+.0f st", $0) }) { $0.pitch = $1 }
      if remade {
        slider(clip, "length", L10n.VideoProject.length, mix.length, 50 ... 200, 5,
               { "\(Int($0))%" }) { $0.length = $1 }
      }
      slider(clip, "brightness", L10n.VideoProject.brightness, mix.brightness, 0 ... 100, 1,
             { "\(Int($0.rounded()))" }) { $0.brightness = $1 }
      slider(clip, "body", L10n.VideoProject.body, mix.body, -9 ... 9, 1,
             { String(format: "%+.0f dB", $0) }) { $0.body = $1 }
      slider(clip, "space", L10n.VideoProject.space, mix.space, 0 ... 100, 1,
             { "\(Int($0.rounded()))" }) { $0.space = $1 }
      slider(clip, "punch", L10n.VideoProject.punch, mix.punch, 0 ... 100, 1,
             { "\(Int($0.rounded()))" }) { $0.punch = $1 }
      if remade {
        slider(clip, "timbre", L10n.VideoProject.timbre, mix.timbre, 0 ... 100, 1,
               { "\(Int($0.rounded()))" }) { $0.timbre = $1 }
      }
    }
  }

  private func slider(
    _ clip: VideoEditorSoundClip,
    _ key: String,
    _ label: String,
    _ value: Double,
    _ range: ClosedRange<Double>,
    _ step: Double,
    _ format: @escaping (Double) -> String,
    _ apply: @escaping (inout VideoEditorSoundMix, Double) -> Void
  ) -> some View {
    MatterSlider(
      label: label,
      value: Binding(
        get: { value },
        set: { newValue in
          state.setSoundMix(id: clip.id, coalescingKey: key) { apply(&$0, newValue) }
        }
      ),
      range: range,
      step: step,
      format: format,
      height: 40,
      rounded: true
    )
  }

  // MARK: - Actions

  private func actions(_ clip: VideoEditorSoundClip) -> some View {
    let others = state.soundsOfSameKind(as: clip.id)
    return VStack(alignment: .leading, spacing: 8) {
      if others > 0 {
        Button {
          state.applySoundToAllOfKind(id: clip.id)
        } label: {
          Label(L10n.VideoProject.applyToAll(kind: clip.kind, count: others + 1), systemImage: "square.on.square")
            .font(EditorBrand.sans(12))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .foregroundStyle(EditorBrand.ink94)
            .background(EditorBrand.ink(0.07), in: Radius.controlRect(forHeight: 30))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.VideoProject.applyToAllHint)
      }
      HStack(spacing: 8) {
        Button(L10n.VideoProject.reset) { state.resetSound(id: clip.id) }
          .buttonStyle(.plain)
          .font(EditorBrand.sans(11.5))
          .foregroundStyle(EditorBrand.ink60)
          .help(L10n.VideoProject.resetHint)
        Spacer()
        Button(role: .destructive) {
          state.deleteSound(id: clip.id)
          onClose()
        } label: {
          Label(L10n.VideoProject.deleteSound, systemImage: "trash")
            .font(EditorBrand.sans(11.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(MenuPanelStyle.rec)
      }
    }
    .padding(.top, 4)
  }
}
