//
//  MatterSetupUpgradeTests.swift
//  MatterTests
//
//  Packages and updates in setup: what a previous version left on disk is
//  found and measured, unticking a package deletes that package and nothing
//  else, dragging the app onto Applications replaces the app and leaves every
//  file the user made exactly as it was, and each launch gets the right setup.
//

import XCTest
@testable import Matter

@MainActor
final class MatterSetupUpgradeTests: XCTestCase {
  private var home: URL!
  private var defaults: UserDefaults!
  private let fm = FileManager.default

  private var dataRoot: URL { home.appendingPathComponent("Library/Application Support/Matter", isDirectory: true) }
  private var modelsRoot: URL { dataRoot.appendingPathComponent("Models", isDirectory: true) }
  private var applications: URL { home.appendingPathComponent("Applications", isDirectory: true) }
  private var downloads: URL { home.appendingPathComponent("Downloads", isDirectory: true) }

  override func setUpWithError() throws {
    home = fm.temporaryDirectory.appendingPathComponent("MatterSetupTests-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: applications, withIntermediateDirectories: true)
    try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
    defaults = UserDefaultsFactory.make()
  }

  override func tearDownWithError() throws {
    try? fm.removeItem(at: home)
  }

  // MARK: Fixtures

  private func write(_ text: String, to path: String, under root: URL) throws {
    let url = root.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  /// What a Mac that used the previous version holds.
  private func makeUserData() throws {
    try write(#"[{"id":"a","text":"uno"},{"id":"b","text":"due"},{"id":"c","text":"tre"}]"#, to: "Dictation/history.json", under: dataRoot)
    try write("{}", to: "Dictation/voice-profile.json", under: dataRoot)
    for id in ["a", "b", "c"] { try write("RIFF\(id)", to: "Dictation/Audio/\(id).wav", under: dataRoot) }
    try write(#"{"title":"Call"}"#, to: "Meetings/M1/meeting.json", under: dataRoot)
    try write("RIFFme", to: "Meetings/M1/me.wav", under: dataRoot)
    for id in ["P1", "P2"] { try write(#"{"name":"\#(id)"}"#, to: "Projects/\(id)/project.json", under: dataRoot) }
    try write("sqlite", to: "matter.db", under: dataRoot)
  }

  private func makeModel(_ id: MatterPackage.ID, bytes: Int = 4096) throws {
    guard case .download(let folder) = MatterPackage.named(id).source else { return }
    let root = modelsRoot.appendingPathComponent(folder, isDirectory: true)
    if id == .speech {
      let variant = "models/argmaxinc/whisperkit-coreml/\(DictationTranscriber.variant)"
      try write(String(repeating: "w", count: bytes), to: "\(variant)/AudioEncoder.mlmodelc/weights.bin", under: root)
    } else {
      try write("{}", to: "config.json", under: root)
      try write("{}", to: "tokenizer.json", under: root)
      try write(String(repeating: "m", count: bytes), to: "model.safetensors", under: root)
    }
  }

  private func makeApp(in folder: URL, version: String, marker: String) throws -> URL {
    let app = folder.appendingPathComponent("Matter.app", isDirectory: true)
    let info: NSDictionary = ["CFBundleShortVersionString": version, "CFBundleIdentifier": "com.omarmootamri.matter"]
    try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    XCTAssertTrue(info.write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true))
    try write(marker, to: "Contents/MacOS/\(marker)", under: app)
    return app
  }

  private func makeStore() -> MatterPackageStore {
    MatterPackageStore(modelsRoot: modelsRoot, defaults: defaults, live: MatterPackageStore.Live())
  }

  private func makeSetup(plan: MatterInstallPlan?, version: String = "2.0", store: MatterPackageStore? = nil) -> MatterSetupModel {
    MatterSetupModel(
      packages: store ?? makeStore(), installPlan: plan, version: version, defaults: defaults, dataRoot: dataRoot,
      settings: { ["capture.shortcut": "⌘⇧4", "cameraStudio.videoProducerBookmark": Data([1])] }
    )
  }

  /// Every file under `root` outside Models, with its contents.
  private func contents(of root: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    let base = root.standardizedFileURL.path
    let enumerator = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
    for case let url as URL in enumerator {
      let path = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
      if path == "Models" { enumerator.skipDescendants(); continue }
      if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { files[path] = try Data(contentsOf: url) }
    }
    return files
  }

  // MARK: Packages

  func testNothingIsInstalledOrTickedOnANewMac() {
    let store = makeStore()
    XCTAssertTrue(store.installed.isEmpty)
    XCTAssertTrue(store.wanted.isEmpty)
    XCTAssertFalse(store.hasChosen)
    XCTAssertEqual(store.downloadBytes, 0)
  }

  func testFindsAndMeasuresWhatThePreviousVersionInstalled() async throws {
    try makeModel(.speech, bytes: 20_000)
    try makeModel(.vision, bytes: 90_000)
    let store = makeStore()
    XCTAssertEqual(store.installed, [.speech, .vision])
    XCTAssertEqual(store.wanted, [.speech, .vision], "what is on disk starts ticked")
    await store.measure()
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(store.status[.speech]?.bytes), 20_000)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(store.status[.vision]?.bytes), 90_000)
    XCTAssertEqual(store.bytes(of: .polish), MatterPackage.named(.polish).expectedBytes, "not installed: the download size")
  }

  func testAHalfDownloadedModelDoesNotCount() throws {
    try write("{}", to: "Qwen3-VL-4B-Instruct-MLX-4bit/config.json", under: modelsRoot)
    XCTAssertTrue(makeStore().installed.isEmpty)
  }

  func testWritingPolishComesAndGoesWithVoice() {
    let store = makeStore()
    store.toggle(.polish)
    XCTAssertEqual(store.wanted, [.speech, .polish])
    XCTAssertEqual(store.downloadBytes, 2_732_000_000)
    store.toggle(.speech)
    XCTAssertTrue(store.wanted.isEmpty)
  }

  func testUntickingDeletesThatPackageAndNothingElse() async throws {
    try makeUserData()
    try makeModel(.speech)
    try makeModel(.polish)
    try makeModel(.vision, bytes: 50_000)
    let before = try contents(of: dataRoot)
    var removed: [MatterPackage.ID] = []
    var live = MatterPackageStore.Live()
    live.removed = { removed.append($0) }
    let store = MatterPackageStore(modelsRoot: modelsRoot, defaults: defaults, live: live)
    await store.measure()

    store.toggle(.vision)
    XCTAssertEqual(store.toRemove, [.vision])
    XCTAssertGreaterThanOrEqual(store.freedBytes, 50_000)
    store.apply()

    XCTAssertEqual(store.installed, [.speech, .polish])
    XCTAssertEqual(removed, [.vision])
    XCTAssertFalse(fm.fileExists(atPath: modelsRoot.appendingPathComponent("Qwen3-VL-4B-Instruct-MLX-4bit").path))
    XCTAssertEqual(store.chosen, [.speech, .polish])
    XCTAssertTrue(store.hasChosen)
    XCTAssertEqual(try contents(of: dataRoot), before, "dictations, meetings and projects are untouched")
  }

  func testTickingAMissingPackageStartsItsDownload() {
    var started: [MatterPackage.ID] = []
    var live = MatterPackageStore.Live()
    live.install = { started.append($0) }
    let store = MatterPackageStore(modelsRoot: modelsRoot, defaults: defaults, live: live)
    store.toggle(.speech)
    store.apply()
    XCTAssertEqual(started, [.speech])
    XCTAssertEqual(store.chosen, [.speech])
  }

  func testAVideoProducerFolderIsUnlinkedNeverDeleted() throws {
    let folder = home.appendingPathComponent("Video_Producer", isDirectory: true)
    try write("server", to: "studio/server.mjs", under: folder)
    var linked: URL? = folder
    var live = MatterPackageStore.Live()
    live.videoProducerFolder = { linked }
    live.unlinkVideoProducer = { linked = nil }
    let store = MatterPackageStore(modelsRoot: modelsRoot, defaults: defaults, live: live)
    XCTAssertEqual(store.installed, [.videoProducer])
    store.toggle(.videoProducer)
    XCTAssertEqual(store.freedBytes, 0)
    store.apply()
    XCTAssertTrue(store.installed.isEmpty)
    XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("studio/server.mjs").path))
  }

  // MARK: Update

  func testNoPlanWhenAlreadyInApplications() throws {
    let app = try makeApp(in: applications, version: "2.0", marker: "new")
    XCTAssertNil(MatterInstaller.plan(running: app, applications: applications))
  }

  func testDraggingOverAnOlderCopyReplacesTheAppAndKeepsEveryFile() async throws {
    try makeUserData()
    try makeModel(.speech)
    let old = try makeApp(in: applications, version: "1.0", marker: "old")
    let new = try makeApp(in: downloads, version: "2.0", marker: "new")
    let before = try contents(of: dataRoot)
    let plan = try XCTUnwrap(MatterInstaller.plan(running: new, applications: applications))
    XCTAssertEqual(plan.installedVersion, "1.0")
    XCTAssertTrue(plan.isUpdate)

    let setup = makeSetup(plan: plan)
    XCTAssertEqual(setup.launchFlow(), .firstRun, "setup never finished on this Mac")
    defaults.set(true, forKey: MatterSetupWindowController.completedKey)
    XCTAssertEqual(setup.launchFlow(), .update)
    setup.begin(.update)
    XCTAssertEqual(setup.steps, [.install])

    // Let go halfway: the icon goes back and nothing happens.
    setup.drag = CGSize(width: 90, height: 10)
    setup.dropAppIcon()
    XCTAssertEqual(setup.drag, .zero)
    XCTAssertEqual(setup.installPhase, .idle)
    XCTAssertEqual(MatterInstaller.version(of: old), "1.0")

    let installed = expectation(description: "installed")
    setup.onInstalled = { _ in installed.fulfill() }
    setup.drag = CGSize(width: 280, height: -20)
    XCTAssertTrue(setup.isOverApplications)
    setup.dropAppIcon()
    XCTAssertEqual(setup.installPhase, .working)
    await fulfillment(of: [installed], timeout: 10)

    XCTAssertEqual(MatterInstaller.version(of: plan.destination), "2.0")
    XCTAssertTrue(fm.fileExists(atPath: plan.destination.appendingPathComponent("Contents/MacOS/new").path))
    XCTAssertFalse(fm.fileExists(atPath: plan.destination.appendingPathComponent("Contents/MacOS/old").path))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: applications.path), ["Matter.app"], "no leftovers next to the app")
    XCTAssertEqual(try contents(of: dataRoot), before, "every file the user made is byte for byte the same")

