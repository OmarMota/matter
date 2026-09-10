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
    Button("Open in Finder") {
      NSWorkspace.shared.activateFileViewerSelecting([record.fileURL])
    }

    Button("Copy") {
      HistoryWindowController.shared.copyToClipboard([record])
    }

    Button("Edit") {
      HistoryWindowController.shared.openItem(record)
    }

    Button("Send to Base") {
      Task { _ = await BaseLibraryStore.shared.importCapture(fileURL: record.fileURL, captureType: record.captureType) }
    }
    .disabled(!record.fileExists)

    Divider()

    Button("Delete") {
      HistoryWindowController.shared.deleteRecords([record], asksConfirmation: false)
    }
  }
}

