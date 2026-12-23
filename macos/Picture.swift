import AVFoundation
import CoreImage
import Vision

// Raw values are shared with vc_gaze_mode in veilcast.h.
enum GazeMode: UInt32, CaseIterable {
  case off = 0
  case occasional = 1
  case camera = 2
  case call = 3
  case reading = 4

  var label: String {
    switch self {
    case .off: return "Выключено"
    case .occasional: return "В камеру с паузами"
    case .camera: return "Прямо в камеру"
    case .call: return "Видео звонка"
    case .reading: return "Чтение с экрана"
    }
  }

  var hint: String {
    switch self {
    case .off: return "Сохраняется твой взгляд. Блики настраиваются отдельно."
    case .occasional: return "Взгляд в сторону раз в 1–2 минуты с возвратом к камере."
    case .camera: return "Постоянное направление в камеру без отвода глаз."
    case .call: return "Взгляд на лицо собеседника чуть сбоку и ниже камеры."
    case .reading: return "Глаза идут слева направо и возвращаются к началу строки."
    }
  }
}

struct Settings {
  var eyes: Float = 0.36
  var shoulders: Float = 0.38
  var clicks: Float = 0.37
  var gaze: Float = 1
  var height: Float = 0.085
  var gazeMode = GazeMode.occasional
  var friendly = false
  var expression: Float = 0.75
  var reflectionText = ReflectionStrip.standard
  var bypass = false
  var seed = UInt64.random(in: 1 ... .max)

  static func restored(from defaults: UserDefaults = .standard) -> Self {
    var s = Self()
    if let saved = defaults.object(forKey: "gazeMode") as? Int,
      let value = UInt32(exactly: saved), let mode = GazeMode(rawValue: value)
    {
      s.gazeMode = mode
    }
    if defaults.object(forKey: "gazeAmount") != nil {
      s.gaze = min(1, max(0, defaults.float(forKey: "gazeAmount")))
    }
    if defaults.object(forKey: "gazeHeight") != nil {
      s.height = min(0.25, max(-0.25, defaults.float(forKey: "gazeHeight")))
    }
    s.friendly = defaults.bool(forKey: "friendlyExpression")
    if defaults.object(forKey: "expressionAmount") != nil {
      s.expression = min(1, max(0, defaults.float(forKey: "expressionAmount")))
    }
    if let text = defaults.string(forKey: "reflectionText") {
      s.reflectionText = ReflectionStrip.line(text)
    }
    return s
  }
  func saveChanges(from old: Self, to defaults: UserDefaults = .standard) {
    if gazeMode != old.gazeMode { defaults.set(Int(gazeMode.rawValue), forKey: "gazeMode") }
    if gaze != old.gaze { defaults.set(gaze, forKey: "gazeAmount") }
    if height != old.height { defaults.set(height, forKey: "gazeHeight") }
    if friendly != old.friendly { defaults.set(friendly, forKey: "friendlyExpression") }
    if expression != old.expression { defaults.set(expression, forKey: "expressionAmount") }
    if reflectionText != old.reflectionText {
      defaults.set(reflectionText, forKey: "reflectionText")
    }
  }
}

struct Frame {
  let pixels: CVPixelBuffer
  let marks: [Float]
  let shoulderSample: ShoulderSample
  var hasEyes: Bool { marks[2] > 0 && marks[6] > 0 }
  var hasShoulders: Bool { marks[8] > 0 || marks[10] > 0 }
}

enum Failure: LocalizedError {
  case message(String)
  var errorDescription: String? {
    if case .message(let msg) = self { return msg }
    return nil
  }
}

// This adapter only translates Vision coordinates and pixel formats.
final class Picture {
  private let callEyes = vc_call_eyes_new()
  private var lastCallSeed: UInt64?
  private var callPose = [Float]()
  private var singleFace = false
  private(set) var callEyeWeight: Float = 0

  deinit { vc_call_eyes_free(callEyes) }

