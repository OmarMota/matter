//
//  VideoEditorSoundSelectionToolbar.swift
//  Matter
//
//  The actions for the selected sounds, floating just above them on their
//  lane: volume in dB (every selected sound at once), mute, Replace…, Edit
//  (presets and mix) and Delete. It follows the selection as it changes and
//  goes when nothing is selected. The right-click menu has the same actions.
//

import SwiftUI

struct VideoEditorSoundSelectionToolbar: View {
  @ObservedObject var state: VideoEditorState

  static let height: CGFloat = 30
  static let width: CGFloat = 440

  var body: some View {
    let selected = state.selectedSounds
    if let primary = selected.first {
      let allMuted = selected.allSatisfy(\.isMuted)
      HStack(spacing: 6) {
        Text(selected.count == 1 ? primary.name : L10n.VideoProject.selectedCount(selected.count))
          .font(EditorBrand.sans(11.5, weight: .semibold))
          .foregroundStyle(EditorBrand.chalk)
          .lineLimit(1)
          .frame(maxWidth: 86, alignment: .leading)

        MatterSlider(
          label: L10n.VideoProject.volume,
          value: Binding(
            get: { VideoEditorDecibels.decibels(fromLinear: primary.volume) },
            set: { state.setSelectedSoundsVolume(VideoEditorDecibels.linear(fromDecibels: $0)) }
          ),
          range: VideoEditorDecibels.floor ... 6,
          step: 0.5,
          format: VideoEditorLaneHeaderLabel.full,
          height: 24
        )
        .frame(width: 206)

        Button {
          state.toggleSelectedSoundsMuted()
        } label: {
          Image(systemName: allMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: 10, weight: .semibold))
        }
        .buttonStyle(EditorIconButtonStyle(size: 24, isOn: allMuted))
        .help(allMuted ? L10n.VideoProject.unmute : L10n.VideoProject.mute)

        if !primary.isMusic {
          Button {
            state.soundLibraryRequest = .replace(soundID: primary.id)
          } label: {
            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .semibold))
          }
          .buttonStyle(EditorIconButtonStyle(size: 24))
          .help(L10n.VideoProject.replaceSound)
        }

        Button {
          state.inspectedSoundId = primary.id
        } label: {
          Image(systemName: "slider.horizontal.3").font(.system(size: 10, weight: .semibold))
        }
        .buttonStyle(EditorIconButtonStyle(size: 24, isOn: state.inspectedSoundId != nil))
        .help(L10n.VideoProject.editSound)

        Button {
          state.deleteSelectedSounds()
        } label: {
          Image(systemName: "trash").font(.system(size: 10, weight: .semibold))
        }
        .buttonStyle(EditorIconButtonStyle(size: 24))
        .help(L10n.VideoProject.deleteSound)
      }
      .padding(.horizontal, 6)
      .frame(width: Self.width, height: Self.height)
      .background(EditorBrand.panel)
      .overlay(Rectangle().strokeBorder(EditorBrand.ink(0.3), lineWidth: 1))
      .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
      .environment(\.colorScheme, .dark)
    }
  }
}
