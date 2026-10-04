//
//  HistoryContextMenu.swift
//  Matter
//
//  Context menu for history items
//

import SwiftUI

struct HistoryContextMenu: View {
  let record: CaptureHistoryRecord

  var body: some View {
    Button(L10n.Common.openInFinder) {
      NSWorkspace.shared.activateFileViewerSelecting([record.fileURL])
    }

    Button(L10n.Common.copy) {
      HistoryWindowController.shared.copyToClipboard([record])
    }

    Button(L10n.Common.edit) {
      HistoryWindowController.shared.openItem(record)
    }

    Button("Send to Base") {
      Task { _ = await BaseLibraryStore.shared.importCapture(fileURL: record.fileURL, captureType: record.captureType) }
    }
    .disabled(!record.fileExists)

    Divider()

    Button(L10n.Common.delete) {
      HistoryWindowController.shared.deleteRecords([record], asksConfirmation: false)
    }
  }
}

