import AVFoundation
import CoreImage
import Vision

// A static fixture exercises the camera path without requiring camera access.
// No pixels are saved. Pass a single front-facing portrait including shoulders.
@main
struct VisionCheck {
  static func checkShoulderTrack() {
    let subject = CGRect(x: 0.35, y: 0.16, width: 0.24, height: 0.35)
    let a = CGPoint(x: 0.76, y: 0.68)
    let b = CGPoint(x: 0.21, y: 0.73)
    let missing: [CGPoint?] = [nil, nil]
    var track = ShoulderTrack()
    track.update(at: 0, face: subject, joints: [a, nil], contour: [CGPoint(x: 0.8, y: 0.72), b])
    precondition(track.points == [a, b] && track.fromContour == 2)
    let other = CGRect(x: 0.64, y: 0.13, width: 0.3, height: 0.38)
    precondition(track.selectFace(in: [other, subject], measuring: true) == 1)
    precondition(track.selectFace(in: [other], measuring: false) == nil)
    precondition(track.selectFace(in: [other], measuring: true) == 0)
    precondition(track.selectFace(in: [], measuring: true) == nil)
    track.update(at: 0.18, face: subject, joints: [nil, b], contour: missing)
    precondition(track.points == [a, b] && track.held == 1)
    track.update(at: 0.34, face: subject, joints: missing, contour: missing)
    precondition(track.held == 3)
    track.expire(at: 0.40)
    precondition(track.points == [nil, b] && track.held == 2)
    track.expire(at: 0.6)
    precondition(track.points == missing)
    for changed in [subject.offsetBy(dx: 0.32, dy: 0), nil] {
      track.update(at: 1, face: subject, joints: [a, b], contour: missing)
      track.update(at: 1.16, face: changed, joints: missing, contour: missing)
      precondition(track.points == missing)
    }
    track.update(at: 1, face: subject, joints: [a, b], contour: missing)
    track.expire(at: 0.25)
    precondition(track.points == missing)
    print("Shoulders: direct priority, one-sided tracking, expiry and subject changes passed")
  }

