//
//  ULID.swift
//  Matter
//
//  Small dependency-free ULID generator for stable asset identities.
//  Crockford base32, 48-bit millisecond timestamp + 80 bits of randomness,
//  lexicographically sortable by creation time.
//

import Foundation

enum ULID {
  private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

  /// Returns a 26-character Crockford base32 ULID.
  static func generate(date: Date = Date()) -> String {
    var chars = [Character](repeating: "0", count: 26)

    var timestamp = UInt64(max(0, date.timeIntervalSince1970 * 1000))
    for index in stride(from: 9, through: 0, by: -1) {
      chars[index] = alphabet[Int(timestamp & 0x1F)]
      timestamp >>= 5
    }

    var random = SystemRandomNumberGenerator()
    for index in 10..<26 {
      chars[index] = alphabet[Int(random.next() & 0x1F)]
    }

    return String(chars)
  }

  /// Namespaced identity used throughout the Base, e.g. `asset_01J9Z8...`.
  static func assetID(date: Date = Date()) -> String {
    "asset_" + generate(date: date)
  }
}