  private let face = VNDetectFaceLandmarksRequest()
  private let body = VNDetectHumanBodyPoseRequest()
  private var shoulders = ShoulderDetector()
  private var shoulderSample = ShoulderSample()
  private var expression = ExpressionTrack()
  private var strip = ReflectionStrip()
  private var lastFace = -1.0
  private var tracked = [Float](repeating: 0, count: 12)
  private var demo: CVPixelBuffer?
  private var demoMarks = [Float](repeating: 0, count: 12)
  private var pool: CVPixelBufferPool?
  private var currentSize = CGSize.zero

  private func buffer(_ w: Int, _ h: Int) throws -> CVPixelBuffer {
    let size = CGSize(width: w, height: h)
    if pool == nil || currentSize != size {
      let attrs: [CFString: Any] = [
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
        kCVPixelBufferIOSurfacePropertiesKey: [:],
      ]
      guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool) == kCVReturnSuccess
      else {
        throw Failure.message("Не удалось создать пул кадров")
      }
      currentSize = size
      shoulders = ShoulderDetector()
      expression = ExpressionTrack()
      lastFace = -1.0
      tracked = Array(repeating: 0, count: 12)
    }
    var image: CVPixelBuffer?
    guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &image) == kCVReturnSuccess,
      let image
    else {
      throw Failure.message("Не удалось получить видеобуфер")
    }
    return image
  }

  private func measure(
    _ src: CVPixelBuffer, _ t: Double, _ w: Int, _ h: Int, expressionEnabled: Bool
  ) -> [Float] {
    let handler = VNImageRequestHandler(cvPixelBuffer: src, orientation: .up)
    var raw = [Float](repeating: 0, count: 12)
    var lids = [Float](repeating: 0, count: 8)
    let detectBody = shoulders.due(t)
    singleFace = false
    var subject: VNFaceObservation?
    var box: CGRect?
    var people = [VNHumanBodyPoseObservation]()
    do {
      try handler.perform(detectBody ? [face, body] : [face])
      let faces = face.results ?? []
      let boxes = faces.map { observation -> CGRect in
        let b = observation.boundingBox
        return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
      }
      if let index = shoulders.selectFace(in: boxes, at: t) {
        subject = faces[index]
        singleFace = faces.count == 1
        box = boxes[index]
      }
      if detectBody { people = body.results ?? [] }
    } catch {
      // Do not reuse observations from a previous request on error.
      subject = nil
    }
    if detectBody || shoulders.moved(box) {
      shoulders.measure(src, at: t, people: people, face: box)
    }
    shoulderSample = shoulders.apply(
      to: &raw, at: t, width: w, height: h, faceVisible: subject != nil)
    expression.update(expressionEnabled ? subject : nil, size: currentSize, time: t)
    callPose.removeAll(keepingCapacity: true)
    if let subject, let points = subject.landmarks {
      if let nose = points.noseCrest?.pointsInImage(imageSize: currentSize).last {
        callPose = [Float(nose.x), Float(h)-Float(nose.y), Float(subject.boundingBox.width)*Float(w),
                    subject.yaw?.floatValue ?? 0, subject.pitch?.floatValue ?? 0]
      }
      for (i, pair) in [(points.leftEye, points.leftPupil), (points.rightEye, points.rightPupil)]
        .enumerated()
      {
        guard let ring = pair.0?.pointsInImage(imageSize: currentSize), ring.count >= 4,
          let pupil = pair.1?.pointsInImage(imageSize: currentSize).first
        else { continue }
        let box = ring.dropFirst().reduce(CGRect(origin: ring[0], size: .zero)) {
          $0.union(CGRect(origin: $1, size: .zero))
        }
        let j = 4 * i
        raw[j] = Float(pupil.x)
        raw[j + 1] = Float(h) - Float(pupil.y)
        raw[j + 2] = Float(box.width)
        raw[j + 3] = Float(box.height)
        lids[j] = Float(box.midX)
        lids[j + 1] = Float(h) - Float(box.midY)
        lids[j + 2] = raw[j + 2]
        lids[j + 3] = raw[j + 3]
      }
    }
    vc_track(&tracked, raw, Float(t - lastFace))
    lastFace = t
    return lids
  }

  func process(_ camera: CVPixelBuffer?, time: Double, config: Settings, clickAge: Double = -1) throws -> Frame {
    let w = camera.map(CVPixelBufferGetWidth) ?? 1280
    let h = camera.map(CVPixelBufferGetHeight) ?? 720
    let result = try buffer(w, h)
    let src: CVPixelBuffer
    var marks: [Float]
    var lids: [Float]
    if let camera {
      guard CVPixelBufferGetPixelFormatType(camera) == kCVPixelFormatType_32BGRA else {
        throw Failure.message("Камера не вернула кадр BGRA")
      }
      src = camera
      lids = measure(camera, time, w, h, expressionEnabled: config.friendly && !config.bypass)
      marks = tracked
    } else {
      if demo == nil {
        let image = try buffer(w, h)
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        vc_fixture(
          CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self),
          UInt32(w), UInt32(h), UInt32(CVPixelBufferGetBytesPerRow(image)), &demoMarks)
        demo = image
      }
      guard let demo else { throw Failure.message("Нет тестового кадра") }
      src = demo
      marks = demoMarks
      lids = [0, 4].flatMap { j -> [Float] in
        [marks[j], marks[j + 1], Float(h) * 0.164, Float(h) * 0.164]
      }
    }
    CVPixelBufferLockBaseAddress(src, .readOnly)
    CVPixelBufferLockBaseAddress(result, [])
    defer {
      CVPixelBufferUnlockBaseAddress(src, .readOnly)
      CVPixelBufferUnlockBaseAddress(result, [])
    }
    guard let source = CVPixelBufferGetBaseAddress(src),
      let dest = CVPixelBufferGetBaseAddress(result)
    else { throw Failure.message("Нет доступа к пикселям") }
    let a = CVPixelBufferGetBytesPerRow(src)
    let b = CVPixelBufferGetBytesPerRow(result)
    for y in 0..<h { memcpy(dest.advanced(by: y * b), source.advanced(by: y * a), w * 4) }
    let bytes = dest.assumingMemoryBound(to: UInt8.self)
    callEyeWeight = 0
    let useCallEyes = camera != nil && singleFace && callPose.count == 5 && !config.bypass
      && config.gazeMode == .call && config.gaze > 0
    if lastCallSeed != nil && (!useCallEyes || lastCallSeed != config.seed) {
      vc_call_eyes_reset(callEyes)
      lastCallSeed = nil
    }
    if useCallEyes {
      lastCallSeed = config.seed
      callEyeWeight = vc_call_eyes_pose(
        callEyes, bytes, UInt32(w), UInt32(h), UInt32(b), time, &marks, &lids, config.gaze, callPose)
    }
    if !config.bypass {
      if config.friendly, config.expression > 0,
        let features = camera == nil ? ExpressionTrack.demo(w, h) : expression.features
      {
        vc_expression(bytes, UInt32(w), UInt32(h), UInt32(b), features, config.expression)
      }
      vc_gaze_mode(
        bytes, UInt32(w), UInt32(h), UInt32(b), time, config.seed, &marks, lids, config.gaze,
        vc_call_elevation(config.height, callEyeWeight), config.gazeMode.rawValue)
      if camera != nil, singleFace, config.shoulders > 0, let mask = shoulders.personMask,
        CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess {
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        vc_shoulders_masked(bytes, UInt32(w), UInt32(h), UInt32(b), time, config.seed, marks,
          config.shoulders, CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self),
          UInt32(CVPixelBufferGetWidth(mask)), UInt32(CVPixelBufferGetHeight(mask)),
          UInt32(CVPixelBufferGetBytesPerRow(mask)), config.clicks > 0 ? clickAge : -1)
      }
      if config.reflectionText == ReflectionStrip.standard {
        vc_video(
          bytes, UInt32(w), UInt32(h), UInt32(b), time, config.seed, marks, config.eyes,
          camera == nil ? config.shoulders : 0)
      } else {
        strip.update(config.reflectionText)
        vc_video_text(
          bytes, UInt32(w), UInt32(h), UInt32(b), time, config.seed, marks, config.eyes,
          camera == nil ? config.shoulders : 0, strip.pixels, strip.width, strip.height)
      }
    }
    return Frame(
      pixels: result, marks: marks,
      shoulderSample: camera == nil ? ShoulderSample() : shoulderSample)
  }
}
