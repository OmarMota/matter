//
//  PreferencesSoundSettingsView.swift
//  Matter
//
//  Sound preferences tab: one volume for all of Matter's sounds, the
//  "Play sounds" switch, and the way into Sound Studio for single sounds
//

import SwiftUI

struct SoundSettingsView: View {
  @AppStorage(PreferencesKeys.playSounds) private var playSounds = true
  @AppStorage(PreferencesKeys.soundVolume) private var volume = MatterSound.defaultVolume

  /// Plays a sample once the slider settles, so dragging stays quiet.
  @State private var previewTask: Task<Void, Never>?

  var body: some View {
    Form {
      Section(L10n.PreferencesSound.volumeSection) {
        HStack(spacing: 10) {
          MatterSlider(
            label: L10n.PreferencesSound.volumeTitle,
            value: $volume,
            range: 0...1,
            step: 0.05,
            format: { $0 == 0 ? L10n.PreferencesSound.muted : "\(Int(($0 * 100).rounded()))%" },
            height: 34,
            ink: .primary
          )

          Button {
            MatterSound.capture.preview()
          } label: {
            Image(systemName: "play.fill")
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
          .disabled(volume == 0)
          .help(L10n.PreferencesSound.playSample)
          .accessibilityLabel(L10n.PreferencesSound.playSample)
        }
        .padding(.vertical, 4)
        .onChange(of: volume) { _ in
          previewSoon()
        }

        Text(L10n.PreferencesSound.volumeDescription)
          .font(.caption)
          .foregroundColor(.secondary)
      }

      Section(L10n.PreferencesSound.soundsSection) {
        SettingRow(icon: "speaker.wave.2", title: L10n.PreferencesGeneral.playSoundsTitle, description: L10n.PreferencesGeneral.playSoundsDescription) {
          Toggle("", isOn: $playSounds)
            .labelsHidden()
        }

        SettingRow(icon: "waveform", title: L10n.PreferencesSound.studioTitle, description: L10n.PreferencesSound.studioDescription) {
          Button(L10n.PreferencesSound.openStudioButton) {
            SoundStudioWindowController.shared.show()
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
        }
      }
    }
    .formStyle(.grouped)
    .onDisappear { previewTask?.cancel() }
  }

  private func previewSoon() {
    previewTask?.cancel()
    previewTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 350_000_000)
      guard !Task.isCancelled else { return }
      MatterSound.capture.preview()
    }
  }
}

// MARK: - Strings

extension L10n {
  enum PreferencesSound {
    static let tab = string(
      "preferences.tab.sound",
      defaultValue: "Sound",
      comment: "Preferences tab title"
    )
    static let volumeSection = string(
      "preferences-general.sound-volume-section",
      defaultValue: "Volume",
      comment: "Sound preferences section title"
    )
    static let volumeTitle = string(
      "preferences-general.sound-volume-title",
      defaultValue: "Volume",
      comment: "Sound preferences slider label"
    )
    static let volumeDescription = string(
      "preferences-general.sound-volume-description",
      defaultValue: "How loud Matter's sounds play, separate from the Mac's volume. Drop it to 0 to keep them silent.",
      comment: "Sound preferences volume explanation"
    )
    static let muted = string(
      "preferences-general.sound-volume-muted",
      defaultValue: "Off",
      comment: "Sound preferences slider value when the volume is 0"
    )
    static let playSample = string(
      "preferences-general.sound-play-sample",
      defaultValue: "Play a sample",
      comment: "Sound preferences button that plays a sound at the chosen volume"
    )
    static let soundsSection = string(
      "preferences-general.sound-sounds-section",
      defaultValue: "Sounds",
      comment: "Sound preferences section title"
    )
    static let studioTitle = string(
      "preferences-general.sound-studio-title",
      defaultValue: "Each sound",
      comment: "Sound preferences setting title"
    )
    static let studioDescription = string(
      "preferences-general.sound-studio-description",
      defaultValue: "Turn single sounds off, or record your own, in Sound Studio",
      comment: "Sound preferences setting description"
    )
    static let openStudioButton = string(
      "preferences-general.sound-open-studio",
      defaultValue: "Open Sound Studio",
      comment: "Sound preferences button"
    )
  }
}

#Preview {
  SoundSettingsView()
    .frame(width: 600, height: 500)
}
