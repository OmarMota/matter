//
//  VideoEditorProjectSoundsTests.swift
//  MatterTests
//
//  Video projects: project.json decodes (and refuses what it should), a bundle
//  imports into the store once, old edit recipes still load after the schema
//  gained sounds, sounds follow their frame through trims, spaces and speed,
//  presets render through SoundDSP, and every export path lays the sounds into
//  the file at their time and volume.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorProjectSoundsTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorProjectSoundsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - project.json

  func testManifestDecodesSoundsAndMusic() throws {
    let manifest = try VideoProjectManifest.decode(Data(Self.sampleManifest.utf8))
    XCTAssertEqual(manifest.title, "Sentence filter")
    XCTAssertEqual(manifest.origin, "Taccuino · sentence-filter")
    XCTAssertEqual(manifest.video, "video.mp4")
    XCTAssertEqual(manifest.sounds?.count, 2)

    let clips = manifest.soundClips(durations: ["sounds/s001-click.wav": 0.05, "music.wav": 3.5])
    XCTAssertEqual(clips.count, 3)
    let click = try XCTUnwrap(clips.first { $0.id == "s001" })
    XCTAssertEqual(click.kind, "click")
    XCTAssertEqual(click.anchor, .source)
    XCTAssertEqual(click.start, 1.234, accuracy: 0.0001)
    XCTAssertEqual(click.duration, 0.05, accuracy: 0.0001)
    XCTAssertNil(click.effect)
    let music = try XCTUnwrap(clips.first(where: \.isMusic))
    XCTAssertEqual(music.anchor, .output)
    XCTAssertEqual(music.volume, 0.3, accuracy: 0.0001)
    XCTAssertEqual(music.fadeIn, 1.2, accuracy: 0.0001)
    XCTAssertEqual(music.fadeOut, 2.5, accuracy: 0.0001)
  }

  func testManifestNullMusicAndMissingOptionals() throws {
    let json = #"{"kind":"matter.video-project","version":1,"video":"v.mp4","sounds":[{"id":"a","file":"a.wav","start":0}],"music":null}"#
    let manifest = try VideoProjectManifest.decode(Data(json.utf8))
    XCTAssertNil(manifest.music)
    let clip = try XCTUnwrap(manifest.soundClips(durations: [:]).first)
    XCTAssertEqual(clip.volume, 1)
    XCTAssertEqual(clip.kind, "sound")
  }

  func testManifestRejectsOtherKindsNewerVersionsAndEscapingPaths() throws {
    XCTAssertThrowsError(try VideoProjectManifest.decode(Data(#"{"kind":"something-else","video":"v.mp4"}"#.utf8)))
    XCTAssertThrowsError(try VideoProjectManifest.decode(
      Data(#"{"kind":"matter.video-project","version":99,"video":"v.mp4"}"#.utf8)
    ))

    let bundle = directory.appendingPathComponent("escape.matter", isDirectory: true)
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    let manifest = try VideoProjectManifest.decode(
      Data(#"{"kind":"matter.video-project","video":"../outside.mp4"}"#.utf8)
    )
    XCTAssertThrowsError(try manifest.validateFiles(in: bundle)) { error in
      XCTAssertEqual(error as? VideoProjectManifest.ManifestError, .unsafePath("../outside.mp4"))
    }
  }

  func testDeepLinkOpensAProjectBundle() throws {
    let url = try XCTUnwrap(URL(string: "matter://open/video-editor?project=%2FUsers%2Fme%2FDemos%2Fsentence-filter.matter"))
    XCTAssertEqual(
      MatterDeepLinkAction(url: url),
      .openVideoProject(URL(fileURLWithPath: "/Users/me/Demos/sentence-filter.matter"))
    )
    XCTAssertEqual(MatterDeepLinkAction(url: try XCTUnwrap(URL(string: "matter://open/video-editor"))), .openVideoEditor)
  }

  // MARK: - Schema

  func testEditRecipeWithoutSoundsStillDecodes() throws {
    let source = directory.appendingPathComponent("source.mov")
    var data = VideoEditorSessionData(sourceSnapshotURL: source, clips: [
      TimelineClip(source: .primary, sourceDuration: 4, timelineStart: 0),
    ])
    data.soundClips = [VideoEditorSoundClip(id: "s1", name: "Click", kind: "click", file: "a.wav", start: 1, duration: 0.1)]
    let encoded = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: data))

    // A schema-1 recipe: no "soundClips" key at all.
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    XCTAssertNotNil(object["soundClips"])
    object.removeValue(forKey: "soundClips")
    let legacy = try JSONSerialization.data(withJSONObject: object)
    let decoded = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: legacy)
    XCTAssertNil(decoded.soundClips)
    let restored = decoded.sessionData(sourceSnapshotURL: source, recordingMetadata: nil)
    XCTAssertEqual(restored.soundClips, [])
    XCTAssertEqual(restored.clips.count, 1)

    // The current schema round-trips its sounds.
    let roundTrip = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: encoded)
    XCTAssertEqual(roundTrip.sessionData(sourceSnapshotURL: source, recordingMetadata: nil).soundClips, data.soundClips)

    XCTAssertTrue(PersistedVideoEditorSession.canRead(schemaVersion: 1))
    XCTAssertTrue(PersistedVideoEditorSession.canRead(schemaVersion: PersistedVideoEditorSession.currentSchemaVersion))
    XCTAssertFalse(PersistedVideoEditorSession.canRead(schemaVersion: PersistedVideoEditorSession.currentSchemaVersion + 1))
  }

  func testSessionStoreLoadsSchemaOneManifest() async throws {
    let store = VideoEditorSessionStore(rootDirectory: directory.appendingPathComponent("Sessions", isDirectory: true))
    let video = try await VideoEditorTestVideo.make(in: directory, named: "capture.mov")
    let data = VideoEditorSessionData(sourceSnapshotURL: video, clips: [
      TimelineClip(source: .primary, sourceDuration: 4, sourceStart: 1, timelineStart: 0),
    ])
    XCTAssertTrue(store.persist(data, for: video))

    // Rewrite the manifest as schema 1 wrote it: version 1, no sounds.
    let sessionDirectory = directory.appendingPathComponent("Sessions", isDirectory: true)
      .appendingPathComponent(VideoEditorSessionStore.pathHash(for: VideoEditorSessionStore.normalizedPath(for: video)))
    let manifestURL = sessionDirectory.appendingPathComponent("manifest.json")
    var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    XCTAssertEqual(manifest["schemaVersion"] as? Int, 2)
    manifest["schemaVersion"] = 1
    var editState = try XCTUnwrap(manifest["editState"] as? [String: Any])
    editState.removeValue(forKey: "soundClips")
    manifest["editState"] = editState
    try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)

    let loaded = try XCTUnwrap(store.load(for: video))
    XCTAssertEqual(loaded.clips.first?.sourceStart ?? 0, 1, accuracy: 0.001)
    XCTAssertEqual(loaded.soundClips, [])
  }

  // MARK: - Import

  func testImportCopiesTheBundleOnceAndRecordsItsSounds() async throws {
    let bundle = try await Self.makeBundle(in: directory)
    let store = VideoEditorProjectStore(rootDirectory: directory.appendingPathComponent("Projects", isDirectory: true))

    let project = try await store.importBundle(at: bundle)
    XCTAssertEqual(project.record.title, "Test demo")
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.videoURL.path))
    XCTAssertTrue(project.directoryURL.path.hasPrefix(store.rootDirectory.path))
    XCTAssertEqual(project.record.importedSounds.count, 3)
    let click = try XCTUnwrap(project.record.importedSounds.first { $0.id == "s001" })
    XCTAssertEqual(click.duration, 0.08, accuracy: 0.005)
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.fileURL(for: click).path))
    XCTAssertEqual(project.record.duration, 4, accuracy: 0.01)

    // The recorder's folder can go: the project keeps its own copy.
    try FileManager.default.removeItem(at: bundle.appendingPathComponent("sounds"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.fileURL(for: click).path))

    // Same bundle path + createdAt is the same recording.
    let manifest = try VideoProjectManifest.decode(Data(contentsOf: bundle.appendingPathComponent("project.json")))
    XCTAssertEqual(store.existingProject(forBundleAt: bundle, manifest: manifest)?.id, project.id)
    var rerecorded = manifest
    rerecorded.createdAt = "2026-10-10T09:00:00Z"
    XCTAssertNil(store.existingProject(forBundleAt: bundle, manifest: rerecorded))

    // Saving an edit lands in matter.json and wins over the imported sounds.
    var sounds = project.record.importedSounds
    sounds[0].volume = 0.5
    let data = VideoEditorSessionData(
      sourceSnapshotURL: project.videoURL,
      clips: [TimelineClip(source: .primary, sourceDuration: 4, timelineStart: 0)],
      soundClips: sounds
    )
    XCTAssertTrue(store.saveEditState(PersistedVideoEditorEditState(sessionData: data), for: project.id))
    let reread = try XCTUnwrap(VideoEditorProjectStore.readRecord(in: project.directoryURL))
    XCTAssertEqual(reread.currentSounds.first?.volume ?? 0, 0.5, accuracy: 0.0001)
    XCTAssertEqual(VideoEditorProjectStore.readProjects(in: store.rootDirectory).map(\.id), [project.id])
  }

  // MARK: - Timing

  func testEffectSoundsFollowTheirFrameAndMusicKeepsOutputTime() async throws {
    let (state, _) = try await Self.makeProjectState(in: directory)
    let click = try XCTUnwrap(state.soundClips.first { $0.id == "s002" }) // source 3.0
    let early = try XCTUnwrap(state.soundClips.first { $0.id == "s001" }) // source 0.5
    let music = try XCTUnwrap(state.soundClips.first(where: \.isMusic))

    XCTAssertEqual(try XCTUnwrap(state.soundSequenceStart(for: click)), 3, accuracy: 0.001)

    // Trim the first second and close the space: the picture moves left by 1 s,
    // so does the click; the sound at 0.5 s lost its frame.
    state.updateClip(id: state.clips[0].id, sourceStart: 1)
    state.removeAllGaps()
    XCTAssertEqual(try XCTUnwrap(state.soundSequenceStart(for: click)), 2, accuracy: 0.001)
    XCTAssertNil(state.soundSequenceStart(for: early))
    XCTAssertFalse(state.soundPlacements().contains { $0.clipID == early.id })
    XCTAssertEqual(try XCTUnwrap(state.soundOutputStart(for: music)), 0, accuracy: 0.001)

    // 2x over the first second of the timeline: the click plays half a second sooner.
    _ = state.addSpeed(range: 0 ... 1, rate: 2)
    XCTAssertEqual(try XCTUnwrap(state.soundOutputStart(for: click)), 1.5, accuracy: 0.01)

    // Moving onto the recording works; undo puts it back.
    XCTAssertTrue(state.moveSound(id: click.id, toSequenceStart: 1))
    XCTAssertEqual(state.soundClips.first { $0.id == click.id }?.start ?? 0, 2, accuracy: 0.001)
    state.undo()
    XCTAssertEqual(state.soundClips.first { $0.id == click.id }?.start ?? 0, 3, accuracy: 0.001)
  }

  func testSliderDragsCoalesceIntoOneUndoAndApplyToAllCopiesSettings() async throws {
    let (state, _) = try await Self.makeProjectState(in: directory)
    for value in stride(from: 0.9, through: 0.4, by: -0.1) {
      state.setSoundVolume(id: "s001", value)
    }
    XCTAssertEqual(state.soundClips.first { $0.id == "s001" }?.volume ?? 0, 0.4, accuracy: 0.0001)
    state.undo()
    XCTAssertEqual(state.soundClips.first { $0.id == "s001" }?.volume ?? 0, 1, accuracy: 0.0001)

    state.setSoundVariant(id: "s001", SoundDSP.Variant.marimba.rawValue)
    state.setSoundVolume(id: "s001", 0.7)
    XCTAssertEqual(state.soundsOfSameKind(as: "s001"), 1)
    state.applySoundToAllOfKind(id: "s001")
    let other = try XCTUnwrap(state.soundClips.first { $0.id == "s002" })
    XCTAssertEqual(other.effect?.variant, "marimba")
    XCTAssertEqual(other.volume, 0.7, accuracy: 0.0001)
    XCTAssertTrue(state.hasUnsavedChanges)
  }

  // MARK: - Rendering

  func testPresetRendersThroughSoundDSPAndOriginalNeedsNoRender() throws {
    let source = directory.appendingPathComponent("click.wav")
    try SoundDSP.wavData(Self.click()).write(to: source)
    var clip = VideoEditorSoundClip(id: "c", name: "Click", kind: "click", file: "click.wav", start: 0, duration: 0.08)
    XCTAssertNil(VideoEditorSoundRenderer.cacheKey(for: clip, sourceURL: source))

    clip.effect = VideoEditorSoundEffect(variant: SoundDSP.Variant.chime.rawValue, mix: .studioDefault)
    let key = try XCTUnwrap(VideoEditorSoundRenderer.cacheKey(for: clip, sourceURL: source))
    let output = directory.appendingPathComponent("\(key).wav")
    let duration = try VideoEditorSoundRenderer.renderIfNeeded(clip, sourceURL: source, outputURL: output)
    XCTAssertGreaterThan(duration, 0.2, "A chime rings longer than the click it was made from")
    let rendered = try VideoEditorSoundRenderer.decodeMono(output)
    let peak = rendered.map(abs).max() ?? 0
    XCTAssertEqual(Double(peak), Double(Self.click().map(abs).max() ?? 0), accuracy: 0.05, "Peaks where the original did")

    // Original through a mix is a render too; a boost above 1 as well.
    var pitched = clip
    pitched.effect = VideoEditorSoundEffect(variant: "original", mix: VideoEditorSoundMix(
      pitch: 5, length: 100, brightness: 100, body: 0, space: 0, punch: 0, timbre: 25
    ))
    XCTAssertNotEqual(VideoEditorSoundRenderer.cacheKey(for: pitched, sourceURL: source), key)
    var boosted = VideoEditorSoundClip(id: "b", name: "B", kind: "click", file: "click.wav", start: 0, duration: 0.08, volume: 1.5)
    XCTAssertNotNil(VideoEditorSoundRenderer.cacheKey(for: boosted, sourceURL: source))
    boosted.volume = 1
    XCTAssertNil(VideoEditorSoundRenderer.cacheKey(for: boosted, sourceURL: source))
  }

  // MARK: - Composition

  func testComposerSharesTracksBetweenSoundsThatDoNotOverlap() async throws {
    let url = directory.appendingPathComponent("tone.wav")
    try SoundDSP.wavData(Self.tone(seconds: 0.5)).write(to: url)
    let composition = AVMutableComposition()
    let layout = try await VideoEditorSoundComposer.addSoundTracks(
      [
        VideoEditorSoundPlacement(clipID: "a", url: url, outputStart: 0.2),
        VideoEditorSoundPlacement(clipID: "b", url: url, outputStart: 0.4), // overlaps a
        VideoEditorSoundPlacement(clipID: "c", url: url, outputStart: 1.0), // after a
        VideoEditorSoundPlacement(clipID: "late", url: url, outputStart: 5), // past the end
      ],
      to: composition,
      outputDuration: 3
    )
    XCTAssertEqual(layout.lanes.count, 2)
    XCTAssertEqual(layout.lanes[0].segments.map(\.clipID), ["a", "c"])
    XCTAssertEqual(layout.lanes[1].segments.map(\.clipID), ["b"])
    XCTAssertEqual(composition.tracks(withMediaType: .audio).count, 2)
    XCTAssertLessThanOrEqual(CMTimeGetSeconds(composition.duration), 3.0001)

    let parameters = VideoEditorSoundComposer.mixParameters(
      for: layout,
      gains: ["a": .init(volume: 0.5, fadeIn: 0, fadeOut: 0)]
    )
    XCTAssertEqual(Set(parameters.map(\.trackID)), layout.trackIDs)
    var start: Float = 0
    var end: Float = 0
    var range = CMTimeRange()
    XCTAssertTrue(parameters[0].getVolumeRamp(
      for: CMTime(seconds: 0.3, preferredTimescale: 600),
      startVolume: &start, endVolume: &end, timeRange: &range
    ))
    XCTAssertEqual(start, 0.5, accuracy: 0.0001)
  }

  func testEveryExportPathMixesTheSoundsAtTheirTimeAndVolume() async throws {
    let (state, project) = try await Self.makeProjectState(in: directory, includeMusic: false)
    state.updateSound(id: "s001") { $0.isMuted = true } // 0.5 s: silent
    let outputs: [(ExportFormat?, String)] = [(nil, "mov"), (.audioM4A, "m4a")]
    for (format, fileExtension) in outputs {
      if let format {
        var settings = state.exportSettings
        settings.format = format
        state.updateExportSettings(settings)
      }
      let output = directory.appendingPathComponent("export-\(UUID().uuidString).\(fileExtension)")
      try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

      let asset = AVURLAsset(url: output)
      let audioTracks = try await asset.loadTracks(withMediaType: .audio)
      XCTAssertFalse(audioTracks.isEmpty, "The silent recording now has its sounds (\(fileExtension))")
      let samples = try await Self.readMono(asset)
      let rate = 8_000.0
      func peak(_ from: Double, _ to: Double) -> Float {
        let range = Int(from * rate) ..< min(samples.count, Int(to * rate))
        return range.isEmpty ? 0 : samples[range].map(abs).max() ?? 0
      }
      // The Sounds lane starts 10 dB down: 0.7 × 0.316 ≈ 0.22 peak.
      XCTAssertGreaterThan(peak(2.95, 3.2), 0.1, "The click at 3 s is in the file (\(fileExtension))")
      XCTAssertLessThan(peak(0.45, 0.7), 0.01, "The muted sound is silent (\(fileExtension))")
      XCTAssertLessThan(peak(1.5, 2.5), 0.01, "Nothing between the sounds (\(fileExtension))")
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.videoURL.path), "The project video is never replaced")
  }

  /// A bundle as a recorder writes it (ffmpeg: 1080p60 H.264 mp4, mono and
  /// stereo 16-bit wavs, an mp3 bed). Runs when MATTER_TEST_PROJECT_BUNDLE
  /// names one (xcodebuild: TEST_RUNNER_MATTER_TEST_PROJECT_BUNDLE=<path>).
  func testRecorderBundleImportsEditsAndExports() async throws {
    guard let path = ProcessInfo.processInfo.environment["MATTER_TEST_PROJECT_BUNDLE"] else {
      throw XCTSkip("Set MATTER_TEST_PROJECT_BUNDLE to a .matter bundle")
    }
    let store = VideoEditorProjectStore(rootDirectory: directory.appendingPathComponent("Projects", isDirectory: true))
    let project = try await store.importBundle(at: URL(fileURLWithPath: path))
    let state = VideoEditorState(url: project.videoURL, project: project)
    await state.loadMetadata()
    let hasMusic = !state.musicSounds.isEmpty

    let first = try XCTUnwrap(state.effectSounds.first)
    state.setSoundVariant(id: first.id, SoundDSP.Variant.chime.rawValue)
    state.setSoundVolume(id: first.id, 1.5)
    await state.awaitSoundRenders()
    XCTAssertNotNil(state.renderedSounds[first.id])

    let output = directory.appendingPathComponent("export.mp4")
    var settings = state.exportSettings
    settings.format = .mp4H264
    state.updateExportSettings(settings)
    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }
    let asset = AVURLAsset(url: output)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    let exportedDuration = try await asset.load(.duration)
    XCTAssertEqual(audioTracks.count, 1, "Mixed down to one track")
    XCTAssertEqual(CMTimeGetSeconds(exportedDuration), project.record.duration, accuracy: 0.1)
    let samples = try await Self.readMono(asset)
    func peak(_ from: Double, _ to: Double) -> Float {
      samples[Int(from * 8_000) ..< min(samples.count, Int(to * 8_000))].map(abs).max() ?? 0
    }
    let start = try XCTUnwrap(state.soundOutputStart(for: first))
    XCTAssertGreaterThan(peak(start, start + 0.3), peak(start - 0.3, start - 0.05) + 0.1, "The chime lands at its time")
    if hasMusic {
      XCTAssertGreaterThan(peak(0.05, 0.3), 0.001, "The music bed fades in from the start")
    }
  }

  // MARK: - Helpers

  private static let sampleManifest = """
  {
    "kind": "matter.video-project", "version": 1,
    "title": "Sentence filter", "origin": "Taccuino · sentence-filter",
    "createdAt": "2026-10-09T11:40:00Z",
    "video": "video.mp4",
    "duration": 33.9,
    "sounds": [
      { "id": "s001", "name": "Click", "kind": "click", "file": "sounds/s001-click.wav", "start": 1.234, "volume": 1.0 },
      { "id": "s002", "name": "Key", "kind": "key", "file": "sounds/s002-key.wav", "start": 2.5 }
    ],
    "music": { "file": "music.wav", "start": 0, "volume": 0.3, "fadeIn": 1.2, "fadeOut": 2.5 }
  }
  """

  static func makeBundle(in directory: URL, includeMusic: Bool = true, musicSeconds: Double = 2) async throws -> URL {
    let bundle = directory.appendingPathComponent("demo-\(UUID().uuidString).matter", isDirectory: true)
    let sounds = bundle.appendingPathComponent("sounds", isDirectory: true)
    try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
    _ = try await VideoEditorTestVideo.make(in: bundle, named: "video.mov")
    try SoundDSP.wavData(Self.click()).write(to: sounds.appendingPathComponent("s001-click.wav"))
    try SoundDSP.wavData(Self.click()).write(to: sounds.appendingPathComponent("s002-click.wav"))
    var music = "null"
    if includeMusic {
      try SoundDSP.wavData(Self.tone(seconds: musicSeconds)).write(to: bundle.appendingPathComponent("music.wav"))
      music = #"{ "file": "music.wav", "start": 0, "volume": 0.3, "fadeIn": 0.5, "fadeOut": 0.5 }"#
    }
    let json = """
    {
      "kind": "matter.video-project", "version": 1,
      "title": "Test demo", "origin": "Tests", "createdAt": "2026-10-09T11:40:00Z",
      "video": "video.mov", "duration": 4,
      "sounds": [
        { "id": "s001", "name": "Click", "kind": "click", "file": "sounds/s001-click.wav", "start": 0.5 },
        { "id": "s002", "name": "Click", "kind": "click", "file": "sounds/s002-click.wav", "start": 3.0 }
      ],
      "music": \(music)
    }
    """
    try Data(json.utf8).write(to: bundle.appendingPathComponent("project.json"))
    return bundle
  }

  static func makeProjectState(
    in directory: URL,
    includeMusic: Bool = true,
    musicSeconds: Double = 2
  ) async throws -> (VideoEditorState, VideoEditorProject) {
    let store = VideoEditorProjectStore(rootDirectory: directory.appendingPathComponent("Projects", isDirectory: true))
    let project = try await store.importBundle(at: makeBundle(in: directory, includeMusic: includeMusic, musicSeconds: musicSeconds))
    let state = VideoEditorState(url: project.videoURL, project: project)
    await state.loadMetadata()
    XCTAssertEqual(state.soundClips.count, includeMusic ? 3 : 2)
    return (state, project)
  }

  /// 80 ms of decaying noise-like click at -3 dBFS.
  static func click() -> [Float] {
    (0 ..< 3840).map { index in
      let t = Float(index) / 48_000
      return 0.7 * sin(2 * .pi * 2_000 * t) * exp(-t / 0.015)
    }
  }

  static func tone(seconds: Double) -> [Float] {
    (0 ..< Int(seconds * 48_000)).map { 0.4 * sin(2 * .pi * 440 * Float($0) / 48_000) }
  }

  static func readMono(_ asset: AVAsset, rate: Double = 8_000) async throws -> [Float] {
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
      AVNumberOfChannelsKey: 1,
      AVSampleRateKey: rate,
    ])
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    var samples: [Float] = []
    while let buffer = output.copyNextSampleBuffer() {
      guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
      var length = 0
      var pointer: UnsafeMutablePointer<CChar>?
      _ = CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
      guard let pointer else { continue }
      pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
        samples.append(contentsOf: UnsafeBufferPointer(start: floats, count: length / 4))
      }
    }
    return samples
  }
}
