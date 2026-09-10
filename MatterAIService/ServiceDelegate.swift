//
//  ServiceDelegate.swift
//  MatterAIService
//

import Foundation

final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
  private let service = AnnotationService()

  func listener(
    _ listener: NSXPCListener,
    shouldAcceptNewConnection newConnection: NSXPCConnection
  ) -> Bool {
    newConnection.exportedInterface = NSXPCInterface(with: CreativeAIAnnotationProtocol.self)
    newConnection.exportedObject = service
    newConnection.resume()
    return true
  }
}
