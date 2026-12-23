import CoreVideo
import Foundation
import Metal

final class SyphonOutput {
  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let cache: CVMetalTextureCache
  private let server: SyphonMetalServer
  private let lock = NSLock()
  private var stopped = false

  init() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
      throw Failure.message("Не удалось запустить Metal")
    }
    var cache: CVMetalTextureCache?
    guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess,
      let cache, let server = SyphonMetalServer(name: "VeilCast", device: device, options: nil)
    else { throw Failure.message("Не удалось запустить сервер Syphon") }
    self.device = device
    self.queue = queue
    self.cache = cache
    self.server = server
  }

  var hasClients: Bool { server.hasClients }
  var appName: String {
    server.serverDescription[SyphonServerDescriptionAppNameKey] as? String ?? ""
  }
  var uuid: String { server.serverDescription[SyphonServerDescriptionUUIDKey] as? String ?? "" }

  func send(_ frame: Frame) throws {
    lock.lock()
    defer { lock.unlock() }
    guard !stopped else { return }
    let pixels = frame.pixels
    let width = CVPixelBufferGetWidth(pixels)
    let height = CVPixelBufferGetHeight(pixels)
    guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else {
      throw Failure.message("Syphon принимает только кадры BGRA")
    }
    var image: CVMetalTexture?
    guard
      CVMetalTextureCacheCreateTextureFromImage(
        nil, cache, pixels, nil, .bgra8Unorm, width, height, 0, &image) == kCVReturnSuccess,
      let image, let texture = CVMetalTextureGetTexture(image),
      let command = queue.makeCommandBuffer()
    else { throw Failure.message("Не удалось передать видеокадр в Syphon") }
    // OBS samples Syphon IOSurfaces bottom-up. VeilCast BGRA rows start at the top.
    server.publishFrameTexture(
      texture, on: command, imageRegion: CGRect(x: 0, y: 0, width: width, height: height),
      flipped: true)
    command.addCompletedHandler { _ in
      _ = image
      _ = pixels
    }
    command.commit()
  }

  func stop() {
    lock.lock()
    defer { lock.unlock() }
    stopped = true
    server.stop()
  }
}
