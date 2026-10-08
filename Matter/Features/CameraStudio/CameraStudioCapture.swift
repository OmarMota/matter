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
  /// Gaussian sigma at the 1080-px take.
  case blur(sigma: Double)
  case color(red: Double, green: Double, blue: Double)
  case image(URL)
  /// Plays on a loop, without sound, behind you.
  case video(URL)
}

/// A looping, muted video read frame by frame for the background.
nonisolated final class CameraStudioVideoBackground: @unchecked Sendable {
  private let player: AVPlayer
  private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
  ])
  private var observer: NSObjectProtocol?
  private let lock = NSLock()
  private var latest: CIImage?

  init(url: URL) {
    let item = AVPlayerItem(url: url)
    item.add(output)
    player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.actionAtItemEnd = .none
    observer = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [player] _ in
      player.seek(to: .zero)
      player.play()
    }
    player.play()
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    player.pause()
  }

  /// The frame showing now, or the last one while none is new.
  func currentFrame() -> CIImage? {
    let time = output.itemTime(forHostTime: CACurrentMediaTime())
    if output.hasNewPixelBuffer(forItemTime: time),
       let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
      let image = CIImage(cvPixelBuffer: buffer)
      lock.withLock { latest = image }
      return image
    }
    return lock.withLock { latest }
  }
}

