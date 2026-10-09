//
//  VideoEditorProjectsListView.swift
//  Matter
//
//  "Projects" under the video editor's drop card: every imported video project,
//  newest edit first, with its frame, title, origin, date, length and sounds.
//  Click one to reopen it exactly as it was left. This is where a recorded demo
//  is found again after its window was closed.
//

import AppKit
import SwiftUI

struct VideoEditorProjectsListView: View {
  @ObservedObject var store: VideoEditorProjectStore = .shared
  @State private var projectToDelete: VideoEditorProject?

  private static let rowHeight: CGFloat = 52
  private static let visibleRows: CGFloat = 4.5

  var body: some View {
    VStack(alignment: .leading, spacing: Spacing.xs) {
      HStack {
        Text(L10n.VideoProject.projectsTitle.uppercased())
          .font(.system(size: 10.5, weight: .medium, design: .monospaced))
          .tracking(0.8)
          .foregroundColor(.secondary)
        Spacer()
        Button {
          VideoEditorProjectOpener.presentImportPanel()
        } label: {
          Label(L10n.VideoProject.importProject, systemImage: "square.and.arrow.down")
            .font(.system(size: 11.5, weight: .medium))
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
        .help(L10n.VideoProject.importMessage)
      }

      if store.projects.isEmpty {
        Text(L10n.VideoProject.noProjects)
          .font(.system(size: 12))
          .foregroundColor(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, Spacing.sm)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(store.projects) { project in
              VideoEditorProjectRow(project: project)
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
                .onTapGesture {
                  VideoEditorManager.shared.openProject(project)
                }
                .contextMenu {
                  Button(L10n.VideoProject.openProject) {
                    VideoEditorManager.shared.openProject(project)
                  }
                  Button(L10n.VideoProject.showInFinder) {
                    store.revealInFinder(project)
                  }
                  Divider()
                  Button(L10n.VideoProject.deleteProject, role: .destructive) {
                    projectToDelete = project
                  }
                }
              Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
            }
          }
        }
        .frame(maxHeight: Self.rowHeight * min(Self.visibleRows, CGFloat(store.projects.count)) + 4)
      }
    }
    .onAppear { store.reload() }
    .alert(
      L10n.VideoProject.deleteProjectTitle(projectToDelete?.record.title ?? ""),
      isPresented: Binding(get: { projectToDelete != nil }, set: { if !$0 { projectToDelete = nil } })
    ) {
      Button(L10n.VideoProject.moveToTrash, role: .destructive) {
        if let projectToDelete { store.delete(projectToDelete) }
        projectToDelete = nil
      }
      Button(L10n.Common.cancel, role: .cancel) { projectToDelete = nil }
    } message: {
      Text(L10n.VideoProject.deleteProjectMessage)
    }
  }
}

private struct VideoEditorProjectRow: View {
  let project: VideoEditorProject
  @State private var thumbnail: NSImage?
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: Spacing.sm) {
      ZStack {
        Rectangle().fill(Color.primary.opacity(0.06))
        if let thumbnail {
          Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
        } else {
          Image(systemName: "film").foregroundColor(.secondary)
        }
      }
      .frame(width: 64, height: 36)
      .clipped()

      VStack(alignment: .leading, spacing: 2) {
        Text(project.record.title)
          .font(.system(size: 13, weight: .semibold))
          .lineLimit(1)
        Text(detail)
          .font(.system(size: 10.5, design: .monospaced))
          .foregroundColor(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: Spacing.sm)
      Image(systemName: "chevron.right")
        .font(.system(size: 10, weight: .semibold))
        .foregroundColor(.secondary.opacity(isHovered ? 1 : 0.4))
    }
    .padding(.horizontal, Spacing.sm)
    .background(Color.primary.opacity(isHovered ? 0.05 : 0))
    .onHover { isHovered = $0 }
    .help(project.record.sourceBundlePath)
    .task(id: project.record.updatedAt) {
      thumbnail = NSImage(contentsOf: project.thumbnailURL)
    }
  }

  private var detail: String {
    var parts: [String] = []
    if let origin = project.record.origin, !origin.isEmpty { parts.append(origin) }
    parts.append(project.record.displayDate.formatted(date: .abbreviated, time: .shortened))
    parts.append(EditorBrand.clock(project.record.duration))
    let sounds = project.record.currentSounds.filter { !$0.isMusic }.count
    parts.append(L10n.VideoProject.soundCount(sounds))
    return parts.joined(separator: " · ")
  }
}
