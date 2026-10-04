//
//  CollectionSuggesterTests.swift
//  MatterTests
//

import XCTest
@testable import Matter

final class CollectionSuggesterTests: XCTestCase {
  private func ids(_ n: Int, _ prefix: String) -> [String] { (0..<n).map { "\(prefix)\($0)" } }

  func testGroupsMergePluralsAndSkipTinyOrGenericTags() {
    let groups: [String: [String]] = [
      "dashboard": ids(3, "d"), "Dashboards": ["d3", "d4"],  // merged → 5
      "pricing": ids(4, "p"),
      "logo": ["l0", "l1"],                                   // too small
      "screenshot": ids(18, "s"),                             // on most of the library
    ]
    let result = CollectionSuggester.suggestions(
      tagGroups: groups, libraryCount: 20, existingCollectionNames: [], dismissedKeys: [])
    XCTAssertEqual(result.map(\.name), ["Dashboard", "Pricing"])
    XCTAssertEqual(result.first?.count, 5)
  }

  func testExistingAndDismissedAreHidden() {
    let groups = ["onboarding": ids(5, "o"), "typography": ids(4, "t"), "icons": ids(3, "i")]
    let result = CollectionSuggester.suggestions(
      tagGroups: groups, libraryCount: 40,
      existingCollectionNames: ["Onboarding"], dismissedKeys: ["icon"])
    XCTAssertEqual(result.map(\.key), ["typography"])
  }
}
