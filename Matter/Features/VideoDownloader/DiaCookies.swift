//
//  DiaCookies.swift
//  Matter
//
//  Download Video's login from Dia. Dia is Chromium, but yt-dlp can't read
//  its cookies: it looks for Chrome's key in the keychain, and Dia keeps its
//  own ("Dia Safe Storage"). So Matter reads them: it decrypts the cookies of
//  the link's site only and hands yt-dlp a cookies.txt, deleted after the
//  download. The first time, macOS asks to let Matter use Dia's key.
//
//  Personal only, like VideoDownloader.swift.
//

#if MATTER_PERSONAL || DEBUG

import CommonCrypto
import Foundation
import Security
import SQLite3

enum DiaCookies {
  private static let profile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Dia/User Data/Default")

  /// Seconds between 1601 (Chromium's epoch) and 1970.
  private static let chromiumEpochOffset: Int64 = 11_644_473_600

  /// Writes the cookies Dia has for `link`'s site to a private cookies.txt.
  static func export(for link: String) throws -> URL {
    guard let domain = siteDomain(of: link) else { throw DownloadError("This link has no site to sign in to.") }
    let key = try encryptionKey()

    // Dia keeps the database open: read a copy.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("matter-dia-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let copy = folder.appendingPathComponent("Cookies")
    do {
      try FileManager.default.copyItem(at: profile.appendingPathComponent("Cookies"), to: copy)
    } catch {
      throw DownloadError("Couldn't read Dia's cookies. Is Dia installed and signed in?")
    }

    var db: OpaquePointer?
    guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
      sqlite3_close(db)
      throw DownloadError("Couldn't open Dia's cookies.")
    }
    defer { sqlite3_close(db) }

    // Since Chromium's cookie database version 24, each value starts with a
    // hash of its host, to drop.
    let hasHostHash = (metaVersion(db) ?? 0) >= 24

    var statement: OpaquePointer?
    let query = """
      SELECT host_key, path, is_secure, expires_utc, name, value, encrypted_value, is_httponly
      FROM cookies WHERE host_key = ? OR host_key LIKE ?
      """
    guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
      throw DownloadError("Couldn't read Dia's cookies.")
    }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    sqlite3_bind_text(statement, 1, domain, -1, transient)
    sqlite3_bind_text(statement, 2, "%.\(domain)", -1, transient)

    var lines = ["# Netscape HTTP Cookie File"]
    while sqlite3_step(statement) == SQLITE_ROW {
      let host = text(statement, 0)
      let path = text(statement, 1)
      let secure = sqlite3_column_int(statement, 2) != 0
      let expiresUTC = sqlite3_column_int64(statement, 3)
      let name = text(statement, 4)
      var value = text(statement, 5)
      let httpOnly = sqlite3_column_int(statement, 7) != 0
      if value.isEmpty, let blob = sqlite3_column_blob(statement, 6) {
        let encrypted = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 6)))
        guard let plain = decrypt(encrypted, key: key) else { continue }
        value = String(decoding: hasHostHash && plain.count >= 32 ? plain.dropFirst(32) : plain, as: UTF8.self)
      }
      let expires = expiresUTC == 0 ? 0 : expiresUTC / 1_000_000 - chromiumEpochOffset
      lines.append([
        (httpOnly ? "#HttpOnly_" : "") + host,
        host.hasPrefix(".") ? "TRUE" : "FALSE",
        path,
        secure ? "TRUE" : "FALSE",
        String(max(0, expires)),
        name,
        value,
      ].joined(separator: "\t"))
    }
    guard lines.count > 1 else {
      throw DownloadError("Dia has no login for \(domain). Sign in there in Dia, then try again.")
    }

    let file = FileManager.default.temporaryDirectory.appendingPathComponent("matter-cookies-\(UUID().uuidString).txt")
    try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    return file
  }

  /// The site the cookies belong to: pinterest.com for it.pinterest.com, and
  /// the short links' own sites.
  private static func siteDomain(of link: String) -> String? {
    guard let host = URL(string: link.trimmingCharacters(in: .whitespaces))?.host?.lowercased() else { return nil }
    let aliases = [
      "pin.it": "pinterest.com", "instagr.am": "instagram.com", "lnkd.in": "linkedin.com",
      "youtu.be": "youtube.com", "twitter.com": "x.com", "vm.tiktok.com": "tiktok.com",
    ]
    if let alias = aliases[host] { return alias }
    let labels = host.split(separator: ".")
    return labels.count >= 2 ? labels.suffix(2).joined(separator: ".") : host
  }

  // MARK: - Decryption

  /// The AES key Dia encrypts cookies with, from its keychain password.
  private static func encryptionKey() throws -> Data {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "Dia Safe Storage",
      kSecAttrAccount as String: "Dia",
      kSecReturnData as String: true,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let password = item as? Data else {
      throw DownloadError("Matter needs Dia's key from the keychain: try again and choose Allow.")
    }
    var key = Data(count: kCCKeySizeAES128)
    let salt = Data("saltysalt".utf8)
    let status = key.withUnsafeMutableBytes { keyBytes in
      password.withUnsafeBytes { passwordBytes in
        salt.withUnsafeBytes { saltBytes in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
            saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
            keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128
          )
        }
      }
    }
    guard status == kCCSuccess else { throw DownloadError("Couldn't read Dia's key.") }
    return key
  }

  /// A "v10" value: AES-128-CBC, IV of 16 spaces, PKCS7 padding.
  private static func decrypt(_ data: Data, key: Data) -> Data? {
    guard data.count > 3, data.prefix(3) == Data("v10".utf8) else { return nil }
    let cipher = data.dropFirst(3)
    let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
    var output = Data(count: cipher.count + kCCBlockSizeAES128)
    var written = 0
    let outputCount = output.count
    let status = output.withUnsafeMutableBytes { out in
      cipher.withUnsafeBytes { input in
        key.withUnsafeBytes { keyBytes in
          iv.withUnsafeBytes { ivBytes in
            CCCrypt(
              CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
              keyBytes.baseAddress, key.count, ivBytes.baseAddress,
              input.baseAddress, cipher.count, out.baseAddress, outputCount, &written
            )
          }
        }
      }
    }
    guard status == kCCSuccess else { return nil }
    return output.prefix(written)
  }

  // MARK: - SQLite

  private static func metaVersion(_ db: OpaquePointer?) -> Int? {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = 'version'", -1, &statement, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    return Int(text(statement, 0))
  }

  private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
    sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
  }
}

#endif
