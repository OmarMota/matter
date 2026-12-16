//
//  VideoProducerReview.swift
//  Matter
//
//  A video from the editor, sent to Video Producer to be commented on: a review
//  project (projects/<id> with "review": true in project.json) whose page plays
//  the video and keeps the comments in comments.json, like every other project.
//  Sending the same source again adds a version to the same project, so the
//  comments stay together; each comment says which version it was written on.
//

import Foundation

@MainActor
enum VideoProducerReview {
  /// Moves `video` (an exported file) into the review project of `sourceURL`,
  /// creating the project the first time, and returns the project's id.
  static func add(video: URL, title: String, sourceURL: URL, size: CGSize) throws -> String {
    guard let root = VideoProducerLocation.projectsURL else { throw CocoaError(.fileNoSuchFile) }
    let fileManager = FileManager.default
    let folder = existingProject(for: sourceURL, in: root) ?? newFolder(title: title, in: root)
    let reviewFolder = folder.appendingPathComponent("review", isDirectory: true)
    try fileManager.createDirectory(at: reviewFolder, withIntermediateDirectories: true)

    let projectURL = folder.appendingPathComponent("project.json")
    var project = (try? Data(contentsOf: projectURL))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    var versions = project["versions"] as? [[String: Any]] ?? []
    let number = versions.count + 1
    let file = "review/v\(number).\(video.pathExtension.isEmpty ? "mp4" : video.pathExtension.lowercased())"
    let target = folder.appendingPathComponent(file)
    if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
    try fileManager.moveItem(at: video, to: target)

    versions.append(["file": file, "label": "v\(number)", "at": ISO8601DateFormatter().string(from: Date())])
    project["title"] = project["title"] ?? title
    project["width"] = Int(size.width.rounded())
    project["height"] = Int(size.height.rounded())
    project["fps"] = project["fps"] ?? 30
    project["review"] = true
    project["source"] = sourceURL.path
    project["versions"] = versions
    let data = try JSONSerialization.data(withJSONObject: project, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: projectURL, options: .atomic)
    return folder.lastPathComponent
  }

  /// The review project already made for this source, if any.
  private static func existingProject(for sourceURL: URL, in root: URL) -> URL? {
    let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    return items.first { folder in
      guard let data = try? Data(contentsOf: folder.appendingPathComponent("project.json")),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return false }
      return json["review"] as? Bool == true && json["source"] as? String == sourceURL.path
    }
  }

  private static func newFolder(title: String, in root: URL) -> URL {
    let base = "review-" + CameraStudioProjectStore.slugify(title)
    var slug = base
    var n = 2
    while FileManager.default.fileExists(atPath: root.appendingPathComponent(slug).path) {
      slug = "\(base)-\(n)"
      n += 1
    }
    return root.appendingPathComponent(slug, isDirectory: true)
  }
}
