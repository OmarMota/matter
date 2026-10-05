//
//  CameraStudioCapture.swift
//  Matter
//
//  Camera + microphone → one processed frame stream. Every frame is cropped
//  to the chosen format, optionally gets its background replaced (Vision
//  person segmentation), then goes both to the preview layer and, while
//  recording, to an AVAssetWriter. The preview is the take.
//

@preconcurrency import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

nonisolated enum CameraStudioBackground: Equatable, Sendable {
  case none
  case blur
  case color(red: Double, green: Double, blue: Double)
  case image(URL)
}

nonisolated final class CameraStudioCapture: NSObject, @unchecked Sendable,
  AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate
{
  let previewLayer = AVSampleBufferDisplayLayer()

  /// Mic peak level 0…1, sampled about 20 times a second.
  var onLevel: (@Sendable (Float) -> Void)?
  /// The camera disappeared or failed; the message is shown in the window.
  var onError: (@Sendable (String) -> Void)?

  private let session = AVCaptureSession()
  private let sessionQueue = DispatchQueue(label: "com.omarmootamri.matter.camerastudio.session")
  private let videoQueue = DispatchQueue(label: "com.omarmootamri.matter.camerastudio.video", qos: .userInteractive)
  private let audioQueue = DispatchQueue(label: "com.omarmootamri.matter.camerastudio.audio", qos: .userInitiated)
  private let videoOutput = AVCaptureVideoDataOutput()
  private let audioOutput = AVCaptureAudioDataOutput()
  private var videoInput: AVCaptureDeviceInput?
  private var audioInput: AVCaptureDeviceInput?

  private let context = CIContext(options: [.cacheIntermediates: false])
  private let segmentation: VNGeneratePersonSegmentationRequest = {
    let request = VNGeneratePersonSegmentationRequest()
    request.qualityLevel = .balanced
    request.outputPixelFormat = kCVPixelFormatType_OneComponent8
    return request
  }()

  // Video-queue state, guarded by `lock` where the main thread writes it.
  private let lock = NSLock()
  private var format: CameraStudioFormat = .portrait
  private var background: CameraStudioBackground = .none
  private var backgroundImage: CIImage?
  private var pool: CVPixelBufferPool?
  private var poolSize: CGSize = .zero
  private var lastLevelTime = CFAbsoluteTimeGetCurrent()

  // Writer state (video queue for video, audio queue for audio, lock between).
  private var writer: AVAssetWriter?
  private var writerVideo: AVAssetWriterInput?
  private var writerAudio: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
  private var wantsRecording = false
  private var sessionStarted = false
  private var firstTime: CMTime = .invalid
  private var lastTime: CMTime = .invalid

  override init() {
    super.init()
    previewLayer.videoGravity = .resizeAspect
    videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    videoOutput.alwaysDiscardsLateVideoFrames = true
    videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
    audioOutput.audioSettings = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: 48_000,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsNonInterleaved: false,
    ]
    audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
  }

  // MARK: - Configuration

  func start(camera: AVCaptureDevice?, microphone: AVCaptureDevice?) {
    sessionQueue.async { [self] in
      session.beginConfiguration()
      replaceInput(&videoInput, with: camera)
      replaceInput(&audioInput, with: microphone)
      if session.outputs.isEmpty {
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
      }
      if let camera { Self.selectBestFormat(camera) }
      session.commitConfiguration()
      if !session.isRunning { session.startRunning() }
      if camera == nil { onError?("No camera found. Connect one or allow camera access in System Settings.") }
    }
  }

  func stop() {
    sessionQueue.async { [self] in
      if session.isRunning { session.stopRunning() }
    }
  }

  func setFormat(_ format: CameraStudioFormat) {
    lock.withLock { self.format = format }
  }

  func setBackground(_ background: CameraStudioBackground) {
    var resolved = background
    var image: CIImage?
    if case .image(let url) = background {
      image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
      if image == nil { resolved = .none }
    }
    lock.withLock {
      self.background = resolved
      self.backgroundImage = image
    }
  }

  private func replaceInput(_ current: inout AVCaptureDeviceInput?, with device: AVCaptureDevice?) {
    if let current, current.device.uniqueID == device?.uniqueID { return }
    if let existing = current { session.removeInput(existing) }
    current = nil
    guard let device else { return }
    do {
      let input = try AVCaptureDeviceInput(device: device)
      if session.canAddInput(input) {
        session.addInput(input)
        current = input
      }
    } catch {
      onError?("Couldn't open \(device.localizedName): \(error.localizedDescription)")
    }
  }

  /// The largest format up to 4K that does 30 fps, so a 9:16 crop of a 16:9
  /// sensor still has enough pixels.
  private static func selectBestFormat(_ device: AVCaptureDevice) {
    let candidates = device.formats.filter { format in
      let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
      return d.width <= 3840 && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 29.9 }
    }
    guard let best = candidates.max(by: {
      let a = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
      let b = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
      return Int(a.width) * Int(a.height) < Int(b.width) * Int(b.height)
    }) else { return }
    do {
      try device.lockForConfiguration()
      device.activeFormat = best
      if best.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
      }
      device.unlockForConfiguration()
    } catch {}
  }

  // MARK: - Recording

  /// Starts writing at the next frame. Throws if the file can't be created.
  func startRecording(to url: URL) throws {
    try? FileManager.default.removeItem(at: url)
    let size = lock.withLock { format.size }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: Int(size.width),
      AVVideoHeightKey: Int(size.height),
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 16_000_000,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoExpectedSourceFrameRateKey: 30,
      ],
    ])
    video.expectsMediaDataInRealTime = true
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: 48_000,
      AVNumberOfChannelsKey: 1,
      AVEncoderBitRateKey: 192_000,
    ])
    audio.expectsMediaDataInRealTime = true
    guard writer.canAdd(video), writer.canAdd(audio) else { throw CocoaError(.fileWriteUnknown) }
    writer.add(video)
    writer.add(audio)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }

    lock.withLock {
      self.writer = writer
      self.writerVideo = video
      self.writerAudio = audio
      self.adaptor = adaptor
      self.sessionStarted = false
      self.firstTime = .invalid
      self.lastTime = .invalid
      self.wantsRecording = true
    }
  }

  /// Finishes the file; `completion` gets the duration in seconds, or nil if
  /// nothing was written.
  func stopRecording(cancel: Bool = false, completion: @escaping @Sendable (Double?) -> Void) {
    let (writer, video, audio, started, first, last) = lock.withLock { () -> (AVAssetWriter?, AVAssetWriterInput?, AVAssetWriterInput?, Bool, CMTime, CMTime) in
      wantsRecording = false
      defer {
        self.writer = nil; writerVideo = nil; writerAudio = nil; adaptor = nil
      }
      return (self.writer, writerVideo, writerAudio, sessionStarted, firstTime, lastTime)
    }
    guard let writer else { completion(nil); return }
    guard started, !cancel else {
      writer.cancelWriting()
      try? FileManager.default.removeItem(at: writer.outputURL)
      completion(nil)
      return
    }
    video?.markAsFinished()
    audio?.markAsFinished()
    writer.endSession(atSourceTime: last)
    writer.finishWriting {
      let ok = writer.status == .completed
      completion(ok ? CMTimeSubtract(last, first).seconds : nil)
    }
  }

  // MARK: - Frames

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    if output === audioOutput {
      handleAudio(sampleBuffer)
    } else {
      handleVideo(sampleBuffer)
    }
  }

  private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
    guard let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    let (format, background, backgroundImage) = lock.withLock { (self.format, self.background, self.backgroundImage) }

    let image = compose(CIImage(cvPixelBuffer: source), format: format, background: background, backgroundImage: backgroundImage)
    guard let output = makeBuffer(size: format.size) else { return }
    context.render(image, to: output, bounds: CGRect(origin: .zero, size: format.size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))

    enqueuePreview(output, time: time)

    lock.withLock {
      guard wantsRecording, let writer, let writerVideo, let adaptor, writer.status == .writing else { return }
      // A take must be one size; a format change mid-take is ignored until the next one.
      guard CGFloat(writerVideo.outputSettings?[AVVideoWidthKey] as? Int ?? 0) == format.size.width else { return }
      if !sessionStarted {
        writer.startSession(atSourceTime: time)
        sessionStarted = true
        firstTime = time
      }
      if writerVideo.isReadyForMoreMediaData, adaptor.append(output, withPresentationTime: time) {
        lastTime = time
      }
    }
  }

  private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
    reportLevel(sampleBuffer)
    lock.withLock {
      guard wantsRecording, sessionStarted, let writerAudio, writerAudio.isReadyForMoreMediaData,
            CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= firstTime else { return }
      writerAudio.append(sampleBuffer)
    }
  }

  /// Crop to the format's aspect (centered), scale to its size, then the
  /// background.
  private func compose(_ input: CIImage, format: CameraStudioFormat, background: CameraStudioBackground, backgroundImage: CIImage?) -> CIImage {
    let extent = input.extent
    var crop = extent
    if extent.width / extent.height > format.aspect {
      crop.size.width = extent.height * format.aspect
      crop.origin.x = extent.midX - crop.width / 2
    } else {
      crop.size.height = extent.width / format.aspect
      crop.origin.y = extent.midY - crop.height / 2
    }
    let scale = format.size.width / crop.width
    let framed = input.cropped(to: crop)
      .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY).concatenating(CGAffineTransform(scaleX: scale, y: scale)))
      .cropped(to: CGRect(origin: .zero, size: format.size))

    let fill: CIImage
    switch background {
    case .none:
      return framed
    case .blur:
      fill = framed.clampedToExtent().applyingGaussianBlur(sigma: 28).cropped(to: framed.extent)
    case .color(let r, let g, let b):
      fill = CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: framed.extent)
    case .image:
      guard let backgroundImage else { return framed }
      let s = max(framed.extent.width / backgroundImage.extent.width, framed.extent.height / backgroundImage.extent.height)
      let scaled = backgroundImage.transformed(by: CGAffineTransform(scaleX: s, y: s))
      fill = scaled.transformed(by: CGAffineTransform(
        translationX: (framed.extent.width - scaled.extent.width) / 2 - scaled.extent.minX,
        y: (framed.extent.height - scaled.extent.height) / 2 - scaled.extent.minY
      )).cropped(to: framed.extent)
    }

    let handler = VNImageRequestHandler(ciImage: framed, options: [:])
    guard (try? handler.perform([segmentation])) != nil, let mask = segmentation.results?.first?.pixelBuffer else {
      return framed
    }
    var maskImage = CIImage(cvPixelBuffer: mask)
    maskImage = maskImage.transformed(by: CGAffineTransform(
      scaleX: framed.extent.width / maskImage.extent.width,
      y: framed.extent.height / maskImage.extent.height
    ))
    // Soften the cut so hair and shoulders don't look clipped.
    maskImage = maskImage.clampedToExtent().applyingGaussianBlur(sigma: 2).cropped(to: framed.extent)

    let blend = CIFilter.blendWithMask()
    blend.inputImage = framed
    blend.backgroundImage = fill
    blend.maskImage = maskImage
    return blend.outputImage ?? framed
  }

  private func makeBuffer(size: CGSize) -> CVPixelBuffer? {
    if pool == nil || poolSize != size {
      let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width),
        kCVPixelBufferHeightKey as String: Int(size.height),
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
      ]
      var newPool: CVPixelBufferPool?
      CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &newPool)
      pool = newPool
      poolSize = size
    }
    guard let pool else { return nil }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
    return buffer
  }

  private func enqueuePreview(_ buffer: CVPixelBuffer, time: CMTime) {
    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &description)
    guard let description else { return }
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(
      allocator: nil, imageBuffer: buffer, formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample)
    guard let sample else { return }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
       CFArrayGetCount(attachments) > 0 {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(dict,
                           Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                           Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    if previewLayer.status == .failed { previewLayer.flush() }
    previewLayer.enqueue(sample)
  }

  private func reportLevel(_ sampleBuffer: CMSampleBuffer) {
    let now = CFAbsoluteTimeGetCurrent()
    guard now - lastLevelTime > 0.05, let onLevel, let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
    lastLevelTime = now
    var length = 0
    var pointer: UnsafeMutablePointer<CChar>?
    guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
          let pointer else { return }
    let count = length / MemoryLayout<Float>.size
    let peak = pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
      (0..<count).reduce(Float(0)) { max($0, abs(samples[$1])) }
    }
    onLevel(min(1, peak))
  }
}
