//
//  DictationDockTests.swift
//  MatterTests
//
//  The Voice widget's docking math: nearest edge, the spot along it kept
//  across screens of different sizes, clamping at the ends, the saved
//  format and the older absolute position. Plus which shape each phase
//  takes and how the state reads.
//

import CoreGraphics
import XCTest
@testable import Matter

final class DictationDockTests: XCTestCase {
  private typealias Placement = DictationDock.Placement

  /// A laptop at the origin and a bigger display to its right, offset down.
  private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
  private let laptopVisible = CGRect(x: 0, y: 70, width: 1440, height: 805) // Dock + menu bar
  private let display = CGRect(x: 1440, y: -300, width: 2560, height: 1440)
  private let displayVisible = CGRect(x: 1440, y: -300, width: 2560, height: 1415)

  // MARK: Nearest edge

  func testSnapsToTheNearestEdge() {
    XCTAssertEqual(Placement(nearest: CGPoint(x: 20, y: 400), in: laptopVisible).edge, .left)
    XCTAssertEqual(Placement(nearest: CGPoint(x: 1420, y: 400), in: laptopVisible).edge, .right)
    XCTAssertEqual(Placement(nearest: CGPoint(x: 700, y: 860), in: laptopVisible).edge, .top)
    XCTAssertEqual(Placement(nearest: CGPoint(x: 700, y: 80), in: laptopVisible).edge, .bottom)
  }

  func testFractionIsAlongTheEdge() {
    let left = Placement(nearest: CGPoint(x: 10, y: 70 + 805 * 0.25), in: laptopVisible)
    XCTAssertEqual(left.edge, .left)
    XCTAssertEqual(left.fraction, 0.25, accuracy: 0.0001)

    let bottom = Placement(nearest: CGPoint(x: 1440 * 0.75, y: 75), in: laptopVisible)
    XCTAssertEqual(bottom.edge, .bottom)
    XCTAssertEqual(bottom.fraction, 0.75, accuracy: 0.0001)
  }

  func testCornerTieGoesToTheSideEdge() {
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    XCTAssertEqual(Placement(nearest: CGPoint(x: 5, y: 5), in: frame).edge, .left)
  }

  func testDroppedOffScreenClampsFraction() {
    let p = Placement(nearest: CGPoint(x: -40, y: 2000), in: laptopVisible)
    XCTAssertEqual(p.edge, .top)
    XCTAssertEqual(p.fraction, 0)
    XCTAssertEqual(Placement(edge: .left, fraction: 3).fraction, 1)
    XCTAssertEqual(Placement(edge: .left, fraction: -1).fraction, 0)
    XCTAssertEqual(Placement(edge: .left, fraction: .nan).fraction, 0.5)
  }

  func testOnlySideEdgesAreVertical() {
    XCTAssertTrue(DictationDock.Edge.left.isVertical)
    XCTAssertTrue(DictationDock.Edge.right.isVertical)
    XCTAssertFalse(DictationDock.Edge.top.isVertical)
    XCTAssertFalse(DictationDock.Edge.bottom.isVertical)
  }

  // MARK: Frame on a screen

  func testLeftEdgeHugsTheEdgeCentredOnItsSpot() {
    let size = CGSize(width: 16, height: 88)
    let frame = DictationDock.frame(size: size, placement: .standard, in: laptopVisible, margin: 2)
    XCTAssertEqual(frame.minX, 2)
    XCTAssertEqual(frame.midY, laptopVisible.midY, accuracy: 0.001)
    XCTAssertEqual(frame.size, size)
  }

  func testEveryEdgeIsFlushWithItsSide() {
    let size = CGSize(width: 40, height: 60)
    let margin: CGFloat = 2
    func frame(_ edge: DictationDock.Edge) -> CGRect {
      DictationDock.frame(size: size, placement: Placement(edge: edge, fraction: 0.5), in: laptopVisible, margin: margin)
    }
    XCTAssertEqual(frame(.left).minX, laptopVisible.minX + margin)
    XCTAssertEqual(frame(.right).maxX, laptopVisible.maxX - margin)
    XCTAssertEqual(frame(.top).maxY, laptopVisible.maxY - margin)
    XCTAssertEqual(frame(.bottom).minY, laptopVisible.minY + margin)
    XCTAssertEqual(frame(.top).midX, laptopVisible.midX, accuracy: 0.001)
  }

  func testSameRelativeSpotOnScreensOfDifferentSizes() {
    let placement = Placement(edge: .right, fraction: 0.25)
    let size = CGSize(width: 22, height: 132)
    let onLaptop = DictationDock.frame(size: size, placement: placement, in: laptopVisible)
    let onDisplay = DictationDock.frame(size: size, placement: placement, in: displayVisible)
    XCTAssertEqual((onLaptop.midY - laptopVisible.minY) / laptopVisible.height, 0.25, accuracy: 0.0001)
    XCTAssertEqual((onDisplay.midY - displayVisible.minY) / displayVisible.height, 0.25, accuracy: 0.0001)
    XCTAssertEqual(onDisplay.maxX, displayVisible.maxX - 2)
    XCTAssertTrue(displayVisible.contains(onDisplay))
  }

