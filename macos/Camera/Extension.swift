import CoreAudio
import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation

private let interval = CMTime(value: 1, timescale: 30)

private final class Endpoint: NSObject, CMIOExtensionStreamSource {
  let formats: [CMIOExtensionStreamFormat]
  let sink: Bool
  private(set) var stream: CMIOExtensionStream!
  weak var destination: Endpoint?
  private var readers = 0
  private var timer: DispatchSourceTimer?
  private var consuming = false
  private var producer: CMIOExtensionClient?
  private var generation = 0
  init(_ format: CMIOExtensionStreamFormat, sink: Bool) {
    self.sink = sink
    self.formats = [format]
    super.init()
    let id = sink ? "D8BE2393-F2DF-43BA-A8FD-B7CBE225F0D6" : "63E76A47-1B95-44C8-9920-82492611B6FD"
    stream = CMIOExtensionStream(
      localizedName: sink ? "VeilCast Send" : "VeilCast Camera",
      streamID: UUID(uuidString: id)!, direction: sink ? .sink : .source, clockType: .hostTime,
      source: self)
  }
  var availableProperties: Set<CMIOExtensionProperty> {
    var props: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
    if sink { props.formUnion([.streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup]) }
    return props
  }
  func streamProperties(forProperties props: Set<CMIOExtensionProperty>) throws
    -> CMIOExtensionStreamProperties
  {
    let p = CMIOExtensionStreamProperties(dictionary: [:])
    if props.contains(.streamActiveFormatIndex) { p.activeFormatIndex = 0 }
    if props.contains(.streamFrameDuration) { p.frameDuration = interval }
    if sink && props.contains(.streamSinkBufferQueueSize) { p.sinkBufferQueueSize = 3 }
    if sink && props.contains(.streamSinkBuffersRequiredForStartup) {
      p.sinkBuffersRequiredForStartup = 1
    }
    return p
  }
  func setStreamProperties(_ p: CMIOExtensionStreamProperties) throws {}
  func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
    if !sink { return true }
    guard client.signingID == "org.veilcast.VeilCast",
      producer == nil || producer?.clientID == client.clientID
    else { return false }
    producer = client
    return true
  }
  func startStream() throws {
    if !sink {
      readers += 1
      return
    }
    guard timer == nil, producer != nil else { return }
    let beat = DispatchSource.makeTimerSource(queue: .main)
    beat.schedule(deadline: .now(), repeating: 1.0 / 30, leeway: .milliseconds(1))
    beat.setEventHandler { [weak self] in self?.read() }
    timer = beat
    beat.resume()
  }
  func stopStream() throws {
    if !sink {
      readers = max(0, readers - 1)
      return
    }
    timer?.cancel()
    timer = nil
    producer = nil
    consuming = false
    generation += 1
  }
  func disconnected(_ client: CMIOExtensionClient) {
    if producer?.clientID == client.clientID { try? stopStream() }
  }
  private func read() {
    guard !consuming, let producer else { return }
    consuming = true
    let ticket = generation
    stream.consumeSampleBuffer(from: producer) { [weak self] sample, seq, flags, _, _ in
      DispatchQueue.main.async {
        guard let self, self.generation == ticket else { return }
        self.consuming = false
        guard let sample else { return }
        let ns = UInt64(CMClockGetTime(CMClockGetHostTimeClock()).seconds * 1e9)
        if let dest = self.destination, dest.readers > 0, let image = sample.imageBuffer,
          CVPixelBufferGetWidth(image) == 1280, CVPixelBufferGetHeight(image) == 720,
          CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA
        {
          dest.stream.send(sample, discontinuity: flags, hostTimeInNanoseconds: ns)
        }
        self.stream.notifyScheduledOutputChanged(
          CMIOExtensionScheduledOutput(sequenceNumber: seq, hostTimeInNanoseconds: ns))
      }
    }
  }
}
private final class Camera: NSObject, CMIOExtensionDeviceSource {
  private(set) var device: CMIOExtensionDevice!
  let input: Endpoint, output: Endpoint
  override init() {
    var desc: CMFormatDescription?
    let result = CMVideoFormatDescriptionCreate(
      allocator: nil, codecType: kCVPixelFormatType_32BGRA, width: 1280,
      height: 720, extensions: nil, formatDescriptionOut: &desc)
    precondition(result == noErr)
    let format = CMIOExtensionStreamFormat(
      formatDescription: desc!, maxFrameDuration: interval,
      minFrameDuration: interval, validFrameDurations: nil)
    input = Endpoint(format, sink: true)
    output = Endpoint(format, sink: false)
    super.init()
    input.destination = output
    device = CMIOExtensionDevice(
      localizedName: "VeilCast Camera",
      deviceID: UUID(uuidString: "FB6E5996-F4ED-4420-9DA9-5AC033956E9E")!, legacyDeviceID: nil,
      source: self)
  }
  var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }
  func deviceProperties(forProperties props: Set<CMIOExtensionProperty>) throws
    -> CMIOExtensionDeviceProperties
  {
    let p = CMIOExtensionDeviceProperties(dictionary: [:])
    if props.contains(.deviceTransportType) { p.transportType = Int(kAudioDeviceTransportTypeVirtual) }
    if props.contains(.deviceModel) { p.model = "VeilCast Camera" }
    return p
  }
  func setDeviceProperties(_ properties: CMIOExtensionDeviceProperties) throws {}
}
private final class Provider: NSObject, CMIOExtensionProviderSource {
  let camera = Camera()
  lazy var provider = CMIOExtensionProvider(source: self, clientQueue: .main)
  func configure() throws {
    try camera.device.addStream(camera.output.stream)
    try camera.device.addStream(camera.input.stream)
    try provider.addDevice(camera.device)
  }
  var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }
  func connect(to client: CMIOExtensionClient) throws {}
  func disconnect(from client: CMIOExtensionClient) { camera.input.disconnected(client) }
  func providerProperties(forProperties props: Set<CMIOExtensionProperty>) throws
    -> CMIOExtensionProviderProperties
  {
    let p = CMIOExtensionProviderProperties(dictionary: [:])
    p.manufacturer = "VeilCast"
    return p
  }
  func setProviderProperties(_ properties: CMIOExtensionProviderProperties) throws {}
}
@main
struct CameraService {
  static func main() throws {
    let owner = Provider()
    try owner.configure()
    if CommandLine.arguments.contains("--check") {
      precondition(owner.provider.devices.count == 1)
      precondition(owner.camera.device.streams.count == 2)
      precondition(
        owner.camera.output.stream.direction == .source
          && owner.camera.input.stream.direction == .sink)
      let p = try owner.camera.input.streamProperties(
        forProperties: owner.camera.input.availableProperties)
      precondition(p.sinkBufferQueueSize == 3 && p.frameDuration == interval)
      print("VeilCast Camera: one device, sink + source, 1280x720 BGRA, 30 fps")
      return
    }
    CMIOExtensionProvider.startService(provider: owner.provider)
    withExtendedLifetime(owner) { dispatchMain() }
  }
}
