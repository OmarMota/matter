//
//  VideoEditorSoundBar.swift
//  Matter
//
//  The Sounds bar, between the picture and the timeline of a video project:
//  always the lane's master level and the Library; with a selection, its
//  volume in dB (all selected sounds at once), mute, Edit (the full inspector)
//  and Replace. The controls a sound needs most sit where they are seen, not
//  inside a popover.
//

import AVFoundation
import SwiftUI

struct VideoEditorSoundBar: View {
  @ObservedObject var state: VideoEditorState

  var body: some View {
    let selected = state.selectedSounds
    HStack(spacing: 10) {
      Image(systemName: "speaker.wave.2")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(EditorBrand.ink60)
      EditorCaption(text: L10n.VideoProject.soundsCaption)

      MatterSlider(
        label: L10n.VideoProject.soundsLevel,
        value: Binding(get: { state.soundsLevel }, set: { state.setSoundsLevel($0) }),
        range: 0 ... 1,
        step: 0.01,
        format: { VideoEditorSoundClip.decibelLabel(for: $0) },
        height: 28
      )
      .frame(width: 210)
      .help(L10n.VideoProject.soundsLevelHint)

      Button {
        state.soundLibraryRequest = .add(atSequence: CMTimeGetSeconds(state.currentTime))
      } label: {
        Label(L10n.VideoProject.library, systemImage: "books.vertical")
          .font(EditorBrand.sans(12))
      }
      .buttonStyle(EditorBarButtonStyle())
      .help(L10n.VideoProject.libraryHint)

      Rectangle().fill(EditorBrand.hairline).frame(width: 1, height: 22)

      if let primary = selected.first {
        Text(selected.count == 1 ? primary.name : L10n.VideoProject.selectedCount(selected.count))
          .font(EditorBrand.sans(12.5, weight: .semibold))
          .foregroundStyle(EditorBrand.chalk)
          .lineLimit(1)
          .frame(maxWidth: 140, alignment: .leading)

        MatterSlider(
          label: L10n.VideoProject.volume,
          value: Binding(get: { primary.volume }, set: { state.setSelectedSoundsVolume($0) }),
          range: VideoEditorSoundClip.volumeRange,
          step: 0.01,
          format: { VideoEditorSoundClip.decibelLabel(for: $0) },
          height: 28
        )
        .frame(width: 230)

        Button {
          state.toggleSelectedSoundsMuted()
        } label: {
          Image(systemName: selected.allSatisfy(\.isMuted) ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(EditorIconButtonStyle(size: 28, isOn: selected.allSatisfy(\.isMuted)))
        .help(selected.allSatisfy(\.isMuted) ? L10n.VideoProject.unmute : L10n.VideoProject.mute)

        Button(L10n.VideoProject.editEllipsis) { state.inspectedSoundId = primary.id }
          .buttonStyle(EditorBarButtonStyle())
          .disabled(selected.count > 1)
        if !primary.isMusic {
          Button(L10n.VideoProject.replaceEllipsis) {
            state.soundLibraryRequest = .replace(soundID: primary.id)
          }
          .buttonStyle(EditorBarButtonStyle())
          .help(L10n.VideoProject.replaceHint)
        }
      } else {
        Text(L10n.VideoProject.soundBarHint)
          .font(EditorBrand.sans(11.5, weight: .regular))
          .foregroundStyle(EditorBrand.ink40)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .frame(height: 44)
    .background(EditorBrand.panel)
  }
}

/// A hairline text button for the Sounds bar.
struct EditorBarButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    EditorBarButtonBody(configuration: configuration)
  }
}

private struct EditorBarButtonBody: View {
  let configuration: ButtonStyle.Configuration
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  var body: some View {
    configuration.label
      .font(EditorBrand.sans(12))
      .foregroundStyle(isHovered && isEnabled ? EditorBrand.chalk : EditorBrand.ink80)
      .padding(.horizontal, 10)
      .frame(height: 28)
      .background(EditorBrand.ink(isHovered && isEnabled ? 0.08 : 0.03))
      .overlay(Rectangle().strokeBorder(EditorBrand.control, lineWidth: 1))
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
  }
}
