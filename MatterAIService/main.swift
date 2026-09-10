//
//  main.swift
//  MatterAIService
//
//  CreativeAIAnnotationService — the XPC worker that owns the local
//  vision-language model. Runs on demand, loads the model on first request,
//  and can drop it when idle (§19). The Matter app links neither MLX nor the
//  model; it only sends strings over the connection defined in
//  CreativeAIAnnotationProtocol.
//

import Foundation

let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
