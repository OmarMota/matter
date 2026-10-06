//
//  MenuPanelModelTests.swift
//  MatterTests
//
//  Unit tests for the menu bar panel's keycaps, keyboard order and mic level.
//

import Carbon.HIToolbox
import XCTest
@testable import Matter

@MainActor
final class MenuPanelModelTests: XCTestCase {
  // Keep MainActor ObservableObjects alive for the test process (see
  // MenuBarCustomizationStoreTests).
  private static var retainedModels: [MenuPanelModel] = []

  func testKeyCombo_ordersModifiersLikeMacMenus() {
    let config = ShortcutConfig(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey))
    XCTAssertEqual(KeyCombo(config).groups, [["⇧", "⌘", "4"]])

    let all = ShortcutConfig(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey))
    XCTAssertEqual(KeyCombo(all).groups, [["⌃", "⌥", "⇧", "⌘", "V"]])
  }

  func testKeyCombo_dropsEmptyGroups() {
    XCTAssertTrue(KeyCombo(groups: [[], []]).isEmpty)
    XCTAssertEqual(KeyCombo(groups: [["⌘", "4"], [], ["A"]]).groups, [["⌘", "4"], ["A"]])
  }

  func testFocusOrder_followsLayoutAndSkipsDisabledAndCollapsedItems() {
    let model = makeModel()
    XCTAssertEqual(model.focusOrder, [
      .captureArea, .toggleMoreCaptures, .recordScreen, .cameraStudio, .history, .settings, .quit,
    ])

    model.isMoreExpanded = true
    XCTAssertEqual(Array(model.focusOrder.prefix(3)), [.captureArea, .toggleMoreCaptures, .captureActiveWindow])
  }

  func testFocusOrder_showsRecordingControlsWhileRecording() {
    let model = makeModel()
    model.setLiveStateForPreview(MenuPanelLiveState(recording: .screen(paused: false, elapsed: "00:01")))
    XCTAssertTrue(model.focusOrder.contains(.pauseResumeRecording))
    XCTAssertTrue(model.focusOrder.contains(.stopRecording))
    XCTAssertFalse(model.focusOrder.contains(.recordScreen))

    model.setLiveStateForPreview(MenuPanelLiveState(recording: .audio(title: "Notes", elapsed: "00:01")))
    XCTAssertFalse(model.focusOrder.contains(.pauseResumeRecording))
    XCTAssertTrue(model.focusOrder.contains(.stopRecording))
  }

  func testMoveHighlight_wrapsAround() {
    let model = makeModel()
    model.moveHighlight(by: 1)
    XCTAssertEqual(model.highlighted, .captureArea)
    model.moveHighlight(by: -1)
    XCTAssertEqual(model.highlighted, .quit)
  }

  func testNormalizedLevel_mapsDecibelWindowAndSilence() {
    XCTAssertEqual(MenuPanelModel.normalizedLevel(nil), 0)
    XCTAssertEqual(MenuPanelModel.normalizedLevel(-80), 0)
    XCTAssertEqual(MenuPanelModel.normalizedLevel(-30), 0.5, accuracy: 0.0001)
    XCTAssertEqual(MenuPanelModel.normalizedLevel(0), 1)
  }

  // MARK: - Helpers

  private func makeModel() -> MenuPanelModel {
    let model = MenuPanelModel()
    Self.retainedModels.append(model)
    var content = MenuPanelContent()
    content.captures = [MenuPanelItem(action: .captureArea, icon: .area, title: "Area")]
    content.moreCaptures = [MenuPanelItem(action: .captureActiveWindow, icon: .full, title: "Window")]
    content.recordScreen = MenuPanelItem(action: .recordScreen, icon: .rec, title: "Record")
    content.recordApplication = MenuPanelItem(action: .recordApplication, icon: .app, title: "App", isEnabled: false)
    content.studios = [MenuPanelItem(action: .cameraStudio, icon: .camera, title: "Camera")]
    content.library = [MenuPanelItem(action: .history, icon: .history, title: "History")]
    model.content = content
    return model
  }
}
