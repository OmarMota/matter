//
//  VideoEditorSoundSelectionToolbar.swift
//  Matter
//
//  The actions for the selected sounds, in one bar at the bottom of the
//  timeline (studio-timeline mockup): how many are selected, then Duplicate,
//  Mute, Listen, Replace, Edit, Audio Producer (one recorded take) and Delete.
//  The volume is in the side column. It goes when nothing is selected; the
//  right-click menu has the same actions.
//

import SwiftUI

struct VideoEditorSoundSelectionToolbar: View {
  @ObservedObject var state: VideoEditorState

  var body: some View {
    let selected = state.selectedSounds
    if let primary = selected.first {
      let allMuted = selected.allSatisfy(\.isMuted)
      HStack(spacing: 0) {
        HStack(spacing: 8) {
          Rectangle().fill(EditorBrand.selection).frame(width: 8, height: 8)
          Text(L10n.VideoProject.selectedShort(selected.count))
            .font(EditorBrand.mono(11).weight(.medium))
            .tracking(1.1)
            .textCase(.uppercase)
            .foregroundStyle(EditorBrand.chalk)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .overlay(alignment: .trailing) {
          Rectangle().fill(EditorBrand.hairline).frame(width: 1)
        }

        action(L10n.VideoProject.duplicateShort, help: L10n.VideoProject.duplicateSounds) {
          _ = state.duplicateSelectedSounds()
        }
        action(allMuted ? L10n.VideoProject.unmute : L10n.VideoProject.mute, isOn: allMuted) {
          state.toggleSelectedSoundsMuted()
        }
        action(L10n.VideoProject.listen, help: L10n.VideoProject.play) {
          state.auditionSound(id: primary.id)
        }
        .disabled(selected.count != 1)
        if !primary.isMusic {
          action(L10n.VideoProject.replaceShort, help: L10n.VideoProject.replaceSound) {
            state.soundLibraryRequest = .replace(soundID: primary.id)
          }
        }
        action(L10n.VideoProject.editShort, help: L10n.VideoProject.editSound, isOn: state.inspectedSoundId != nil) {
          state.inspectedSoundId = primary.id
        }
        if selected.count == 1, primary.take != nil {
          action(L10n.VideoProject.audioProducerShort, help: L10n.VideoProject.openAudioProducer) {
            state.openAudioProducer(for: primary.id)
          }
        }
        action(L10n.VideoProject.deleteShort, help: L10n.VideoProject.deleteSound) {
          state.deleteSelectedSounds()
        }
      }
      .fixedSize()
      .background(Color(red: 0x16 / 255, green: 0x16 / 255, blue: 0x16 / 255).opacity(0.96))
      .overlay(Rectangle().strokeBorder(EditorBrand.hairline, lineWidth: 1))
      .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
      .environment(\.colorScheme, .dark)
    }
  }

  private func action(
    _ title: String,
    help: String? = nil,
    isOn: Bool = false,
    perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) { Text(title) }
      .buttonStyle(EditorMonoButtonStyle(isOn: isOn, height: 36))
      .help(help ?? title)
  }
}