    // Matter reopens from Applications: nothing to drag, a new version to greet.
    let reopened = makeSetup(plan: MatterInstaller.plan(running: plan.destination, applications: applications))
    XCTAssertNil(reopened.installPlan)
    XCTAssertEqual(reopened.launchFlow(), .afterUpdate)
    reopened.begin(.afterUpdate)
    // The permissions come too when macOS took the update for a new app and asks again.
    let permissions: [MatterSetupModel.Step] = reopened.essentialPermissionsMissing ? [.permissions] : []
    XCTAssertEqual(reopened.steps, [.updated, .packages] + permissions + [.done])
    XCTAssertEqual(reopened.updatedFrom, "1.0")
    let inventory = try XCTUnwrap(reopened.inventory)
    let saved = try XCTUnwrap(reopened.inventoryBefore)
    XCTAssertEqual(inventory, saved)
    XCTAssertTrue(inventory.missing(comparedTo: saved).isEmpty)
    XCTAssertEqual(Dictionary(uniqueKeysWithValues: inventory.lines.map { ($0.id, $0.count) }),
                   ["dictations": 3, "recordings": 3, "meetings": 1, "projects": 2, "settings": 1, "links": 1])

    reopened.advance()
    XCTAssertEqual(reopened.step, .packages)
    XCTAssertEqual(reopened.packages.wanted, [.speech], "asks which of the installed packages to keep")
    reopened.packages.apply()
    reopened.advance()
    reopened.markFinished()
    XCTAssertNil(makeSetup(plan: nil).launchFlow(), "set up, same version, packages chosen: no setup")
    XCTAssertEqual(makeSetup(plan: nil, version: "2.1").launchFlow(), .afterUpdate)
  }

  func testAFailedCopyLeavesTheOldAppInPlace() throws {
    _ = try makeApp(in: applications, version: "1.0", marker: "old")
    let new = try makeApp(in: downloads, version: "2.0", marker: "new")
    let plan = try XCTUnwrap(MatterInstaller.plan(running: new, applications: applications))
    try fm.removeItem(at: new)
    XCTAssertThrowsError(try MatterInstaller.install(plan))
    XCTAssertEqual(MatterInstaller.version(of: plan.destination), "1.0")
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: applications.path), ["Matter.app"])
  }

  func testInventoryNoticesWhatWentMissing() throws {
    try makeUserData()
    let before = MatterDataInventory.take(dataRoot: dataRoot, settings: [:])
    try fm.removeItem(at: dataRoot.appendingPathComponent("Projects/P2"))
    let after = MatterDataInventory.take(dataRoot: dataRoot, settings: [:])
    XCTAssertEqual(after.missing(comparedTo: before).map(\.id), ["projects"])
  }

  // MARK: Which setup at launch

  func testAFirstInstallMovesToApplicationsThenResumesAtThePackages() async throws {
    let new = try makeApp(in: downloads, version: "2.0", marker: "new")
    let plan = try XCTUnwrap(MatterInstaller.plan(running: new, applications: applications))
    XCTAssertFalse(plan.isUpdate)
    let setup = makeSetup(plan: plan)
    setup.begin(.firstRun)
    XCTAssertEqual(setup.steps, [.welcome, .install, .packages, .permissions, .tryIt, .done])
    setup.advance()
    let installed = expectation(description: "installed")
    setup.onInstalled = { _ in installed.fulfill() }
    setup.install()
    await fulfillment(of: [installed], timeout: 10)

    let resumed = makeSetup(plan: nil)
    resumed.begin(.firstRun)
    XCTAssertEqual(resumed.step, .packages)
    resumed.advance()
    resumed.advance()
    XCTAssertEqual(resumed.step, .done, "no dictation to try without the Voice package")
  }

  func testASetUpMacThatNeverChoseIsAskedOnce() throws {
    try makeModel(.speech)
    defaults.set(true, forKey: MatterSetupWindowController.completedKey)
    defaults.set("2.0", forKey: MatterSetupWindowController.lastVersionKey)
    let setup = makeSetup(plan: nil)
    XCTAssertEqual(setup.launchFlow(), .review)
    setup.begin(.review)
    XCTAssertEqual(setup.steps, [.packages, .done])
    setup.packages.apply()
    XCTAssertNil(makeSetup(plan: nil).launchFlow())
  }
}
