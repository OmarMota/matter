//
//  VideoEditorSideColumn.swift
//  Matter
//
//  The column beside the picture, as the studio's side column: one card with
//  what is being worked on — a sound's settings, Record and the Audio Producer,
//  the selection, or the project when nothing is selected — and under it the
//  keys, in a card that folds to its title. It replaces the popovers that used to open on the
//  timeline, so the timeline never jumps when the selection changes.
//

import AVFoundation
import SwiftUI

struct VideoEditorSideColumn: View {
  @ObservedObject var state: VideoEditorState

  /// The studio's side column is 312 wide.
  static let width: CGFloat = 312

  /// The keys fold away to their title; the choice is kept.
  @AppStorage("videoEditor.keysExpanded") private var keysExpanded = false

  var body: some View {
    ScrollView(.vertical) {
      VStack(spacing: VideoEditorMainView.gap) {
        primary
        keys
      }
      .padding(.bottom, VideoEditorMainView.gap)
    }
    .scrollIndicators(.never)
    .frame(width: Self.width)
  }

  // MARK: - Primary panel

  @ViewBuilder
  private var primary: some View {
    if let id = state.inspectedSoundId {
      closable(L10n.VideoProject.soundCaptionShort, close: { state.inspectedSoundId = nil }) {
        VideoEditorSoundInspector(state: state, soundId: id) { state.inspectedSoundId = nil }
      }
    } else if state.isRecordPanelOpen {
      closable(L10n.VideoProject.recordTitle, close: { state.isRecordPanelOpen = false }) {
        VideoEditorRecordPanel(state: state)
      }
    } else if !state.selectedSounds.isEmpty {
      selection(state.selectedSounds)
    } else {
      nothingSelected
    }
  }

  private func closable<Content: View>(
    _ caption: String,
    close: @escaping () -> Void,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(caption)
          .font(EditorBrand.display(15))
          .foregroundStyle(EditorBrand.ink94)
          .lineLimit(1)
        Spacer()
        Button(action: close) {
          Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(EditorIconButtonStyle(size: 26))
        .help(L10n.VideoProject.close)
        .accessibilityLabel(L10n.VideoProject.close)
      }
      .padding(.leading, 12)
      .padding(.trailing, 6)
      .padding(.top, 8)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .editorPanel()
  }

  private func selection(_ sounds: [VideoEditorSoundClip]) -> some View {
    let ranges = sounds.compactMap { state.soundSequenceRange(for: $0) }
    let from = ranges.map(\.lowerBound).min() ?? 0
    let to = ranges.map(\.upperBound).max() ?? 0
    let trackNames = Set(sounds.map(\.trackID)).compactMap { id in
      (state.soundTracks + [state.musicTrack]).first { $0.id == id }?.label
    }
    let primary = sounds[0]
    return VStack(alignment: .leading, spacing: 8) {
      EditorCaption(text: L10n.VideoProject.selectionCaption)
      Text(sounds.count == 1 ? primary.name : L10n.VideoProject.selectedCount(sounds.count))
        .font(EditorBrand.display(15))
        .foregroundStyle(EditorBrand.ink94)
        .lineLimit(1)
      EditorFacts(rows: [
        (L10n.VideoProject.factFrom, EditorBrand.clockTenths(from)),
        (L10n.VideoProject.factTo, EditorBrand.clockTenths(to)),
        (L10n.VideoProject.factLength, String(format: "%.2f s", max(0, to - from))),
        (L10n.VideoProject.factTrack, trackNames.sorted().joined(separator: ", ")),
      ])
      MatterSlider(
        label: L10n.VideoProject.volume,
        value: Binding(
          get: { VideoEditorDecibels.decibels(fromLinear: primary.volume) },
          set: { state.setSelectedSoundsVolume(VideoEditorDecibels.linear(fromDecibels: $0)) }
        ),
        range: VideoEditorDecibels.floor ... 6,
        step: 0.5,
        format: VideoEditorLaneHeaderLabel.full,
        height: 40,
        rounded: true
      )
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .editorPanel()
  }

  private var nothingSelected: some View {
    let armed = state.recordTargets.first { $0.id == state.recordTarget }?.label ?? "—"
    return VStack(alignment: .leading, spacing: 8) {
      EditorCaption(text: L10n.VideoProject.noSelectionCaption)
      Text(state.displayTitle)
        .font(EditorBrand.display(15))
        .foregroundStyle(EditorBrand.ink94)
        .lineLimit(2)
      EditorFacts(rows: [
        (L10n.VideoProject.factLength, EditorBrand.clockTenths(CMTimeGetSeconds(state.timelineDuration))),
        (L10n.VideoProject.factTracks, "\(state.soundTracks.count)"),
        (L10n.VideoProject.factSounds, "\(state.soundClips.count)"),
        (L10n.VideoProject.factArmed, armed),
      ])
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .editorPanel()
  }

  // MARK: - Keys

  private var keys: some View {
    let rows: [([String], String)] = [
      (["Space"], L10n.VideoProject.keyPlay),
      (["V"], L10n.VideoEditor.selectTool),
      (["C"], L10n.VideoEditor.cutTool),
      (["R"], L10n.VideoProject.keyRecord),
      (["⌘"], L10n.VideoProject.keyAdd),
      (["⇧"], L10n.VideoProject.keyRange),
      (["⌥"], L10n.VideoProject.keyCopyDrag),
      (["⌘", "D"], L10n.VideoProject.keyDuplicate),
      (["←", "→"], L10n.VideoProject.keyNudge),
      (["⌫"], L10n.VideoProject.keyDelete),
      (["Esc"], L10n.VideoProject.keyDeselect),
    ]
    return VStack(alignment: .leading, spacing: 10) {
      Button {
        keysExpanded.toggle()
      } label: {
        HStack {
          Text(L10n.VideoProject.keysCaption)
            .font(EditorBrand.display(15))
            .foregroundStyle(EditorBrand.ink94)
          Spacer()
          Image(systemName: keysExpanded ? "chevron.up" : "chevron.down")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(EditorBrand.quiet)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.VideoProject.keysCaption)
      .accessibilityValue(keysExpanded ? "expanded" : "collapsed")

      if keysExpanded {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
          ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            GridRow {
              EditorKbd(keys: row.0)
              Text(row.1)
                .font(EditorBrand.sans(12))
                .foregroundStyle(EditorBrand.quiet)
                .lineLimit(1)
            }
          }
        }
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .editorPanel()
  }
}
