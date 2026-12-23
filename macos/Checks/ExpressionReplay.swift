import CoreVideo
import Foundation
import Vision

// A/B diagnostic for single-person footage. Every output pair uses one source
// frame. Repeat landmark detection on both images, outside the live tracker.
@main
struct ExpressionReplay {
  static func geometry(_ image: CVPixelBuffer) throws -> [Double]? {
    let request = VNDetectFaceLandmarksRequest()
    try VNImageRequestHandler(cvPixelBuffer: image, orientation: .up).perform([request])
    guard let face = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }),
      let values = ExpressionTrack.measure(face, size: CGSize(width: 1280, height: 720))
    else { return nil }
    return values.map(Double.init)
  }

  static func metrics(_ f: [Double]) -> [Double] {
    let angle = atan2(f[5] - f[1], f[4] - f[0])
    let eyeDistance = hypot(f[4] - f[0], f[5] - f[1])
    let width = max(1, hypot(f[14] - f[12], f[15] - f[13]))
    func up(_ i: Int, _ origin: Int) -> Double {
      (f[origin + 1] - f[i + 1]) * cos(angle) - (f[origin] - f[i]) * sin(angle)
    }
    let l = up(12, 16)
    let r = up(14, 16)
    return [
      (l + r) / (2 * width), abs(l - r) / width, (up(8, 0) + up(10, 4)) / (2 * eyeDistance),
      (f[3] / max(1, f[2]) + f[7] / max(1, f[6])) / 2, f[18] / width,
    ]
  }

  static func main() throws {
    let width = 1280
    let height = 720
    let row = width * 4
    let engine = Picture()
    let gaze = CommandLine.arguments.last == "--gaze"
    let config = Settings(
      eyes: 0, shoulders: 0, gaze: gaze ? 1 : 0, friendly: !gaze, expression: 1, seed: 89)
    let start = gaze ? vc_first_glance(config.seed) - 3 : 0
    var n = 0
    var buffer: CVPixelBuffer?
    guard
      CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) == kCVReturnSuccess,
      let buffer
    else { throw Failure.message("Pixel allocation failed") }
    guard CommandLine.arguments.count == (gaze ? 3 : 2),
      FileManager.default.createFile(atPath: CommandLine.arguments[1], contents: nil)
    else { throw Failure.message("Supply an output CSV path") }
    let csv = try FileHandle(forWritingTo: URL(fileURLWithPath: CommandLine.arguments[1]))
    let labels = ["corners", "asymmetry", "brow", "aperture", "opening"]
    let columns =
      ["frame", "changed", "eye_pixels_changed", "lip_center_pixels_changed"]
      + ["control", "augmented"].flatMap { condition in labels.map { condition + "_" + $0 } }
    try csv.write(contentsOf: Data((columns.joined(separator: ",") + "\n").utf8))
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

      let source = try geometry(buffer)
      let frame = try engine.process(buffer, time: start + Double(n) / 30, config: config)
      let result = frame.pixels
      let output = try geometry(result)
      guard CVPixelBufferLockBaseAddress(result, .readOnly) == kCVReturnSuccess
      else { throw Failure.message("Cannot lock output buffer") }
      defer { CVPixelBufferUnlockBaseAddress(result, .readOnly) }
      let outBase = CVPixelBufferGetBaseAddress(result)!
      let outStride = CVPixelBufferGetBytesPerRow(result)
      var pair = Data(count: 2 * row * height)
      var changed = 0
      var eye = 0
      var lip = 0
      pair.withUnsafeMutableBytes { bytes in
        data.withUnsafeBytes { original in
          for y in 0..<height {
            let dst = bytes.baseAddress!.advanced(by: y * row * 2)
            let a = original.baseAddress!.advanced(by: y * row)
            let b = outBase.advanced(by: y * outStride)
            memcpy(dst, a, row)
            memcpy(dst.advanced(by: row), b, row)
            if memcmp(a, b, row) == 0 { continue }
            let left = a.assumingMemoryBound(to: UInt32.self)
            let right = b.assumingMemoryBound(to: UInt32.self)
            for x in 0..<width where left[x] != right[x] {
              changed += 1
              guard let f = source else { continue }
              for i in [0, 4]
              where abs(Double(x) - f[i]) < 0.45 * f[i + 2]
                && abs(Double(y) - f[i + 1]) < 0.45 * f[i + 3]
              { eye += 1 }
              if abs(Double(x) - f[16]) <= 1 && abs(Double(y) - f[17]) <= 1 { lip += 1 }
            }
          }
        }
      }
      let fields = [source, output].flatMap { values in
        values.map { metrics($0).map { String(format: "%.6f", $0) } }
          ?? Array(repeating: "", count: 5)
      }
      let line = ([n, changed, eye, lip].map(String.init) + fields).joined(separator: ",") + "\n"
      try csv.write(contentsOf: Data(line.utf8))
      try FileHandle.standardOutput.write(contentsOf: pair)
      n += 1
      return true
    }) {}
    guard n > 0 else { throw Failure.message("Empty input") }
  }
}
