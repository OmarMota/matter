//
//  MatterDeepLinkHandlerTests.swift
//  MatterTests
//
//  Unit tests for matter:// automation URL parsing.
//

import XCTest
@testable import Matter

final class MatterDeepLinkHandlerTests: XCTestCase {

  func testCanonicalRoutesParseExpectedActions() throws {
    let cases: [(String, MatterDeepLinkAction)] = [
      ("matter://capture/fullscreen", .captureFullscreen),
      ("matter://capture/area", .captureArea),
      ("matter://capture/repeat-area", .captureRepeatArea),
      ("matter://capture/delayed", .captureDelayed),
      ("matter://capture/application", .captureApplication),
      ("matter://capture/area-annotate", .captureAreaAnnotate),
      ("matter://capture/scrolling", .captureScrolling),
      ("matter://capture/ocr", .captureOCR),
      ("matter://capture/smart-element", .captureSmartElement),
      ("matter://capture/object-cutout", .captureObjectCutout),
      ("matter://record/screen", .recordScreen),
      ("matter://record/application", .recordApplication),
      ("matter://open/annotate", .openAnnotate),
      ("matter://open/combine", .openCombine([])),
      ("matter://open/video-editor", .openVideoEditor),
      ("matter://open/cloud-uploads", .openCloudUploads),
      ("matter://open/history", .openHistory),
      ("matter://show/shortcuts", .showShortcuts),
      ("matter://settings", .openSettings(nil)),
    ]

    for (urlString, expectedAction) in cases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(MatterDeepLinkAction(url: url), expectedAction, urlString)
    }
  }

  func testRepeatAreaAliasesParseExpectedAction() throws {
    let aliases = [
      "matter://repeat-area",
      "matter://capture-repeat-area",
      "matter://screenshot/repeat-area",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(MatterDeepLinkAction(url: url), .captureRepeatArea, urlString)
    }
  }

  func testCombineAliasesParseExpectedAction() throws {
    let aliases = [
      "matter://combine",
      "matter://combine-images",
      "matter://open-combine",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(MatterDeepLinkAction(url: url), .openCombine([]), urlString)
    }
  }

  func testCombineRouteParsesRepeatedFileParameters() throws {
    var components = try XCTUnwrap(URLComponents(string: "matter://open/combine"))
    components.queryItems = [
      URLQueryItem(name: "file", value: "/tmp/first image.png"),
      URLQueryItem(name: "file", value: "file:///tmp/second.jpg"),
      URLQueryItem(name: "ignored", value: "/tmp/not-used.png"),
    ]

    let url = try XCTUnwrap(components.url)
    XCTAssertEqual(
      MatterDeepLinkAction(url: url),
      .openCombine([
        URL(fileURLWithPath: "/tmp/first image.png"),
        URL(fileURLWithPath: "/tmp/second.jpg"),
      ])
    )
  }

  func testApplicationCaptureAliasesParseExpectedAction() throws {
    let aliases = [
      "matter://capture/window",
      "matter://application-capture",
      "matter://window-capture",
      "matter://screenshot/window",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(MatterDeepLinkAction(url: url), .captureApplication, urlString)
    }
  }

  func testApplicationRecordingAliasesParseExpectedAction() throws {
    let aliases = [
      "matter://record/window",
      "matter://application-recording",
      "matter://window-recording",
      "matter://recording/window",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(MatterDeepLinkAction(url: url), .recordApplication, urlString)
    }
  }

  func testSettingsTabRoutesParseExpectedTabs() throws {
    let cases: [(String, PreferencesTab)] = [
      ("general", .general),
      ("menubar", .menuBar),
      ("menu-bar", .menuBar),
      ("capture", .capture),
      ("annotate", .annotate),
      ("quick-access", .quickAccess),
      ("history", .history),
      ("shortcuts", .shortcuts),
      ("permissions", .permissions),
      ("cloud", .cloud),
      ("advanced", .advanced),
      ("about", .about),
    ]

    for (tabName, expectedTab) in cases {
      let queryURL = try XCTUnwrap(URL(string: "matter://settings?tab=\(tabName)"))
      XCTAssertEqual(MatterDeepLinkAction(url: queryURL), .openSettings(expectedTab), tabName)

      let pathURL = try XCTUnwrap(URL(string: "matter://settings/\(tabName)"))
      XCTAssertEqual(MatterDeepLinkAction(url: pathURL), .openSettings(expectedTab), tabName)
    }
  }

  func testUnsupportedRoutesReturnNil() throws {
    let urls = [
      "https://capture/area",
      "matter://",
      "matter://capture/unknown",
      "matter://record/stop",
      "matter://open/unknown",
    ]

    for urlString in urls {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertNil(MatterDeepLinkAction(url: url), urlString)
    }
  }

  func testDeepLinkHandlerChecksUrlSchemeEnabled() throws {
    let defaults = UserDefaults.standard
    let originalValue = defaults.object(forKey: PreferencesKeys.urlSchemeEnabled)
    defer {
      if let originalValue {
        defaults.set(originalValue, forKey: PreferencesKeys.urlSchemeEnabled)
      } else {
        defaults.removeObject(forKey: PreferencesKeys.urlSchemeEnabled)
      }
    }

    defaults.set(false, forKey: PreferencesKeys.urlSchemeEnabled)
    let viewModel = ScreenCaptureViewModel()
    let handler = MatterDeepLinkHandler(screenCaptureViewModel: viewModel)
    let url = try XCTUnwrap(URL(string: "matter://capture/fullscreen"))
    handler.handle(url)
  }
}
