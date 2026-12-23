import AVFoundation
import CoreImage
import Foundation
import Vision

// Diagnostic adapter for a browser that has USB access but cannot select a CMIO extension.
// Length-prefixed local pipes only. Never write media to the file system.
@main
struct USBCall {
  static func read(_ count: Int) throws -> Data? {
    var result = Data()
    while result.count < count {
      guard let part = try FileHandle.standardInput.read(upToCount: count - result.count),
        !part.isEmpty
      else { return nil }
      result.append(part)
    }
    return result
  }
  static func main() throws {
    let mode = CommandLine.arguments.last
    guard mode == "--video" || mode == "--audio", isatty(STDOUT_FILENO) == 0 else { exit(2) }
    let context = CIContext(options: [.cacheIntermediates: false])
    let config = Settings(seed: 89)
    let engine = Picture()
    let audio = mode == "--audio" ? try Playback(loopback: true) : nil
    var buffer: CVPixelBuffer?
    var width = 0
    var height = 0
    var count = 0
    var checks = 0
    var faces = 0
    var pairs = 0
    var errors = 0
    let probe = VNDetectFaceLandmarksRequest()
    var eyes = 0
    var shoulders = 0
    var changes = 0
    var micPeak: Float = 0
    defer {
      if audio == nil {
        fputs(
          "VeilCast input=\(width)x\(height) checks=\(checks) faces=\(faces) pupilPairs=\(pairs) probeErrors=\(errors) frames=\(count) eyes=\(eyes) shoulders=\(shoulders)\n",
          stderr)
      } else {
        fputs(
          "VeilCast chunks=\(count) peakBeforeMix=\(micPeak) changedChunks=\(changes)\n", stderr)
      }
    }
    while let header = try read(12) {
      let size = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
      let time = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Double.self) }
      guard size > 0, size < 8_000_000, time.isFinite, let data = try read(size) else {
        throw Failure.message("Invalid input")
      }
      let payload: Data = try autoreleasepool {
        if let audio {
          guard size % 4 == 0 else { throw Failure.message("Invalid PCM") }
          var sound = Sound(silence: size / 4)
          _ = sound.samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
          let original = sound.samples
          micPeak = max(micPeak, original.reduce(Float.zero) { max($0, abs($1)) })
          sound.process(time, config)
          if sound.samples != original { changes += 1 }
          try audio.play(sound)
          return Data([1])
        }
        guard let image = CIImage(data: data), image.extent.width <= 1920,
          image.extent.height <= 1080
        else { throw Failure.message("Invalid JPEG") }
        if width != Int(image.extent.width) || height != Int(image.extent.height) {
          width = Int(image.extent.width)
          height = Int(image.extent.height)
          let opts: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
          guard
            CVPixelBufferCreate(
              nil, width, height, kCVPixelFormatType_32BGRA, opts as CFDictionary, &buffer)
              == kCVReturnSuccess
          else { throw Failure.message("Video buffer") }
        }
        guard let buffer else { throw Failure.message("Missing pixels") }
        context.render(image, to: buffer)
        // Sample before processing so absence of face landmarks can be distinguished
        // from rejection of a measurement by the tracker.
        if count % 6 == 0 {
          checks += 1
          do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([probe])
            if let subject = probe.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width })
            {
              faces += 1
              if let points = subject.landmarks, (points.leftPupil?.pointCount ?? 0) > 0,
                (points.rightPupil?.pointCount ?? 0) > 0
              {
                pairs += 1
              }
            }
          } catch { errors += 1 }
        }
        let frame = try engine.process(buffer, time: time, config: config)
        if frame.hasEyes { eyes += 1 }
        if frame.hasShoulders { shoulders += 1 }
        guard
          let jpeg = context.jpegRepresentation(
            of: CIImage(cvPixelBuffer: frame.pixels),
            colorSpace: CGColorSpaceCreateDeviceRGB(), options: [:])
        else { throw Failure.message("JPEG encoding") }
        return jpeg
      }
      count += 1
      var n = UInt32(payload.count)
      var reply = Data(bytes: &n, count: 4)
      reply.append(payload)
      try FileHandle.standardOutput.write(contentsOf: reply)
    }
  }
}
