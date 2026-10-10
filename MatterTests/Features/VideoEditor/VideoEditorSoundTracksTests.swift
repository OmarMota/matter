//
//  VideoEditorSoundTracksTests.swift
//  MatterTests
//
//  Effect tracks: the project's sounds make them by kind (no Keys track
//  without key presses), tracks can be added, renamed and deleted once empty,
//  sounds move between them (a vertical drag or Move to Track), and each
//  track's mute and solo reach the mix. Tracks and names are saved.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorSoundTracksTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorSoundTracksTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func track(_ state: VideoEditorState, _ id: String) -> String? {
    state.soundClips.first { $0.id == id }?.trackID
  }

  func testTracksComeFromTheProjectsKindsOfSound() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    XCTAssertEqual(state.soundTracks.map(\.id), ["voice", "clicks"], "Two clicks: one Clicks track, no Keys; the Voice to record onto")
    XCTAssertEqual(state.soundTracks.last?.label, L10n.VideoProject.trackClicks)

    state.updateSound(id: "s002") { $0.kind = "whoosh" }
    XCTAssertEqual(state.soundTracks.map(\.id), ["voice", "clicks", "movement"])
    XCTAssertEqual(VideoEditorSoundTrack.defaultID(forKind: "keyboard"), "keys")
    XCTAssertEqual(VideoEditorSoundTrack.defaultID(forKind: "something"), "sounds")
  }

  func testSoundsMoveBetweenTracksAndAnEmptyAddedTrackCanGo() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let added = state.addSoundTrack()
    XCTAssertEqual(state.soundTracks.map(\.id), ["voice", "clicks", added], "An added track is listed while empty")
    XCTAssertTrue(state.canDeleteTrack(added))
    XCTAssertFalse(state.canDeleteTrack("clicks"), "Built-in tracks go when their sounds do")

    // A drag one track down.
    XCTAssertTrue(state.moveSounds(ids: ["s002"], by: 0, tracks: 1))
    XCTAssertEqual(track(state, "s002"), added)
    XCTAssertFalse(state.canDeleteTrack(added), "Not while it holds a sound")
    state.undo()
    XCTAssertEqual(track(state, "s002"), "clicks")

    // Move to Track, from the menu.
    state.selectSound(id: "s001")
    state.moveSelectedSounds(toTrack: added)
    XCTAssertEqual(track(state, "s001"), added)
    // A drag past the last track holds there.
    XCTAssertTrue(state.moveSounds(ids: ["s002"], by: 0, tracks: 5))
    XCTAssertEqual(track(state, "s002"), added)
    XCTAssertEqual(state.soundTracks.map(\.id), ["voice", added], "Clicks is gone once empty")

    state.selectAllSoundEffects()
    state.moveSelectedSounds(toTrack: "clicks")
    state.renameTrack(added, to: "  Foley  ")
    XCTAssertEqual(state.soundTracks.last?.label, "Foley")
    state.deleteTrack(added)
    XCTAssertEqual(state.soundTracks.map(\.id), ["voice", "clicks"])
  }

  func testMuteAndSoloReachTheMix() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let added = state.addSoundTrack()
    XCTAssertTrue(state.moveSounds(ids: ["s002"], by: 0, tracks: 1))
    let music = try XCTUnwrap(state.musicSounds.first).id
    func volume(_ id: String) -> Float { state.soundGains[id]?.volume ?? -1 }
    XCTAssertGreaterThan(volume("s001"), 0)

    state.toggleTrackMuted("clicks")
    XCTAssertEqual(volume("s001"), 0)
    XCTAssertGreaterThan(volume("s002"), 0)
    state.toggleTrackMuted("clicks")

    state.toggleTrackSolo(added)
    XCTAssertEqual(volume("s001"), 0, "Another track is soloed")
    XCTAssertEqual(volume(music), 0, "The music too")
    XCTAssertGreaterThan(volume("s002"), 0)
    XCTAssertFalse(state.isTrackAudible("clicks"))
    XCTAssertFalse(state.soundEffectTriggers().isEmpty, "The soloed track still ducks the music")

    // Its own level scales the track only.
    state.toggleTrackSolo(added)
    let before = volume("s001")
    state.setTrackLevel(added, 0.25, coalescing: false)
    XCTAssertEqual(volume("s001"), before, accuracy: 0.0001)
    XCTAssertEqual(volume("s002"), Float(0.25 * (state.soundClips.first { $0.id == "s002" }?.volume ?? 1)), accuracy: 0.001)
  }

  func testTracksAndNamesAreSaved() throws {
    let clip = VideoEditorSoundClip(id: "x", name: "Tap", kind: "click", file: "a.wav", start: 1, duration: 0.1, track: "track-1")
    let decoded = try JSONDecoder().decode(VideoEditorSoundClip.self, from: JSONEncoder().encode(clip))
    XCTAssertEqual(decoded.trackID, "track-1")

    var mix = VideoEditorLaneMix.default
    mix.tracks = ["track-1": VideoEditorTrackMix(label: "Foley", level: 0.5, muted: true, solo: false, added: true, order: 1)]
    let mixBack = try JSONDecoder().decode(VideoEditorLaneMix.self, from: JSONEncoder().encode(mix))
    XCTAssertEqual(mixBack, mix)

    // An older recipe has no tracks: every sound on its kind's track, the lane's level.
    let old = #"{"soundsLevel":0.3,"soundsMuted":false,"musicLevel":1,"musicMuted":false}"#
    let oldMix = try JSONDecoder().decode(VideoEditorLaneMix.self, from: Data(old.utf8))
    XCTAssertNil(oldMix.tracks)
    XCTAssertEqual(oldMix.level(ofTrack: "clicks"), 0.3, accuracy: 0.0001)
    let oldClip = #"{"id":"s","file":"a.wav","kind":"key"}"#
    XCTAssertEqual(try JSONDecoder().decode(VideoEditorSoundClip.self, from: Data(oldClip.utf8)).trackID, "keys")
  }
}
