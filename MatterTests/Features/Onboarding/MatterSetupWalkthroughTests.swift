//
//  MatterSetupWalkthroughTests.swift
//  MatterTests
//
//  The update, rehearsed on a stand-in Mac. `scripts/setup-walkthrough.sh`
//  builds a folder with the previous Matter.app in a fake Applications, a
//  copy-on-write clone of the real Application Support data and a copy of the
//  real preferences; this test then does what a user would do — drag the new
//  app over the old one, reopen, choose the packages to keep — against that
//  folder only. It checks every file the user made is unchanged, writes what
//  it measured to results.json and saves each screen of setup as a PNG.
//
//  Skipped unless MATTER_WALKTHROUGH_DIR is set.
//

import CryptoKit
import SwiftUI
import XCTest
@testable import Matter

@MainActor
final class MatterSetupWalkthroughTests: XCTestCase {
  private struct Results: Encodable {
    var oldVersion = ""
    var newVersion = ""
    var filesCompared = 0
    var bytesCompared: Int64 = 0
    var fingerprintBefore = ""
    var fingerprintAfterUpdate = ""
    var fingerprintAfterPackages = ""
    var inventoryBefore: [MatterDataInventory.Line] = []
    var inventoryAfter: [MatterDataInventory.Line] = []
    var packagesFound: [String: Int64] = [:]
    var removed = ""
    var bytesFreed: Int64 = 0
    var modelsBytesBefore: Int64 = 0
    var modelsBytesAfter: Int64 = 0
    var freshDownloadBytes: Int64 = 0
    var frames: [String] = []
  }

  /// Download progress the test can move, as the app's model managers would.
  private final class Downloads {
    var progress: [MatterPackage.ID: Double] = [:]
  }

  private let fm = FileManager.default
  private var out: URL!
  private var results = Results()

