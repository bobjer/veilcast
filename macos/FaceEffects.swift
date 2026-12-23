import CoreText
import Foundation
import Vision

// Keep Unicode shaping on the host. Rust gets an 8-bit, tightly packed strip and
// handles the scroll, iris projection and compositing for both eyes.
struct ReflectionStrip {
  static let standard = "LOREM IPSUM DOLOR SIT AMET"
  static func line(_ input: String) -> String {
    String(input.prefix(128).map { $0.isNewline ? " " : $0 })
  }
  private(set) var text = ""
  private(set) var pixels = [UInt8]()
  private(set) var width: UInt32 = 0
  private(set) var height: UInt32 = 0

  mutating func update(_ value: String) {
    guard text != value else { return }
    text = value
    pixels = []
    width = 0
    height = 0
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    let attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String):
        CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 22, nil),
      NSAttributedString.Key(kCTForegroundColorAttributeName as String):
        CGColor(gray: 1, alpha: 1),
    ]
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: Self.line(value), attributes: attributes))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).integral
    guard !bounds.isEmpty, !bounds.isInfinite, !bounds.isNull else { return }
    let w = min(8192, Int(bounds.width) + 18)
    let h = min(96, Int(bounds.height) + 2)
    var bytes = [UInt8](repeating: 0, count: w * h)
    let ready = bytes.withUnsafeMutableBytes { data -> Bool in
      guard
        let ctx = CGContext(
          data: data.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      ctx.textPosition = CGPoint(x: 1 - bounds.minX, y: 1 - bounds.minY)
      CTLineDraw(line, ctx)
      return true
    }
    guard ready else { return }
    width = UInt32(w)
    height = UInt32(h)
    pixels = bytes
  }
}

// Vision's point order is not the ABI. Sort by image position and measure lip
// and brow geometry in a frame aligned to the eyes, even if the head is tilted.
struct ExpressionTrack {
  private(set) var features: [Float]?
  private var previous: CGRect?
  private var lastTime = -Double.infinity

  mutating func update(_ subject: VNFaceObservation?, size: CGSize, time: Double) {
    guard let subject, let next = Self.measure(subject, size: size) else {
      self = ExpressionTrack()
      return
    }
    let box = subject.boundingBox
    let dt = time - lastTime
    if let previous, let old = features, dt > 0, dt < 0.15, ShoulderTrack.matches(previous, box) {
      let k = Float(1 - exp(-dt / 0.023))
      features = zip(old, next).enumerated().map { index, pair in
        let (a, b) = pair
        // Keep blinks, speech and missing points current.
        if index == 3 || index == 7 || index >= 18 || a == 0 || b == 0 { return b }
        return a + k * (b - a)
      }
    } else {
      features = next
    }
    previous = box
    lastTime = time
  }

  static func measure(_ face: VNFaceObservation, size: CGSize) -> [Float]? {
    guard let lm = face.landmarks else { return nil }
    func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
      region?.pointsInImage(imageSize: size).map { CGPoint(x: $0.x, y: size.height - $0.y) } ?? []
    }
    func center(_ group: [CGPoint]) -> CGPoint {
      guard !group.isEmpty else { return .zero }
      let sum = group.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
      return CGPoint(x: sum.x / CGFloat(group.count), y: sum.y / CGFloat(group.count))
    }
    let eyes = [points(lm.leftEye), points(lm.rightEye)].sorted { center($0).x < center($1).x }
    let mouth = points(lm.outerLips)
    guard eyes.allSatisfy({ $0.count >= 4 }), mouth.count >= 4 else { return nil }
    let a = center(eyes[0])
    let b = center(eyes[1])
    let dist = hypot(b.x - a.x, b.y - a.y)
    guard dist > 8 else { return nil }
    let ux = (b.x - a.x) / dist
    let uy = (b.y - a.y) / dist
    func x(_ p: CGPoint) -> CGFloat { (p.x - a.x) * ux + (p.y - a.y) * uy }
    func y(_ p: CGPoint) -> CGFloat { (p.y - a.y) * ux - (p.x - a.x) * uy }
    func span(_ group: [CGPoint], _ axis: (CGPoint) -> CGFloat) -> CGFloat {
      let v = group.map(axis)
      return (v.max() ?? 0) - (v.min() ?? 0)
    }
    var f = [CGFloat]()
    for eye in eyes {
      let c = center(eye)
      f += [c.x, c.y, span(eye, x), span(eye, y)]
    }
    let brows = [points(lm.leftEyebrow), points(lm.rightEyebrow)].sorted {
      x(center($0)) < x(center($1))
    }
    var gap: CGFloat = 0
    if let l = brows[0].map(x).max(), let r = brows[1].map(x).min() {
      gap = max(0, r - l)
      for brow in brows {
        let c = center(brow)
        f += [c.x, c.y]
      }
    } else {
      f += [0, 0, 0, 0]
    }
    guard let left = mouth.min(by: { x($0) < x($1) }),
      let right = mouth.max(by: { x($0) < x($1) })
    else { return nil }
    let inner = points(lm.innerLips)
    let mid = (x(left) + x(right)) / 2
    let central = (inner.isEmpty ? mouth : inner).filter {
      abs(x($0) - mid) < 0.23 * (x(right) - x(left))
    }
    let c = center(central.isEmpty ? mouth : central)
    f += [left.x, left.y, right.x, right.y, c.x, c.y, span(inner, y), gap]
    return f.map { Float($0) } + [face.yaw?.floatValue ?? 0, face.pitch?.floatValue ?? 0]
  }

  // Geometry of the robot in src/fixture.rs, in the same pixel units as Vision.
  static func demo(_ w: Int, _ h: Int) -> [Float] {
    let s = Float(h)
    let x = Float(w) / 2
    return [
      x - 0.126 * s, 0.39 * s, 0.16 * s, 0.16 * s, x + 0.126 * s, 0.39 * s, 0.16 * s, 0.16 * s,
      0, 0, 0, 0, x - 0.044 * s, 0.59 * s, x + 0.044 * s, 0.59 * s, x, 0.59 * s, 0, 0, 0, 0,
    ]
  }
}
