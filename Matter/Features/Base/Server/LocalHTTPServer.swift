//
//  LocalHTTPServer.swift
//  Matter
//
//  A minimal, loopback-only (127.0.0.1) HTTP/1.1 server backing the Wall's
//  web UI. One request per connection — no keep-alive, no chunked transfer —
//  which is plenty for a same-machine WKWebView (or a browser tab, opened by
//  hand) talking to its own app. `com.apple.security.network.server` is
//  already granted in Matter.entitlements.
//
//  Deliberately hand-rolled rather than an SPM dependency: the surface area
//  needed here (route to a handler, serve bytes, support a single Range
//  request for smooth <video> seeking) is small enough to own outright,
//  matching how the rest of Matter avoids third-party parsers (§ the OG
//  scraper is regex, not a DOM library).
//

import Foundation
import Network
import os.log

private let logger = Logger(subsystem: "Matter", category: "LocalHTTPServer")

/// A trivial lock-protected box — the DispatchSemaphore already makes the one
/// write-then-read here happen-before/after correctly; this just satisfies
/// strict concurrency checking on the NWListener state-handler closure.
private final class Locked<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var _value: T
  init(_ value: T) { _value = value }
  var value: T {
    get { lock.lock(); defer { lock.unlock() }; return _value }
    set { lock.lock(); defer { lock.unlock() }; _value = newValue }
  }
}

struct HTTPRequest: Sendable {
  let method: String
  let path: String              // decoded, no query string
  let query: [String: String]
  let headers: [String: String] // lowercased keys
  let body: Data

  func pathComponent(after prefix: String) -> String? {
    guard path.hasPrefix(prefix) else { return nil }
    let rest = path.dropFirst(prefix.count)
    return rest.isEmpty ? nil : String(rest)
  }
}

struct HTTPResponse: Sendable {
  var status: Int = 200
  var headers: [String: String] = [:]
  var body: Data = Data()

  static func json(_ object: some Encodable, status: Int = 200) -> HTTPResponse {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = (try? encoder.encode(object)) ?? Data("{}".utf8)
    return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
  }

  static func text(_ string: String, status: Int = 200, contentType: String = "text/plain; charset=utf-8") -> HTTPResponse {
    HTTPResponse(status: status, headers: ["Content-Type": contentType], body: Data(string.utf8))
  }

  static func empty(status: Int) -> HTTPResponse { HTTPResponse(status: status) }
  static func notFound() -> HTTPResponse { text("Not found", status: 404) }
  static func badRequest(_ message: String = "Bad request") -> HTTPResponse { text(message, status: 400) }

  static func reason(for status: Int) -> String {
    switch status {
    case 200: return "OK"
    case 201: return "Created"
    case 204: return "No Content"
    case 206: return "Partial Content"
    case 400: return "Bad Request"
    case 404: return "Not Found"
    case 416: return "Range Not Satisfiable"
    case 500: return "Internal Server Error"
    default: return "OK"
    }
  }
}

final class LocalHTTPServer {
  typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

  private var listener: NWListener?
  private let queue = DispatchQueue(label: "com.omarmootamri.matter.localserver")
  private var handler: Handler?
  private(set) var port: UInt16 = 0

  /// Tries `preferredPort`, then a small range above it, in case something
  /// else on the machine already holds it. Blocks (briefly — binding a
  /// loopback port is near-instant) until the listener actually reaches
  /// `.ready`, so a caller that loads a URL right after this returns isn't
  /// racing the bind.
  @discardableResult
  func start(preferredPort: UInt16 = 8943, handler: @escaping Handler) throws -> UInt16 {
    self.handler = handler
    var lastError: Error?
    for candidate in preferredPort..<(preferredPort + 20) {
      guard let nwPort = NWEndpoint.Port(rawValue: candidate) else { continue }
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)
      params.allowLocalEndpointReuse = true
      do {
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
          self?.accept(connection)
        }

        let ready = DispatchSemaphore(value: 0)
        let bindError = Locked<Error?>(nil)
        listener.stateUpdateHandler = { state in
          switch state {
          case .ready: ready.signal()
          case .failed(let error): bindError.value = error; ready.signal()
          default: break
          }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 1.0)

        if let error = bindError.value {
          listener.cancel()
          lastError = error
          continue
        }

        // Steady state: just log — the semaphore above already fired.
        listener.stateUpdateHandler = { state in
          if case let .failed(error) = state {
            logger.error("Local server listener failed: \(error.localizedDescription, privacy: .public)")
          }
        }
        self.listener = listener
        self.port = candidate
        logger.info("Local server listening on 127.0.0.1:\(candidate, privacy: .public)")
        return candidate
      } catch {
        lastError = error
        continue
      }
    }
    throw lastError ?? URLError(.cannotConnectToHost)
  }

  func stop() {
    listener?.cancel()
    listener = nil
  }

  private func accept(_ connection: NWConnection) {
    connection.start(queue: queue)
    readRequest(connection: connection, buffer: Data())
  }

  private func readRequest(connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
      guard let self else { return }
      var buffer = buffer
      if let data, !data.isEmpty { buffer.append(data) }

      if let request = Self.parse(buffer) {
        guard let handler = self.handler else {
          Self.send(.notFound(), on: connection)
          return
        }
        Task {
          let response = await handler(request)
          Self.send(response, on: connection)
        }
        return
      }

      if isComplete || error != nil {
        connection.cancel()
        return
      }
      self.readRequest(connection: connection, buffer: buffer)
    }
  }

  // MARK: - Parsing

  private static func parse(_ buffer: Data) -> HTTPRequest? {
    guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
    guard let headerText = String(data: buffer[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
    let lines = headerText.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let parts = requestLine.split(separator: " ")
    guard parts.count >= 2 else { return nil }
    let method = String(parts[0])
    let rawPath = String(parts[1])

    var headers: [String: String] = [:]
    for line in lines.dropFirst() where !line.isEmpty {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers[key] = value
    }

    let bodyStart = headerEnd.upperBound
    let expectedLength = headers["content-length"].flatMap(Int.init) ?? 0
    guard buffer.count - bodyStart >= expectedLength else { return nil } // wait for more
    let body = Data(buffer[bodyStart..<(bodyStart + expectedLength)])

    let (path, query) = splitQuery(rawPath)
    return HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
  }

  private static func splitQuery(_ rawPath: String) -> (String, [String: String]) {
    guard let qIndex = rawPath.firstIndex(of: "?") else {
      return (rawPath.removingPercentEncoding ?? rawPath, [:])
    }
    let path = String(rawPath[..<qIndex])
    var query: [String: String] = [:]
    for pair in rawPath[rawPath.index(after: qIndex)...].split(separator: "&") {
      let kv = pair.split(separator: "=", maxSplits: 1)
      guard let key = kv.first else { continue }
      let value = kv.count > 1 ? String(kv[1]) : ""
      query[String(key).removingPercentEncoding ?? String(key)] = value.removingPercentEncoding ?? value
    }
    return (path.removingPercentEncoding ?? path, query)
  }

  // MARK: - Sending

  private static func send(_ response: HTTPResponse, on connection: NWConnection) {
    var headers = response.headers
    headers["Content-Length"] = "\(response.body.count)"
    headers["Connection"] = "close"
    var head = "HTTP/1.1 \(response.status) \(HTTPResponse.reason(for: response.status))\r\n"
    for (key, value) in headers { head += "\(key): \(value)\r\n" }
    head += "\r\n"
    var data = Data(head.utf8)
    data.append(response.body)
    connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
  }
}