  func testUpdatingOverThePreviousVersionOnACloneOfTheRealData() async throws {
    guard let path = ProcessInfo.processInfo.environment["MATTER_WALKTHROUGH_DIR"], !path.isEmpty else {
      throw XCTSkip("Set MATTER_WALKTHROUGH_DIR (see scripts/setup-walkthrough.sh)")
    }
    let root = URL(fileURLWithPath: path, isDirectory: true)
    let home = root.appendingPathComponent("home", isDirectory: true)
    let applications = home.appendingPathComponent("Applications", isDirectory: true)
    let dataRoot = home.appendingPathComponent("Library/Application Support/Matter", isDirectory: true)
    let modelsRoot = dataRoot.appendingPathComponent("Models", isDirectory: true)
    out = root.appendingPathComponent("out", isDirectory: true)
    try fm.createDirectory(at: out, withIntermediateDirectories: true)

    // Only ever the stand-in: never the real folders.
    XCTAssertNotEqual(dataRoot.standardizedFileURL.path, MatterDataInventory.defaultRoot.standardizedFileURL.path)
    XCTAssertNotEqual(applications.path, "/Applications")
    let realVision = MatterPackageStore.defaultModelsRoot.appendingPathComponent("Qwen3-VL-4B-Instruct-MLX-4bit/model.safetensors")
    let realVisionWasThere = fm.fileExists(atPath: realVision.path)

    // The previous version's preferences, in a suite of their own.
    let suite = "MatterWalkthrough.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let saved = NSDictionary(contentsOf: home.appendingPathComponent("settings.plist")) as? [String: Any] ?? [:]
    defaults.setPersistentDomain(saved, forName: suite)
    let settings: () -> [String: Any] = { defaults.persistentDomain(forName: suite) ?? [:] }

    let videoProducer = ProcessInfo.processInfo.environment["MATTER_WALKTHROUGH_VIDEO_PRODUCER"].map { URL(fileURLWithPath: $0) }
    let bookmarkKey = "cameraStudio.videoProducerBookmark"
    let downloads = Downloads()
    var live = MatterPackageStore.Live()
    live.state = { (downloads.progress[$0], nil) }
    live.install = { downloads.progress[$0] = 0 }
    live.videoProducerFolder = { defaults.object(forKey: bookmarkKey) == nil ? nil : videoProducer }
    live.unlinkVideoProducer = { defaults.removeObject(forKey: bookmarkKey) }
    func store() -> MatterPackageStore { MatterPackageStore(modelsRoot: modelsRoot, defaults: defaults, live: live) }
    func setup(_ plan: MatterInstallPlan?, _ packages: MatterPackageStore) -> MatterSetupModel {
      MatterSetupModel(
        packages: packages, installPlan: plan, version: results.newVersion, defaults: defaults, dataRoot: dataRoot, settings: settings
      )
    }

    // 1. The new build, downloaded next to an installed older one.
    let new = home.appendingPathComponent("Downloads/Matter.app", isDirectory: true)
    try? fm.removeItem(at: new)
    try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.copyItem(at: Bundle.main.bundleURL, to: new)
    let plan = try XCTUnwrap(MatterInstaller.plan(running: new, applications: applications))
    results.oldVersion = try XCTUnwrap(plan.installedVersion, "the stand-in Applications needs the previous Matter.app")
    results.newVersion = plan.newVersion
    XCTAssertNotEqual(results.oldVersion, results.newVersion)

    let before = try fingerprint(of: dataRoot)
    results.filesCompared = before.files
    results.bytesCompared = before.bytes
    results.fingerprintBefore = before.digest
    results.modelsBytesBefore = MatterPackageStore.bytes(in: modelsRoot)

    let launched = setup(plan, store())
    XCTAssertEqual(launched.launchFlow(), .update)
    launched.begin(.update)
    try snap(launched, "u1-update")

    // 2. Drag the icon onto Applications.
    let frames = 24
    for index in 0...frames {
      let t = Double(index) / Double(frames)
      let eased = t * t * (3 - 2 * t)
      launched.drag = CGSize(width: MatterSetupModel.dropDistance * eased, height: -30 * sin(.pi * eased))
      try snap(launched, String(format: "u2-drag-%02d", index))
    }
    XCTAssertTrue(launched.isOverApplications)
    let installed = expectation(description: "installed")
    launched.onInstalled = { _ in installed.fulfill() }
    launched.dropAppIcon()
    try snap(launched, "u3-replacing")
    await fulfillment(of: [installed], timeout: 120)
    XCTAssertEqual(MatterInstaller.version(of: plan.destination), results.newVersion)

    let afterUpdate = try fingerprint(of: dataRoot)
    results.fingerprintAfterUpdate = afterUpdate.digest
    XCTAssertEqual(afterUpdate.digest, before.digest, "the update changed a file the user made")
    XCTAssertEqual(afterUpdate.files, before.files)

    // 3. Matter reopens from Applications.
    let packages = store()
    let reopened = setup(MatterInstaller.plan(running: plan.destination, applications: applications), packages)
    XCTAssertNil(reopened.installPlan)
    XCTAssertEqual(reopened.launchFlow(), .afterUpdate)
    reopened.begin(.afterUpdate)
    results.inventoryBefore = try XCTUnwrap(reopened.inventoryBefore).lines
    results.inventoryAfter = try XCTUnwrap(reopened.inventory).lines
    XCTAssertTrue(try XCTUnwrap(reopened.inventory).missing(comparedTo: try XCTUnwrap(reopened.inventoryBefore)).isEmpty)
    try snap(reopened, "u4-still-here")

    // 4. Which packages to keep.
    reopened.advance()
    XCTAssertEqual(reopened.step, .packages)
    await packages.measure()
    for id in packages.installed { results.packagesFound[id.rawValue] = packages.bytes(of: id) }
    XCTAssertEqual(packages.wanted, Set(packages.installed))
    try snap(reopened, "u5-keep")

    let dropped = try XCTUnwrap(packages.installed.first { $0 == .vision } ?? packages.installed.first { MatterPackage.named($0).source != .linkedFolder })
    packages.toggle(dropped)
    results.removed = dropped.rawValue
    results.bytesFreed = packages.freedBytes
    try snap(reopened, "u6-untick")
    packages.apply()
    reopened.advance()
    try snap(reopened, "u7-done")
    reopened.markFinished()

    XCTAssertFalse(packages.installed.contains(dropped))
    results.modelsBytesAfter = MatterPackageStore.bytes(in: modelsRoot)
    let afterPackages = try fingerprint(of: dataRoot)
    results.fingerprintAfterPackages = afterPackages.digest
    XCTAssertEqual(afterPackages.digest, before.digest, "removing a package changed a file the user made")
    XCTAssertEqual(fm.fileExists(atPath: realVision.path), realVisionWasThere, "the real model was touched")
    XCTAssertNil(setup(nil, store()).launchFlow(), "next launch: no setup")

    // 5. Later, from the Wall: add it back.
    let later = store()
    let again = setup(nil, later)
    again.begin(.reopened)
    await later.measure()
    try snap(again, "u8-reopened")
    later.toggle(dropped)
    try snap(again, "u9-add-back")
    later.apply()
    downloads.progress[dropped] = 0.37
    later.refresh()
    try snap(again, "u10-downloading")

    try await freshInstall(root: root, version: results.newVersion, source: new)

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(results).write(to: out.appendingPathComponent("results.json"))
  }

