import CoreVideo
import Foundation

// ffmpeg supplies a fixed 720p / 30 FPS stream through stdin. No camera, files or audio output.
@main
struct ShoulderReplay {
  struct Stats {
    var frames = 0
    var misses = 0
    var gap = 0
    var longestGap = 0
    var transitions = 0
    var previous: Bool?
    mutating func add(_ present: Bool) {
      frames += 1
      if let previous, previous != present { transitions += 1 }
      previous = present
      if !present { misses += 1 }
      gap = present ? 0 : gap + 1
      longestGap = max(longestGap, gap)
    }
    var summary: String {
      "\(frames-misses)/\(frames), switches=\(transitions), maxGap=\(longestGap)"
    }
  }

  static func main() throws {
    let width = 1280
    let height = 720
    let row = width * 4
    var previousPoints = [Float]()
    var changes = [Float]()
    var buffer: CVPixelBuffer?
    guard
      CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) == kCVReturnSuccess,
      let buffer
    else { throw Failure.message("Pixel allocation failed") }
    let engine = Picture()
    let config = Settings(seed: 89)
    var baseline = Stats()
    var tracked = Stats()
    var both = 0
    var pose = 0
    var contour = 0
    var heldOnly = 0
    var eyes = 0
    let input = FileHandle.standardInput
    while try autoreleasepool(invoking: { () throws -> Bool in
      var data = Data()
      while data.count < row * height {
        guard let part = try input.read(upToCount: row * height - data.count), !part.isEmpty else {
          if !data.isEmpty { throw Failure.message("Truncated raw frame") }
          return false
        }
        data.append(part)
      }
      guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
        throw Failure.message("Cannot lock camera buffer")
      }
      let base = CVPixelBufferGetBaseAddress(buffer)!
      let stride = CVPixelBufferGetBytesPerRow(buffer)
      data.withUnsafeBytes { bytes in
        for line in 0..<height {
          memcpy(base.advanced(by: line * stride), bytes.baseAddress!.advanced(by: line * row), row)
        }
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      let frame = try engine.process(buffer, time: Double(tracked.frames) / 30, config: config)
      let sample = frame.shoulderSample
      let points = Array(frame.marks[8..<12])
      if points.allSatisfy({$0 > 0}), previousPoints.count == 4 {
        for i in [0,2] {
          changes.append(hypot(points[i]-previousPoints[i],points[i+1]-previousPoints[i+1]))
        }
      }
      previousPoints = points.allSatisfy({$0 > 0}) ? points : []
      baseline.add(sample.firstPose)
      tracked.add(frame.hasShoulders)
      if frame.hasEyes { eyes += 1 }
      if frame.marks[8] > 0 && frame.marks[10] > 0 { both += 1 }
      if sample.direct { pose += 1 }
      if sample.contour { contour += 1 }
      if sample.held && !sample.contour && !sample.direct { heldOnly += 1 }
      for i in [8, 10] where frame.marks[i] != 0 {
        guard
          (0..<Float(width)).contains(frame.marks[i])
            && (0..<Float(height)).contains(frame.marks[i + 1])
        else { throw Failure.message("Shoulder outside frame") }
      }
      return true
    }) {}
    guard tracked.frames > 0 else { throw Failure.message("Empty stream") }
    changes.sort()
    if !changes.isEmpty { print("shoulder step px p50=\(changes[changes.count/2]) p95=\(changes[changes.count*95/100])") }
    print(
      "baseline=\(baseline.summary) tracked=\(tracked.summary) both=\(both) pose=\(pose) contour=\(contour) heldOnly=\(heldOnly) eyes=\(eyes)"
    )
  }
}
