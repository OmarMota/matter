//
//  PreferencesHistorySettingsView.swift
//  Matter
//
//  History settings tab for the floating panel and retention
//

import SwiftUI

struct HistorySettingsView: View {
  @ObservedObject private var manager = HistoryFloatingManager.shared
  @AppStorage(PreferencesKeys.historyRetentionDays) private var historyRetentionDays = 30
  @AppStorage(PreferencesKeys.historyMaxCount) private var historyMaxCount = 500
  @AppStorage(PreferencesKeys.historyBackgroundStyle) private var historyBackgroundStyle: HistoryBackgroundStyle = .defaultStyle
  @State private var captureStorageSizeText = L10n.PreferencesGeneral.calculating
  private let storageManager = CaptureStorageManager.shared

  var body: some View {
    Form {
      Section(L10n.PreferencesHistory.floatingPanelSection) {
        SettingRow(
          icon: "rectangle.stack.badge.person.crop",
          title: L10n.PreferencesHistory.floatingPanelTitle,
          description: L10n.PreferencesHistory.floatingPanelDescription
        ) {
          Toggle("", isOn: $manager.isEnabled)
            .labelsHidden()
        }

        SettingRow(
          icon: "arrow.up.and.down",
          title: L10n.PreferencesHistory.panelPositionTitle,
          description: L10n.PreferencesHistory.panelPositionDescription
        ) {
          Picker("", selection: $manager.position) {
            ForEach(HistoryPanelPosition.allCases, id: \.self) { position in
              Text(position.displayName).tag(position)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .fixedSize()
          .frame(width: 140, alignment: .trailing)
        }
      }

      Section(L10n.PreferencesHistory.displaySection) {
        SettingRow(
          icon: "line.3.horizontal.decrease.circle",
          title: L10n.PreferencesHistory.defaultFilterTitle,
          description: L10n.PreferencesHistory.defaultFilterDescription
        ) {
          Picker("", selection: $manager.defaultFilter) {
            Text(L10n.PreferencesHistory.defaultFilterAll).tag(Optional<CaptureHistoryType>.none)
            Text(L10n.PreferencesHistory.defaultFilterScreenshots).tag(Optional<CaptureHistoryType>.some(.screenshot))
            Text(L10n.PreferencesHistory.defaultFilterVideos).tag(Optional<CaptureHistoryType>.some(.video))
            Text(L10n.PreferencesHistory.defaultFilterGifs).tag(Optional<CaptureHistoryType>.some(.gif))
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .fixedSize()
          .frame(width: 140, alignment: .trailing)
        }

        SettingRow(
          icon: "macwindow",
          title: L10n.PreferencesHistory.backgroundStyleTitle,
          description: L10n.PreferencesHistory.backgroundStyleDescription
        ) {
          HistoryBackgroundStylePicker(selection: $historyBackgroundStyle)
            .frame(width: 190, alignment: .trailing)
        }

        SettingRow(
          icon: "arrow.up.left.and.arrow.down.right",
          title: L10n.PreferencesHistory.panelSizeTitle,
          description: L10n.PreferencesHistory.panelSizeDescription
        ) {
          MatterSlider.setting($manager.panelScale, in: HistoryFloatingLayout.scaleRange, step: 0.05, width: 220, format: MatterSlider.percent)
        }

        SettingRow(
          icon: "number",
          title: L10n.PreferencesHistory.maxItemsTitle,
          description: L10n.PreferencesHistory.maxItemsDescription
        ) {
          MatterSlider.setting(Binding(
            get: { Double(manager.maxDisplayedItems) },
            set: { manager.maxDisplayedItems = Int($0) }
          ), in: 3...20, width: 220)
        }
      }

      Section(L10n.PreferencesHistory.retentionSection) {
        SettingRow(
          icon: "clock.arrow.circlepath",
          title: L10n.PreferencesHistory.retentionDaysTitle,
          description: retentionDaysDescription
        ) {
          MatterSlider.setting(Binding(
            get: { Double(historyRetentionDays) },
            set: { historyRetentionDays = Int($0) }
          ), in: 0...90, width: 220) { $0 == 0 ? "∞" : String(Int($0)) }
        }

        SettingRow(
          icon: "archivebox",
          title: L10n.PreferencesHistory.maxCountTitle,
          description: L10n.PreferencesHistory.maxCountDescription
        ) {
          MatterSlider.setting(Binding(
            get: { Double(historyMaxCount) },
            set: { historyMaxCount = Int($0) }
          ), in: 0...1000, step: 50, width: 220) { $0 == 0 ? "∞" : String(Int($0)) }
        }
      }

      Section(L10n.PreferencesHistory.storageSection) {
        SettingRow(
          icon: "externaldrive.fill",
          title: L10n.PreferencesHistory.captureStorageTitle,
          description: captureStorageSizeText
        ) {
          Button(L10n.PreferencesHistory.openCaptureStorageButton) {
            revealCaptureStorage()
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
        }

        SettingRow(
          icon: "trash",
          title: L10n.PreferencesHistory.clearHistoryTitle,
          description: L10n.PreferencesHistory.clearHistoryDescription
        ) {
          Button(L10n.PreferencesHistory.clearHistoryButton) {
            clearHistoryWithConfirmation()
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
          .tint(.red)
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      updateCaptureStorageSize()
    }
  }

  private var retentionDaysDescription: String {
    if historyRetentionDays == 0 {
      return L10n.PreferencesHistory.keepForever
    }
    return L10n.PreferencesHistory.deleteAfterDays(historyRetentionDays)
  }

  private func clearHistoryWithConfirmation() {
    let alert = NSAlert()
    alert.messageText = L10n.PreferencesHistory.clearHistoryAlertTitle
    alert.informativeText = L10n.PreferencesHistory.clearHistoryAlertMessage
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.PreferencesHistory.clearHistoryConfirm)
    alert.addButton(withTitle: L10n.Common.cancel)

    guard alert.runModal() == .alertFirstButtonReturn else { return }
    HistoryWindowController.shared.deleteRecords(CaptureHistoryStore.shared.records, asksConfirmation: false)
    updateCaptureStorageSize()
  }

  private func updateCaptureStorageSize() {
    Task {
      let bytes = await storageManager.calculateCacheSize()
      captureStorageSizeText = CaptureStorageManager.formattedSize(bytes)
    }
  }

  private func revealCaptureStorage() {
    guard let url = storageManager.ensureCapturesDirectory() else { return }
    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
  }
}

private struct HistoryBackgroundStylePicker: View {
  @Binding var selection: HistoryBackgroundStyle

  var body: some View {
    HStack(spacing: 14) {
      ForEach(HistoryBackgroundStyle.allCases) { style in
        Button(action: { selection = style }) {
          VStack(spacing: 6) {
            HistoryBackgroundStyleThumbnail(style: style, isSelected: selection == style)

            Text(style.displayName)
              .font(.system(size: 10))
              .foregroundColor(selection == style ? .accentColor : .primary)
          }
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.vertical, 4)
  }
}

private struct HistoryBackgroundStyleThumbnail: View {
  @Environment(\.colorScheme) private var colorScheme

  let style: HistoryBackgroundStyle
  let isSelected: Bool

  var body: some View {
    HistoryBackdropView(
      style: style,
      cornerRadius: Radius.tile,
      compact: true,
      isFloatingPanel: style == .hud
    )
      .frame(width: 72, height: 52)
      .clipShape(Radius.rect(Radius.tile))
      .overlay(
        Radius.rect(Radius.tile)
          .stroke(isSelected ? Color.accentColor : borderColor, lineWidth: isSelected ? 2 : 1)
      )
      .shadow(color: .black.opacity(0.15), radius: 2, x: 0, y: 1)
  }

  private var borderColor: Color {
    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
  }
}

#Preview {
  HistorySettingsView()
    .frame(width: 600, height: 450)
}