  /// A Mac that never had Matter: nothing ticked, sizes shown, only what is ticked is fetched.
  private func freshInstall(root: URL, version: String, source: URL) async throws {
    let home = root.appendingPathComponent("home-new", isDirectory: true)
    try? fm.removeItem(at: home)
    let applications = home.appendingPathComponent("Applications", isDirectory: true)
    try fm.createDirectory(at: applications, withIntermediateDirectories: true)
    let dataRoot = home.appendingPathComponent("Library/Application Support/Matter", isDirectory: true)
    let defaults = UserDefaultsFactory.make()
    let downloads = Downloads()
    var started: [MatterPackage.ID] = []
    var live = MatterPackageStore.Live()
    live.state = { (downloads.progress[$0], nil) }
    live.install = { started.append($0); downloads.progress[$0] = 0 }
    let packages = MatterPackageStore(modelsRoot: dataRoot.appendingPathComponent("Models"), defaults: defaults, live: live)
    let plan = try XCTUnwrap(MatterInstaller.plan(running: source, applications: applications))
    XCTAssertFalse(plan.isUpdate)
    let model = MatterSetupModel(packages: packages, installPlan: plan, version: version, defaults: defaults, dataRoot: dataRoot, settings: { [:] })
    XCTAssertEqual(model.launchFlow(), .firstRun)
    model.begin(.firstRun)
    try snap(model, "n1-welcome")
    model.advance()
    try snap(model, "n2-install")
    model.advance()
    await packages.measure()
    XCTAssertTrue(packages.wanted.isEmpty)
    try snap(model, "n3-nothing-ticked")
    packages.toggle(.speech)
    try snap(model, "n4-voice")
    packages.toggle(.polish)
    results.freshDownloadBytes = packages.downloadBytes
    try snap(model, "n5-voice-polish")
    packages.apply()
    XCTAssertEqual(started, [.speech, .polish], "only what was ticked is downloaded")
    downloads.progress = [.speech: 0.64, .polish: 0.18]
    packages.refresh()
    try snap(model, "n6-downloading")
  }

  // MARK: Helpers

  private func snap(_ model: MatterSetupModel, _ name: String) throws {
    let renderer = ImageRenderer(content: MatterSetupView(model: model, onFinish: {}).environment(\.colorScheme, .dark))
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.nsImage)
    let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name).png"))
    results.frames.append(name)
  }

  /// One digest over every file outside Models: its path and its contents.
  private func fingerprint(of root: URL) throws -> (digest: String, files: Int, bytes: Int64) {
    let base = root.standardizedFileURL.path
    var entries: [(String, String)] = []
    var bytes: Int64 = 0
    let enumerator = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
    for case let url as URL in enumerator {
      let path = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
      if path == "Models" { enumerator.skipDescendants(); continue }
      guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      bytes += Int64(data.count)
      entries.append((path, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()))
    }
    var hasher = SHA256()
    for (path, hash) in entries.sorted(by: { $0.0 < $1.0 }) { hasher.update(data: Data("\(path)=\(hash)\n".utf8)) }
    return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), entries.count, bytes)
  }
}
