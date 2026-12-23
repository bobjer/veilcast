import CoreVideo
import Vision

// Points are normalized, top-left. For a frontal view the person's left shoulder
// is on the right of the picture. Vision and the silhouette use that same order.
struct ShoulderTrack {
  private(set) var points = [CGPoint?](repeating: nil, count: 2)
  private var measuredAt = [-Double.infinity, -Double.infinity]
  private var anchor: CGRect?
  private(set) var fromContour = 0
  private(set) var held = 0
  static let maxAge = 0.38

  static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
    let size = min(a.width, b.width)
    return size > 0 && max(a.width, b.width) < 1.65 * size && abs(a.midX - b.midX) < 0.7 * size
      && abs(a.midY - b.midY) < 0.7 * min(a.height, b.height)
  }
  // Keep the eyes and shoulders on one person even if a neighbour's face
  // briefly looks bigger. Only switch when a fresh pose can be measured.
  func selectFace(in faces: [CGRect], measuring: Bool) -> Int? {
    if let anchor,
      let match = faces.indices.filter({ Self.matches(anchor, faces[$0]) }).min(by: {
        hypot(anchor.midX - faces[$0].midX, anchor.midY - faces[$0].midY)
          < hypot(anchor.midX - faces[$1].midX, anchor.midY - faces[$1].midY)
      })
    {
      return match
    }
    guard measuring || anchor == nil else { return nil }
    return faces.indices.max { faces[$0].width < faces[$1].width }
  }

  // Expire each side independently, including between the less frequent body requests.
  mutating func expire(at t: Double) {
    for i in points.indices where t < measuredAt[i] || t - measuredAt[i] > Self.maxAge {
      points[i] = nil
      held &= ~(1 << i)
      fromContour &= ~(1 << i)
    }
  }
  mutating func update(at t: Double, face: CGRect?, joints: [CGPoint?], contour: [CGPoint?]) {
    let samePerson = anchor.flatMap { old in face.map { Self.matches(old, $0) } } ?? false
    anchor = face
    held = 0
    fromContour = 0
    expire(at: t)
    for i in points.indices {
      if let point = joints[i] ?? contour[i] {
        points[i] = point
        measuredAt[i] = t
        if joints[i] == nil { fromContour |= 1 << i }
      } else if samePerson && points[i] != nil {
        held |= 1 << i
      } else {
        points[i] = nil
      }
    }
  }
}

struct ShoulderSample {
  // The first observation at the old confidence threshold is the same-frame baseline.
  var firstPose = false
  var direct = false
  var contour = false
  var held = false
}

final class ShoulderDetector {
  private(set) var personMask: CVPixelBuffer?
  private var maskFace: CGRect?
  func moved(_ box: CGRect?) -> Bool {
    guard let a = maskFace, let b = box else { return (box != nil) != (maskFace != nil) }
    return hypot(a.midX-b.midX, a.midY-b.midY) > 0.06*a.width || abs(a.width-b.width) > 0.1*a.width
  }
  private let segmentation = VNGeneratePersonSegmentationRequest()
  private var track = ShoulderTrack()
  private var sample = ShoulderSample()
  private var time: Double?
  init() {
    segmentation.qualityLevel = .balanced
    segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
  }
  func due(_ t: Double) -> Bool {
    guard let time else { return true }
    return t < time || t - time >= 0.16
  }
  func selectFace(in faces: [CGRect], at t: Double) -> Int? {
    if let time, t < time || t - time > ShoulderTrack.maxAge { track = ShoulderTrack() }
    return track.selectFace(in: faces, measuring: due(t))
  }
  private func point(
    _ person: VNHumanBodyPoseObservation, _ joint: VNHumanBodyPoseObservation.JointName
  ) -> CGPoint? {
    guard let p = try? person.recognizedPoint(joint), p.confidence > 0.38,
      p.x > 0, p.x < 1, p.y > 0, p.y < 1
    else { return nil }
    return CGPoint(x: p.x, y: 1 - p.y)
  }
  private func joints(_ person: VNHumanBodyPoseObservation) -> [CGPoint?] {
    [point(person, .leftShoulder), point(person, .rightShoulder)]
  }

  private func subject(_ people: [VNHumanBodyPoseObservation], face: CGRect?)
    -> VNHumanBodyPoseObservation?
  {
    guard let face else { return nil }
    let candidates = people.compactMap { person -> (VNHumanBodyPoseObservation, CGFloat)? in
      if let nose = point(person, .nose) {
        guard face.insetBy(dx: -0.15 * face.width, dy: -0.15 * face.height).contains(nose) else {
          return nil
        }
        return (person, hypot(nose.x - face.midX, nose.y - face.midY))
      }
      guard let neck = point(person, .neck), abs(neck.x - face.midX) < face.width * 0.8,
        neck.y > face.midY, neck.y < face.maxY + face.height
      else { return nil }
      return (person, face.width + abs(neck.x - face.midX))
    }
    return candidates.min { $0.1 < $1.1 }?.0
  }

  private func silhouette(_ src: CVPixelBuffer, face: CGRect) -> [CGPoint?] {
    let empty: [CGPoint?] = [nil, nil]
    do {
      try VNImageRequestHandler(cvPixelBuffer: src, orientation: .up).perform([segmentation])
    } catch { return empty }
    guard let mask = segmentation.results?.first?.pixelBuffer,
      CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
      CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess
    else { return empty }
    defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
    personMask = mask
    let box = [face.minX, face.minY, face.width, face.height].map { Float($0) }
    var xy = [Float](repeating: 0, count: 4)
    let found = vc_shoulder_contour(
      CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self),
      UInt32(CVPixelBufferGetWidth(mask)), UInt32(CVPixelBufferGetHeight(mask)),
      UInt32(CVPixelBufferGetBytesPerRow(mask)), box, &xy)
    return [0, 1].map { i in
      found & (1 << i) == 0 ? nil : CGPoint(x: CGFloat(xy[2 * i]), y: CGFloat(xy[2 * i + 1]))
    }
  }

  func measure(
    _ src: CVPixelBuffer, at t: Double, people: [VNHumanBodyPoseObservation], face: CGRect?
  ) {
    if let time, t < time { track = ShoulderTrack() }
    time = t
    let first = people.first.map(joints) ?? [nil, nil]
    let direct = subject(people, face: face).map(joints) ?? [nil, nil]
    var contour: [CGPoint?] = [nil, nil]
    personMask = nil
    maskFace = face
    if let face {
      contour = silhouette(src, face: face)
    }
    track.update(at: t, face: face, joints: direct, contour: contour)
    sample.firstPose = first.contains { $0 != nil }
    sample.direct = direct.contains { $0 != nil }
  }

  func apply(
    to raw: inout [Float], at t: Double, width: Int, height: Int, faceVisible: Bool
  ) -> ShoulderSample {
    track.expire(at: t)
    guard faceVisible else { return ShoulderSample(firstPose: sample.firstPose) }
    for (i, point) in track.points.enumerated() {
      if let point {
        raw[8 + 2 * i] = Float(point.x) * Float(width)
        raw[9 + 2 * i] = Float(point.y) * Float(height)
      }
    }
    sample.contour = track.fromContour != 0
    sample.held = track.held != 0
    return sample
  }
}
