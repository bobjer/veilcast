import AVFoundation
import CoreAudio

let sampleRate = 48000
let pcmSettings: [String: Any] = [
  AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
  AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
  AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
]

struct Sound {
  var samples: [Float]
  init(silence frames: Int) { samples = Array(repeating: 0, count: frames) }
  init(capture: CMSampleBuffer) throws {
    guard let desc = capture.formatDescription,
      let p = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
      p.pointee.mSampleRate == 48000, p.pointee.mChannelsPerFrame == 1,
      p.pointee.mFormatID == kAudioFormatLinearPCM, p.pointee.mBytesPerFrame == 4,
      p.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0,
      let block = capture.dataBuffer, block.dataLength == capture.numSamples * 4
    else {
      throw Failure.message("Нужен микрофон с преобразованием в 48 кГц, Float32")
    }
    self.init(silence: capture.numSamples)
    let status = samples.withUnsafeMutableBytes { bytes in
      CMBlockBufferCopyDataBytes(
        block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
    }
    if status != noErr { throw Failure.message("Ошибка аудиобуфера") }
  }
  mutating func process(_ t: Double, _ settings: Settings) {
    let n = UInt32(samples.count)
    if !settings.bypass { vc_audio(&samples, n, 1, 48000, t, settings.seed, settings.clicks) }
  }
  func sampleBuffer(_ pts: CMTime) throws -> CMSampleBuffer {
    var block: CMBlockBuffer?
    var result: CMSampleBuffer?
    var desc: CMAudioFormatDescription?
    let count = samples.count * 4
    var format = AudioStreamBasicDescription(
      mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
      mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    guard
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: count,
        blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count, flags: 0,
        blockBufferOut: &block) == noErr, let block,
      samples.withUnsafeBytes({
        CMBlockBufferReplaceDataBytes(
          with: $0.baseAddress!,
          blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
      }) == noErr,
      CMAudioFormatDescriptionCreate(
        allocator: nil, asbd: &format, layoutSize: 0, layout: nil,
        magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
        == noErr, let desc,
      CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block,
        formatDescription: desc, sampleCount: samples.count, presentationTimeStamp: pts,
        packetDescriptions: nil, sampleBufferOut: &result) == noErr, let result
    else {
      throw Failure.message("Не удалось упаковать аудио")
    }
    return result
  }
}

final class Movie {
  let writer: AVAssetWriter
  let video: AVAssetWriterInput, audio: AVAssetWriterInput
  let adapter: AVAssetWriterInputPixelBufferAdaptor
  let live: Bool
  private var first: CMTime?
  init(_ url: URL, width: Int, height: Int, live: Bool) throws {
    self.live = live
    writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    video = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: 8_000_000, AVVideoAllowFrameReorderingKey: false,
        ],
      ])
    audio = AVAssetWriterInput(
      mediaType: .audio,
      outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 128000,
      ])
    for stream in [video, audio] { stream.expectsMediaDataInRealTime = live }
    adapter = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: video, sourcePixelBufferAttributes: nil)
    guard writer.canAdd(audio), writer.canAdd(video) else {
      throw Failure.message("Нет кодека для записи")
    }
    writer.add(audio)
    writer.add(video)
    guard writer.startWriting() else { throw failure() }
  }
  private func failure() -> Error { writer.error ?? Failure.message("Ошибка записи MOV") }
  private func ready(_ input: AVAssetWriterInput, _ time: CMTime) throws -> Bool {
    if first == nil {
      first = time
      writer.startSession(atSourceTime: time)
    }
    guard let first, time >= first else { return false }
    let limit = Date().addingTimeInterval(3)
    while !input.isReadyForMoreMediaData {
      if writer.status != .writing || Date() >= limit { throw failure() }
      if live { return false }
      Thread.sleep(forTimeInterval: 0.002)
    }
    return true
  }
  func append(_ frame: Frame, _ t: CMTime) throws {
    if try ready(video, t), !adapter.append(frame.pixels, withPresentationTime: t) {
      throw failure()
    }
  }
  func append(_ sound: Sound, _ t: CMTime) throws {
    if try ready(audio, t), !audio.append(try sound.sampleBuffer(t)) { throw failure() }
  }
  func finish(_ reply: @escaping (Error?) -> Void) {
    guard first != nil else {
      writer.cancelWriting()
      reply(Failure.message("Запись не содержала кадров"))
      return
    }
    video.markAsFinished()
    audio.markAsFinished()
    writer.finishWriting { [self] in reply(writer.status == .completed ? nil : failure()) }
  }
}

// Hardware-free verification exercises the exact native pixel/audio adapters and MOV writer.
func renderDemo(_ url: URL, bypass: Bool) throws {
  let movie = try Movie(url, width: 1280, height: 720, live: false)
  let picture = Picture()
  var config = Settings()
  config.seed = 89
  config.bypass = bypass
  config.shoulders = 0.82
  config.clicks = 0.64
  config.eyes = 0.78
  let start = vc_first_glance(config.seed) - 2.0
  for i in 0..<180 {
    try autoreleasepool {
      let time = CMTime(value: CMTimeValue(i), timescale: 30)
      let t = start + time.seconds
      let f = try picture.process(nil, time: t, config: config)
      var s = Sound(silence: 1600)
      s.process(t, config)
      try movie.append(f, time)
      try movie.append(s, time)
    }
  }
  let done = DispatchSemaphore(value: 0)
  var failure: Error?
  movie.finish {
    failure = $0
    done.signal()
  }
  guard done.wait(timeout: .now() + 12) == .success else {
    throw Failure.message("Тайм-аут экспорта")
  }
  if let failure { throw failure }
}