  // Use a tighter 16:9 crop of the same portrait. Withhold joints to exercise
  // silhouette detection independently of changes in the OS pose model.
  static func checkContour(_ image: CIImage, _ ctx: CIContext) throws {
    var storage: CVPixelBuffer?
    guard
      CVPixelBufferCreate(
        nil, 1280, 720, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &storage) == kCVReturnSuccess,
      let buf = storage
    else { throw Failure.message("Missing crop buffer") }
    let req = VNDetectFaceLandmarksRequest()
    let detector = ShoulderDetector()
    var raw = [Float](repeating: 0, count: 12)
    let scaled = image.transformed(
      by: CGAffineTransform(scaleX: 1280 / image.extent.width, y: 1280 / image.extent.height)
    )
    .transformed(by: CGAffineTransform(translationX: 0, y: -560))
    ctx.render(scaled, to: buf)
    try VNImageRequestHandler(cvPixelBuffer: buf, orientation: .up).perform([req])
    guard let b = req.results?.first?.boundingBox else {
      throw Failure.message("No face in 16:9 test crop")
    }
    let box = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
    detector.measure(buf, at: 0, people: [], face: box)
    let sample = detector.apply(to: &raw, at: 0, width: 1280, height: 720, faceVisible: true)
    guard sample.contour, !sample.direct, !sample.held, raw[8] > Float(box.maxX) * 1280,
      raw[10] > 0, raw[10] < Float(box.minX) * 1280,
      [raw[9], raw[11]].allSatisfy({ $0 > Float(box.maxY) * 720 && $0 < 720 })
    else {
      throw Failure.message("Expected two measured shoulders below the chin on the 16:9 crop")
    }
    var hidden = [Float](repeating: 0, count: 12)
    let absent = detector.apply(to: &hidden, at: 0.04, width: 1280, height: 720, faceVisible: false)
    precondition(
      !absent.contour && !absent.held && !absent.direct && hidden[8...].allSatisfy { $0 == 0 })
    let pipe = Picture()
    let crop = try pipe.process(buf, time: 0, config: Settings(bypass: true))
    guard crop.hasShoulders else { throw Failure.message("No shoulders in cropped camera path") }
    print(
      "16:9 crop: pose-only", crop.shoulderSample.firstPose, "tracked", crop.hasShoulders,
      "both silhouette edges verified")
    ctx.render(
      CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720)), to: buf)
    let empty = try pipe.process(buf, time: 0.2, config: Settings())
    guard !empty.hasShoulders else { throw Failure.message("Stale shoulders on empty frame") }
  }
  static func checkEffects() throws {
    var strip = ReflectionStrip()
    strip.update("L")
    let w = Int(strip.width)
    let h = Int(strip.height)
    precondition(w > 0 && h > 5)
    let top = strip.pixels.prefix(w * (h / 2)).filter { $0 > 127 }.count
    let bottom = strip.pixels.suffix(w * (h / 2)).filter { $0 > 127 }.count
    print("Upper/lower ink", top, bottom)
    guard bottom > top else { throw Failure.message("Inverted glyph mask") }
    strip.update("Привет 42")
    precondition(strip.pixels.contains { $0 > 128 })
    let cyrillic = strip.pixels
    strip.update("Hello 42")
    precondition(cyrillic != strip.pixels)
    strip.update("")
    precondition(strip.pixels.isEmpty && strip.width == 0)
    precondition(ReflectionStrip.line("A\nБ") == "A Б")
    precondition(ReflectionStrip.line(String(repeating: "Я", count: 160)).count == 128)
    let domain = "VeilCast.Check." + UUID().uuidString
    guard let prefs = UserDefaults(suiteName: domain) else {
      throw Failure.message("Missing test defaults")
    }
    defer { prefs.removePersistentDomain(forName: domain) }
    let fresh = Settings.restored(from: prefs)
    precondition(!fresh.friendly && fresh.reflectionText == ReflectionStrip.standard)
    let demo = Picture()
    func pixels(_ settings: Settings) throws -> Data {
      let frame = try demo.process(nil, time: 0.5, config: settings)
      let p = frame.pixels
      CVPixelBufferLockBaseAddress(p, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
      return Data(
        bytes: CVPixelBufferGetBaseAddress(p)!,
        count: CVPixelBufferGetBytesPerRow(p) * CVPixelBufferGetHeight(p))
    }
    precondition(fresh.gazeMode == .occasional)
    var look = Settings(eyes: 0, shoulders: 0, gaze: 1, gazeMode: .off, seed: 89)
    let original = try pixels(look)
    look.bypass = true
    let raw = try pixels(look)
    precondition(original == raw)
    look.bypass = false
    var outputs = Set<Data>()
    for mode in [GazeMode.off, .camera, .call, .reading] {
      look.gazeMode = mode
      outputs.insert(try pixels(look))
      look.saveChanges(from: Settings.restored(from: prefs), to: prefs)
      precondition(Settings.restored(from: prefs).gazeMode == mode)
    }
    precondition(outputs.count == 4)
    look.gazeMode = .off
    look.eyes = 1
    look.reflectionText = "Тест"
    let reflection = try pixels(look)
    precondition(reflection != raw)
    look.gazeMode = .reading
    look.gaze = 0
    let zero = try pixels(look)
    precondition(zero == reflection)
    look.height = 0.2
    look.saveChanges(from: Settings.restored(from: prefs), to: prefs)
    let modeSettings = Settings.restored(from: prefs)
    precondition(modeSettings.gaze == 0 && modeSettings.height == 0.2)
    fresh.saveChanges(from: modeSettings, to: prefs)
    precondition(Settings.restored(from: prefs).gazeMode == .occasional)
    print("Gaze presets, off, independent reflections and preferences passed")
    var custom = Settings(
      eyes: 1, shoulders: 0, gaze: 0, friendly: true, expression: 0.8,
      reflectionText: "Привет 42", seed: 89)
    custom.saveChanges(from: fresh, to: prefs)
    let saved = Settings.restored(from: prefs)
    precondition(
      saved.friendly && saved.expression == 0.8 && saved.reflectionText == custom.reflectionText)
    let withLetters = try pixels(custom)
    custom.reflectionText = ""
    custom.saveChanges(from: saved, to: prefs)
    precondition(Settings.restored(from: prefs).reflectionText == "")
    let empty = try pixels(custom)
    precondition(withLetters != empty)
    custom.friendly = false
    let neutral = try pixels(custom)
    precondition(neutral != empty)
    custom.friendly = true
    custom.expression = 0
    let disabled = try pixels(custom)
    precondition(disabled == neutral)
    custom.bypass = true
    custom.expression = 1
    let bypass = try pixels(custom)
    custom.friendly = false
    custom.reflectionText = "Изменено"
    let clean = try pixels(custom)
    precondition(bypass == clean)
    fresh.saveChanges(from: Settings.restored(from: prefs), to: prefs)
    let reset = Settings.restored(from: prefs)
    precondition(!reset.friendly && reset.reflectionText == ReflectionStrip.standard)
    print(
      "Local preferences, text orientation, Cyrillic, clear, expression, bypass and reset passed")
  }
  static func main() throws {
    try checkEffects()
    checkShoulderTrack()
    guard CommandLine.arguments.count == 2,
      let image = CIImage(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    else { throw Failure.message("Expected a local portrait") }
    let w = 1024
    let h = 1024
    var input: CVPixelBuffer?
    let opts: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
    guard
      CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, opts as CFDictionary, &input)
        == kCVReturnSuccess,
      let input
    else { throw Failure.message("Missing test buffer") }
    let ctx = CIContext()
    try checkContour(image, ctx)
    ctx.render(
      image.transformed(
        by: CGAffineTransform(
          scaleX: CGFloat(w) / image.extent.width,
          y: CGFloat(h) / image.extent.height)), to: input)
    var s = Settings()
    s.seed = 89
    var audio = Sound(silence: 48000 * 5)
    audio.process(0, s)
    guard let tap = audio.samples.firstIndex(where: { abs($0) > 0.003 }) else {
      throw Failure.message("Missing decoy")
    }
    let t = Double(tap) / 48000 + 0.095
    let copy = try Sound(capture: audio.sampleBuffer(.zero))
    precondition(copy.samples == audio.samples)
    let pipe = Picture()
    s.bypass = true
    let baseline = try pipe.process(input, time: t, config: s)
    let marks = baseline.marks
    print("Detected eyes:", baseline.hasEyes, "shoulders:", marks[8] > 0, marks[10] > 0)
    guard baseline.hasEyes && baseline.hasShoulders else {
      throw Failure.message("Missing landmarks")
    }
    func changes(_ frame: Frame, idx: Int, radius: Int) -> Int {
      let a = baseline.pixels
      let b = frame.pixels
      CVPixelBufferLockBaseAddress(a, .readOnly)
      CVPixelBufferLockBaseAddress(b, .readOnly)
      defer {
        CVPixelBufferUnlockBaseAddress(a, .readOnly)
        CVPixelBufferUnlockBaseAddress(b, .readOnly)
      }
      let x = Int(marks[idx])
      let y = Int(marks[idx + 1])
      let pa = CVPixelBufferGetBaseAddress(a)!.assumingMemoryBound(to: UInt8.self)
      let pb = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
      var count = 0
      for row in max(0, y - radius)..<min(h, y + radius) {
        for col in max(0, x - radius)..<min(w, x + radius) {
          let j = row * CVPixelBufferGetBytesPerRow(a) + col * 4
          let k = row * CVPixelBufferGetBytesPerRow(b) + col * 4
          if pa[j] != pb[k] || pa[j + 1] != pb[k + 1] || pa[j + 2] != pb[k + 2] { count += 1 }
        }
      }
      return count
    }
    s.bypass = false
    s.eyes = 0
    s.shoulders = 0
    let gaze = try pipe.process(input, time: t, config: s)
    s.gaze = 0
    s.eyes = 0.36
    s.shoulders = 0.38
    let rest = try pipe.process(input, time: t, config: s)
    let counts = [
      changes(gaze, idx: 0, radius: 26), changes(gaze, idx: 4, radius: 26),
      changes(rest, idx: 0, radius: 26), changes(rest, idx: 4, radius: 26),
      changes(rest, idx: 8, radius: 74) + changes(rest, idx: 10, radius: 74),
    ]
    print("Changed pixels gaze L/R, highlights L/R, shoulders:", counts)
    guard counts.min()! > 0 else { throw Failure.message("Missing pixel effect") }
  }
}
