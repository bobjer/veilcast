import CoreVideo
import Foundation

// Render four synchronized face crops for the two pilot sources.
// Use a separate tracker per mode and compare the entire "off" frame byte for byte.
@main
struct GazeModes {
  static func main() throws {
    guard CommandLine.arguments.count == 2, ["johnny", "akiyo"].contains(CommandLine.arguments[1])
    else { throw Failure.message("Expected johnny or akiyo") }
    let johnny = CommandLine.arguments[1] == "johnny"
    let x = johnny ? 432 : 456
    let y = johnny ? 12 : 98
    let modes: [GazeMode] = [.off, .camera, .call, .reading]
    let engines = modes.map { _ in Picture() }
    let row = 1280 * 4
    let side = 384
    var input: CVPixelBuffer?
    guard
      CVPixelBufferCreate(
        nil, 1280, 720, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &input) == kCVReturnSuccess,
      let input
    else { throw Failure.message("Missing input buffer") }
    var restored = [Int]()
    for frame in 0..<90 {
      try autoreleasepool {
        var raw = Data()
        while raw.count < row * 720 {
          guard let next = try FileHandle.standardInput.read(upToCount: row * 720 - raw.count),
            !next.isEmpty
          else { throw Failure.message("Need 90 frames") }
          raw.append(next)
        }
        guard CVPixelBufferLockBaseAddress(input, []) == kCVReturnSuccess
        else { throw Failure.message("Cannot lock input") }
        let stride = CVPixelBufferGetBytesPerRow(input)
        let base = CVPixelBufferGetBaseAddress(input)!
        raw.withUnsafeBytes { pixels in
          for line in 0..<720 {
            memcpy(
              base.advanced(by: line * stride), pixels.baseAddress!.advanced(by: line * row), row)
          }
        }
        CVPixelBufferUnlockBaseAddress(input, [])
        var result = Data(count: 4 * side * side * modes.count)
        for (index, mode) in modes.enumerated() {
          let config = Settings(eyes: 0, shoulders: 0, gaze: 1, gazeMode: mode, seed: 89)
          let pixels = try engines[index].process(input, time: Double(frame) / 30, config: config)
            .pixels
          if engines[index].callEyeWeight > 0 {
            precondition(mode == .call)
            restored.append(frame)
          }
          guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess
          else { throw Failure.message("Cannot lock result") }
          defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
          let start = CVPixelBufferGetBaseAddress(pixels)!
          let rb = CVPixelBufferGetBytesPerRow(pixels)
          if mode == .off {
            raw.withUnsafeBytes { original in
              for i in 0..<720 {
                precondition(
                  memcmp(
                    start.advanced(by: i * rb), original.baseAddress!.advanced(by: i * row), row)
                    == 0)
              }
            }
          }
          result.withUnsafeMutableBytes { bytes in
            for line in 0..<side {
              memcpy(
                bytes.baseAddress!.advanced(by: 4 * side * (line * modes.count + index)),
                start.advanced(by: rb * (y + line) + x * 4), 4 * side)
            }
          }
        }
        try FileHandle.standardOutput.write(contentsOf: result)
      }
    }
    FileHandle.standardError.write(Data("Restored eyes on \(restored.count)/90 frames \(restored)\n".utf8))
  }
}
