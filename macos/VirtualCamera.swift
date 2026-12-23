import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation
import SystemExtensions

// The sender is owned by the serial output queue. Only the processed frame reaches CMIO.
final class VirtualCamera {
  private static let uid = "FB6E5996-F4ED-4420-9DA9-5AC033956E9E"
  private let device: CMIODeviceID, stream: CMIOStreamID, queue: CMSimpleQueue

  private static func list(_ id: CMIOObjectID, _ selector: CMIOObjectPropertySelector) -> [UInt32] {
    var addr = CMIOObjectPropertyAddress(
      mSelector: selector, mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: 0)
    var bytes: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(id, &addr, 0, nil, &bytes) == noErr, bytes > 0,
      bytes % 4 == 0
    else { return [] }
    var result = [UInt32](repeating: 0, count: Int(bytes / 4))
    var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(id, &addr, 0, nil, bytes, &used, &result) == noErr else {
      return []
    }
    return Array(result.prefix(Int(used / 4)))
  }
  static func locate() -> (CMIODeviceID, CMIOStreamID)? {
    for id in list(CMIOObjectID(kCMIOObjectSystemObject), UInt32(kCMIOHardwarePropertyDevices)) {
      var addr = CMIOObjectPropertyAddress(
        mSelector: UInt32(kCMIODevicePropertyDeviceUID),
        mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: 0)
      var name: Unmanaged<CFString>?
      var used: UInt32 = 0
      guard
        CMIOObjectGetPropertyData(
          id, &addr, 0, nil, UInt32(MemoryLayout.size(ofValue: name)), &used, &name) == noErr,
        let name, (name.takeRetainedValue() as String).uppercased() == uid
      else { continue }
      for stream in list(id, UInt32(kCMIODevicePropertyStreams))
      where list(stream, UInt32(kCMIOStreamPropertyDirection)).first == 0 {
        return (id, stream)
      }
    }
    return nil
  }
  init() throws {
    guard let (device, stream) = Self.locate() else {
      throw Failure.message("VeilCast Camera не активирована в macOS")
    }
    var q: Unmanaged<CMSimpleQueue>?
    guard CMIOStreamCopyBufferQueue(stream, nil, nil, &q) == noErr, let q else {
      throw Failure.message("Нет очереди VeilCast Camera")
    }
    self.device = device
    self.stream = stream
    self.queue = q.takeRetainedValue()
    guard CMIODeviceStartStream(device, stream) == noErr else {
      throw Failure.message("Не удалось начать передачу на VeilCast Camera")
    }
  }
  deinit { CMIODeviceStopStream(device, stream) }
  func send(_ f: Frame) throws {
    try Self.enqueue(f, in: queue)
  }
  static func enqueue(_ f: Frame, in q: CMSimpleQueue) throws {
    guard CVPixelBufferGetWidth(f.pixels) == 1280, CVPixelBufferGetHeight(f.pixels) == 720,
      CVPixelBufferGetPixelFormatType(f.pixels) == kCVPixelFormatType_32BGRA
    else {
      throw Failure.message("VeilCast Camera принимает только 1280×720 BGRA")
    }
    if CMSimpleQueueGetCount(q) >= CMSimpleQueueGetCapacity(q) { return }
    var desc: CMFormatDescription?
    var sample: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: 30),
      presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
    guard
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: nil, imageBuffer: f.pixels,
        formatDescriptionOut: &desc) == noErr, let desc,
      CMSampleBufferCreateReadyWithImageBuffer(
        allocator: nil, imageBuffer: f.pixels,
        formatDescription: desc, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
      let sample
    else {
      throw Failure.message("Не удалось подготовить кадр для VeilCast Camera")
    }
    let item = Unmanaged.passRetained(sample)
    if CMSimpleQueueEnqueue(q, element: item.toOpaque()) != noErr {
      item.release()
      throw Failure.message("Ошибка очереди VeilCast Camera")
    }
  }
  static func verifyQueue() throws {
    var queue: CMSimpleQueue?
    guard CMSimpleQueueCreate(allocator: nil, capacity: 3, queueOut: &queue) == noErr, let queue
    else {
      throw Failure.message("Cannot create sample queue")
    }
    let picture = Picture()
    let cfg = Settings()
    for i in 0..<4 {
      let frame = try picture.process(nil, time: Double(i) / 30, config: cfg)
      try enqueue(frame, in: queue)
    }
    precondition(CMSimpleQueueGetCount(queue) == 3)
    var prev = CMTime.zero
    for _ in 0..<3 {
      guard let ptr = CMSimpleQueueDequeue(queue) else { throw Failure.message("Queue empty") }
      let sample = Unmanaged<CMSampleBuffer>.fromOpaque(ptr).takeRetainedValue()
      precondition(sample.presentationTimeStamp > prev)
      prev = sample.presentationTimeStamp
      precondition(sample.imageBuffer.map(CVPixelBufferGetWidth) == 1280)
    }
    print("CMIO sender: 3 processed frames with increasing host timestamps, full queue bounded")
    print("System camera registered:", locate() != nil)
  }
}

// Invoked by an explicit UI action in a provisioned host only.
final class CameraInstaller: NSObject, OSSystemExtensionRequestDelegate {
  static let identifier = "org.veilcast.VeilCast.Camera"
  static var bundled: Bool {
    FileManager.default.fileExists(
      atPath: Bundle.main.bundlePath + "/Contents/Library/SystemExtensions/" + identifier
        + ".systemextension")
  }
  var notify: ((String) -> Void)?
  func request() {
    let request = OSSystemExtensionRequest.activationRequest(
      forExtensionWithIdentifier: Self.identifier, queue: .main)
    request.delegate = self
    OSSystemExtensionManager.shared.submitRequest(request)
  }
  func request(
    _ request: OSSystemExtensionRequest,
    actionForReplacingExtension existing: OSSystemExtensionProperties,
    withExtension ext: OSSystemExtensionProperties
  ) -> OSSystemExtensionRequest.ReplacementAction { .replace }
  func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
    notify?("Разреши VeilCast Camera в системных настройках macOS")
  }
  func request(
    _ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result
  ) {
    notify?(result == .completed ? "VeilCast Camera подключена" : "macOS ожидает перезагрузку")
  }
  func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
    notify?(error.localizedDescription)
  }
}