  func testClampsAtTheEndsOfTheEdge() {
    let size = CGSize(width: 22, height: 132)
    let top = DictationDock.frame(size: size, placement: Placement(edge: .left, fraction: 1), in: laptopVisible, margin: 2, inset: 4)
    XCTAssertEqual(top.maxY, laptopVisible.maxY - 4)
    let bottom = DictationDock.frame(size: size, placement: Placement(edge: .left, fraction: 0), in: laptopVisible, margin: 2, inset: 4)
    XCTAssertEqual(bottom.minY, laptopVisible.minY + 4)
    let rightEnd = DictationDock.frame(
      size: CGSize(width: 200, height: 40), placement: Placement(edge: .bottom, fraction: 1), in: laptopVisible, margin: 2, inset: 4
    )
    XCTAssertEqual(rightEnd.maxX, laptopVisible.maxX - 4)
    XCTAssertEqual(rightEnd.minY, laptopVisible.minY + 2)
  }

  func testWiderThanTheScreenKeepsItsStartOnScreen() {
    let tiny = CGRect(x: 0, y: 0, width: 100, height: 100)
    let frame = DictationDock.frame(size: CGSize(width: 300, height: 40), placement: Placement(edge: .bottom, fraction: 0.5), in: tiny, inset: 4)
    XCTAssertEqual(frame.minX, 4)
  }

  // MARK: Screens

  func testScreenUnderThePoint() {
    let frames = [laptop, display]
    XCTAssertEqual(DictationDock.screenIndex(for: CGPoint(x: 100, y: 100), in: frames), 0)
    XCTAssertEqual(DictationDock.screenIndex(for: CGPoint(x: 2000, y: -200), in: frames), 1)
    // On the shared border: the screen it starts.
    XCTAssertEqual(DictationDock.screenIndex(for: CGPoint(x: 1440, y: 100), in: frames), 1)
    // Off every screen: the closest.
    XCTAssertEqual(DictationDock.screenIndex(for: CGPoint(x: 100, y: 1200), in: frames), 0)
    XCTAssertNil(DictationDock.screenIndex(for: .zero, in: []))
  }

  func testDropDocksOnTheScreenItWasDroppedOn() {
    let p = DictationDock.drop(
      at: CGPoint(x: 3980, y: -300 + 1415 * 0.6), frames: [laptop, display], visibles: [laptopVisible, displayVisible]
    )
    XCTAssertEqual(p?.edge, .right)
    XCTAssertEqual(p?.fraction ?? 0, 0.6, accuracy: 0.0001)
  }

  // MARK: Saved

  func testStoredRoundTrip() {
    let p = Placement(edge: .bottom, fraction: 0.3)
    XCTAssertEqual(Placement(stored: p.stored), p)
    XCTAssertEqual(Placement(stored: "left:0.5"), .standard)
    XCTAssertNil(Placement(stored: "middle:0.5"))
    XCTAssertNil(Placement(stored: "left"))
  }

  func testMigratesTheOlderAbsolutePosition() {
    let p = DictationDock.migrate(legacy: "1400, 300", frames: [laptop, display], visibles: [laptopVisible, displayVisible])
    XCTAssertEqual(p?.edge, .right)
    XCTAssertNil(DictationDock.migrate(legacy: "-9000,0", frames: [laptop], visibles: [laptopVisible]))
    XCTAssertNil(DictationDock.migrate(legacy: "garbage", frames: [laptop], visibles: [laptopVisible]))
  }

  // MARK: Shape and words

  @MainActor
  func testFormForEachPhase() {
    typealias M = DictationHUDModel
    XCTAssertEqual(M.form(for: .idle, expanded: false), .handle)
    XCTAssertEqual(M.form(for: .idle, expanded: true), .launcher)
    XCTAssertEqual(M.form(for: .listening, expanded: false), .live)
    XCTAssertEqual(M.form(for: .meeting, expanded: true), .live)
    XCTAssertEqual(M.form(for: .transcribing, expanded: false), .status)
    XCTAssertEqual(M.form(for: .done(inserted: true), expanded: false), .status)
    XCTAssertEqual(M.form(for: .cancelled(until: .distantFuture), expanded: false), .status)
    XCTAssertEqual(M.form(for: .message("No speech"), expanded: false), .status)
  }

  @MainActor
  func testStatusReadsTheState() {
    typealias M = DictationHUDModel
    XCTAssertEqual(M.statusTitle(for: .listening, locked: false), "Listening")
    XCTAssertEqual(M.statusTitle(for: .listening, locked: true), "Hands-free")
    XCTAssertEqual(M.statusTitle(for: .transcribing, locked: false), "Transcribing…")
    XCTAssertEqual(M.statusTitle(for: .done(inserted: true), locked: false), "Pasted")
    XCTAssertEqual(M.statusTitle(for: .cancelled(until: .now), locked: false), "Cancelled")
    XCTAssertEqual(M.statusTitle(for: .message("Couldn't transcribe"), locked: false), "Couldn't transcribe")
  }
}