nonisolated final class CameraStudioCapture: NSObject, @unchecked Sendable,
  AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate
{
  let previewLayer = AVSampleBufferDisplayLayer()

  /// Mic loudness about 20 times a second: `level` 0…1 on a −55…−5 dBFS
  /// scale (speech sits around the middle), `clipping` when the peak hits
  /// full scale.
  var onLevel: (@Sendable (_ level: Float, _ clipping: Bool) -> Void)?
  /// Frames per second actually arriving from the camera, once a second.
  var onFrameRate: (@Sendable (Int) -> Void)?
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
  private var backgroundVideo: CameraStudioVideoBackground?
  /// Green screen cube; nil cuts the person out with Vision instead.
  private var chromaCube: Data?
  /// The last cropped frame, before any background work, for picking the
  /// screen color.
  private var lastFramed: CIImage?
  private var pool: CVPixelBufferPool?
  private var poolSize: CGSize = .zero
  private var lastLevelTime = CFAbsoluteTimeGetCurrent()
  private var frameCount = 0
  private var frameCountStart = CFAbsoluteTimeGetCurrent()
  /// The previous frame's low-res mask, blended with the new one so the
  /// edge doesn't shimmer from frame to frame.
  private var smoothedMask: CVPixelBuffer?
  private var maskPool: CVPixelBufferPool?
  private var maskPoolSize: CGSize = .zero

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

  /// Key a green/blue screen instead of segmenting the person; nil goes
  /// back to the person cutout.
  func setChromaKey(_ key: CameraStudioChromaKey?) {
    let cube = key?.cubeData()
    lock.withLock { chromaCube = cube }
  }

  /// The average color around a point of the frame (0…1, origin top-left
  /// as seen in the unmirrored preview), sRGB.
  func sampleColor(at point: CGPoint, completion: @escaping @Sendable (Double, Double, Double) -> Void) {
    videoQueue.async { [self] in
      guard let frame = lock.withLock({ lastFramed }) else { return }
      let x = point.x * frame.extent.width, y = (1 - point.y) * frame.extent.height
      let average = CIFilter.areaAverage()
      average.inputImage = frame
      average.extent = CGRect(x: x - 8, y: y - 8, width: 16, height: 16).intersection(frame.extent)
      guard let output = average.outputImage else { return }
      var pixel = [UInt8](repeating: 0, count: 4)
      context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
      completion(Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
    }
  }

  func setBackground(_ background: CameraStudioBackground) {
    var resolved = background
    var image: CIImage?
    if case .image(let url) = background {
      image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
      if image == nil { resolved = .none }
    }
    let current = lock.withLock { self.background }
    var video = lock.withLock { backgroundVideo }
    if case .video(let url) = background {
      if current != background || video == nil { video = CameraStudioVideoBackground(url: url) }
    } else {
      video = nil
    }
    lock.withLock {
      self.background = resolved
      self.backgroundImage = image
      self.backgroundVideo = video
    }
    videoQueue.async { [self] in smoothedMask = nil }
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
    countFrame()
    let (format, background, backgroundImage, cube) = lock.withLock {
      (self.format, self.background, self.backgroundImage, self.chromaCube)
    }

    let image = compose(CIImage(cvPixelBuffer: source), format: format, background: background,
                        backgroundImage: backgroundImage, chromaCube: cube)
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
  private func compose(
    _ input: CIImage, format: CameraStudioFormat, background: CameraStudioBackground,
    backgroundImage: CIImage?, chromaCube: Data?
  ) -> CIImage {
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
    lock.withLock { lastFramed = framed }

    let fill: CIImage
    switch background {
    case .none:
      return framed
    case .blur(let sigma):
      fill = framed.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: framed.extent)
    case .color(let r, let g, let b):
      fill = CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: framed.extent)
    case .image:
      guard let backgroundImage else { return framed }
      fill = Self.aspectFill(backgroundImage, in: framed.extent)
    case .video:
      guard let frame = lock.withLock({ backgroundVideo })?.currentFrame() else { return framed }
      fill = Self.aspectFill(frame, in: framed.extent)
    }

    if let chromaCube {
      // Blur would only smear the screen itself; behind a keyed screen it
      // falls back to black (the state switches to the AI cutout for blur).
      var isBlur = false
      if case .blur = background { isBlur = true }
      let behind = isBlur ? CIImage(color: .black).cropped(to: framed.extent) : fill
      return CameraStudioChromaKey.apply(cube: chromaCube, to: framed).composited(over: behind)
    }

    guard let maskImage = personMask(for: framed) else { return framed }
    let blend = CIFilter.blendWithMask()
    blend.inputImage = framed
    blend.backgroundImage = fill
    blend.maskImage = maskImage
    return blend.outputImage ?? framed
  }

  /// `image` scaled to cover `extent`, centered, cropped to it.
  private static func aspectFill(_ image: CIImage, in extent: CGRect) -> CIImage {
    let s = max(extent.width / image.extent.width, extent.height / image.extent.height)
    let scaled = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
    return scaled.transformed(by: CGAffineTransform(
      translationX: (extent.width - scaled.extent.width) / 2 - scaled.extent.minX,
      y: (extent.height - scaled.extent.height) / 2 - scaled.extent.minY
    )).cropped(to: extent)
  }

  /// The person matte at full frame size.
  ///
  /// Vision's fast model gives a 384×512 matte that is soft and a little too
  /// big, so the old background shows as a halo. Three steps fix that:
  /// blend with the previous frame's matte (no shimmer), upsample it guided
  /// by the full-resolution frame so the edge snaps to the real contour of
  /// hair and shoulders, then tighten the soft band so what's left of the
  /// room around you drops out while the edge stays feathered.
  private func personMask(for framed: CIImage) -> CIImage? {
    let handler = VNImageRequestHandler(ciImage: framed, options: [:])
    guard (try? handler.perform([segmentation])) != nil, let raw = segmentation.results?.first?.pixelBuffer else {
      return nil
    }
    var small = CIImage(cvPixelBuffer: raw)
    if let previous = smoothedMask,
       CVPixelBufferGetWidth(previous) == CVPixelBufferGetWidth(raw),
       CVPixelBufferGetHeight(previous) == CVPixelBufferGetHeight(raw) {
      // Smooth only where the matte is steady: where it changed a lot you
      // are moving, and the old matte would trail behind as a smear.
      let current = small
      let earlier = CIImage(cvPixelBuffer: previous)
      let mix = CIFilter.dissolveTransition()
      mix.inputImage = earlier
      mix.targetImage = current
      mix.time = 0.65
      let change = CIFilter.differenceBlendMode()
      change.inputImage = current
      change.backgroundImage = earlier
      let gain = CIFilter.colorMatrix()
      gain.inputImage = change.outputImage
      gain.rVector = CIVector(x: 6, y: 0, z: 0, w: 0)
      gain.gVector = CIVector(x: 6, y: 0, z: 0, w: 0)
      gain.bVector = CIVector(x: 6, y: 0, z: 0, w: 0)
      let moving = gain.outputImage?.applyingFilter("CIColorClamp")
      let pick = CIFilter.blendWithMask()
      pick.inputImage = current
      pick.backgroundImage = mix.outputImage
      pick.maskImage = moving
      if let blended = pick.outputImage { small = blended.cropped(to: current.extent) }
    }
    if let stored = makeMaskBuffer(width: CVPixelBufferGetWidth(raw), height: CVPixelBufferGetHeight(raw)) {
      context.render(small, to: stored, bounds: small.extent, colorSpace: nil)
      smoothedMask = stored
      small = CIImage(cvPixelBuffer: stored)
    }

    let upsample = CIFilter.edgePreserveUpsample()
    upsample.inputImage = framed
    upsample.smallImage = small
    upsample.spatialSigma = 3
    upsample.lumaSigma = 0.15
    guard let full = upsample.outputImage?.cropped(to: framed.extent) else { return nil }

    // Map 0.3…0.75 to 0…1: the faint band outside the body goes, the edge
    // keeps a short soft ramp.
    let low: CGFloat = 0.3, high: CGFloat = 0.75, k = 1 / (high - low)
    let tighten = CIFilter.colorMatrix()
    tighten.inputImage = full
    tighten.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
    tighten.gVector = CIVector(x: k, y: 0, z: 0, w: 0)
    tighten.bVector = CIVector(x: k, y: 0, z: 0, w: 0)
    tighten.biasVector = CIVector(x: -low * k, y: -low * k, z: -low * k, w: 0)
    return tighten.outputImage?
      .applyingFilter("CIColorClamp")
      .clampedToExtent()
      .applyingGaussianBlur(sigma: 0.8)
      .cropped(to: framed.extent)
  }

  private func makeMaskBuffer(width: Int, height: Int) -> CVPixelBuffer? {
    let size = CGSize(width: width, height: height)
    if maskPool == nil || maskPoolSize != size {
      let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_OneComponent8,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
      ]
      var newPool: CVPixelBufferPool?
      CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &newPool)
      maskPool = newPool
      maskPoolSize = size
      smoothedMask = nil
    }
    guard let maskPool else { return nil }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, maskPool, &buffer)
    return buffer
  }

  private func countFrame() {
    frameCount += 1
    let now = CFAbsoluteTimeGetCurrent()
    if now - frameCountStart >= 1 {
      onFrameRate?(Int((Double(frameCount) / (now - frameCountStart)).rounded()))
      frameCount = 0
      frameCountStart = now
    }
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
    guard count > 0 else { return }
    var peak: Float = 0
    var sum: Float = 0
    pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
      for i in 0..<count {
        let v = abs(samples[i])
        peak = max(peak, v)
        sum += v * v
      }
    }
    let rms = (sum / Float(count)).squareRoot()
    let db = 20 * log10(max(rms, 1e-6))
    onLevel(min(1, max(0, (db + 55) / 50)), peak >= 0.98)
  }
}
