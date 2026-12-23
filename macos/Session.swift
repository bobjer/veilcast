import AVFoundation
import AppKit
import CoreAudio
import CoreImage

// Only the synthetic demo or an isolated Rust click buffer reaches the speakers.
final class Playback {
  private let engine = AVAudioEngine(), player = AVAudioPlayerNode()
  private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
  private let slots = DispatchSemaphore(value: 6)
  private let echo: UnsafeMutableRawPointer?
  private var lastReport: UInt32?
  init(demo: Bool, seed: UInt64) throws {
    echo = demo ? nil : vc_echo_new(seed)
    guard demo || echo != nil else { throw Failure.message("Ошибка калибровки") }
    guard engine.outputNode.outputFormat(forBus: 0).channelCount >= 2 else {
      throw Failure.message("Выбери стереодинамики в настройках звука")
    }
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    try engine.start()
    player.play()
  }
  private var playingClick = false
  func play(_ sound: Sound, demo: Bool, settings: Settings, onClick: () -> Void) throws -> String? {
    guard engine.isRunning else { throw Failure.message("Стереовыход отключён") }
    let n = sound.samples.count
    var stereo = [Float](repeating: 0, count: n * 2)
    var message: String?
    if demo {
      for i in 0..<n { stereo[2*i] = sound.samples[i]; stereo[2*i+1] = sound.samples[i] }
    } else {
      let state = vc_echo(echo, sound.samples, &stereo, UInt32(n), settings.bypass ? 0 : settings.clicks)
      if state != lastReport {
        lastReport = state
        let count = state & 255
        if state < 256 {
          message = "Калибровка 6 с. Нажимай клавиши молча. Образцов \(count)"
        } else {
          message = count > 0 ? "Эхо клавиш включено. Образцов \(count)" : "Щелчков нет. Выключи эхо и повтори калибровку"
        }
      }
    }
    let active = stereo.contains(where: { $0 != 0 })
    defer { playingClick = active }
    guard active,
      let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(n)),
      let p = b.floatChannelData, slots.wait(timeout: .now()) == .success
    else { return message }
    b.frameLength = b.frameCapacity
    for i in 0..<n { p[0][i] = stereo[2*i]; p[1][i] = stereo[2*i+1] }
    if !demo && !playingClick { onClick() }
    player.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [slots] _ in slots.signal() }
    return message
  }
  deinit {
    player.stop()
    engine.stop()
    vc_echo_free(echo)
  }
}

// Capture delegates never perform Vision on the audio queue. Only the sink
// queue owns the writer, output routing, and ordering of the final samples.
final class Session: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
  AVCaptureAudioDataOutputSampleBufferDelegate
{
  let isDemo: Bool
  private let source = AVCaptureSession()
  private let setup = DispatchQueue(label: "VeilCast.capture")
  private let video = DispatchQueue(label: "VeilCast.frames", qos: .userInitiated)
  private let audio = DispatchQueue(label: "VeilCast.samples", qos: .userInitiated)
  private let sink = DispatchQueue(label: "VeilCast.output", qos: .userInitiated)
  private var picture = Picture()
  private let context = CIContext(options: [.cacheIntermediates: false])
  private var cameraID: String
  private var cameraInput: AVCaptureDeviceInput?
  private var disconnection: NSObjectProtocol?
  private var timer: DispatchSourceTimer?
  private var movie: Movie?, playback: Playback?
  private var virtualCamera: VirtualCamera?
  private var broadcast: ((Frame) throws -> Void)?

  // Configure both outputs on the same queue that receives processed audio and video.
  func setBroadcast(_ output: ((Frame) throws -> Void)?, ready: @escaping (Error?) -> Void) {
    sink.async { [self] in
      broadcast = output
      if output == nil { playback = nil }
      DispatchQueue.main.async { ready(nil) }
    }
  }
  var onCameraRoute: ((Bool, String) -> Void)?
  private func cameraResult(_ on: Bool, _ msg: String) {
    DispatchQueue.main.async { [weak self] in self?.onCameraRoute?(on, msg) }
  }
  func cameraRoute(_ on: Bool) {
    sink.async { [self] in
      do {
        virtualCamera = on ? try VirtualCamera() : nil
        cameraResult(on, on ? "Передача на VeilCast Camera включена" : "Видеовыход выключен")
      } catch {
        virtualCamera = nil
        cameraResult(false, error.localizedDescription)
      }
    }
  }
  private var base = 0.0, demoIndex: Int64 = 0
  private var w = 1280, h = 720
  private var monitor: NSObjectProtocol?
  private let lock = NSLock()
  private var echoTime: Double?
  private func clickAge() -> Double {
    lock.lock()
    defer { lock.unlock() }
    guard let echoTime else { return -1 }
    return max(0, ProcessInfo.processInfo.systemUptime - echoTime)
  }
  private var state = Settings()
  var config: Settings {
    get {
      lock.lock()
      defer { lock.unlock() }
      return state
    }
    set {
      lock.lock()
      state = newValue
      lock.unlock()
    }
  }
  var onImage: ((CGImage, Frame) -> Void)?
  var onMeter: ((Float) -> Void)?
  var onFailure: ((String) -> Void)?
  var onRecording: ((Bool, String) -> Void)?
  var onRoute: ((Bool, String) -> Void)?
  private var lastMeter = -1.0
  init(demo: Bool, cameraID: String) {
    isDemo = demo
    self.cameraID = cameraID
    super.init()
  }
  func switchCamera(_ id: String, reply: @escaping (String?) -> Void) {
    setup.async { [self] in
      do {
        let replacement = try CameraChoice.input(id)
        guard let previous = cameraInput else { throw Failure.message("Дождись запуска камеры") }
        source.beginConfiguration()
        source.removeInput(previous)
        if source.canAddInput(replacement) {
          source.addInput(replacement)
          cameraInput = replacement
          cameraID = id
          video.sync { picture = Picture() }
          source.commitConfiguration()
          DispatchQueue.main.async { reply(nil) }
        } else {
          let restored = source.canAddInput(previous)
          if restored { source.addInput(previous) }
          source.commitConfiguration()
          if !restored {
            fail(Failure.message("Старая камера недоступна"))
            return
          }
          throw Failure.message("Не удалось переключить камеру. Прежний источник сохранён.")
        }
      } catch { DispatchQueue.main.async { reply(error.localizedDescription) } }
    }
  }
  private func fail(_ error: Error) {
    DispatchQueue.main.async { [weak self] in self?.onFailure?(error.localizedDescription) }
  }
  func start() {
    if isDemo {
      let tick = DispatchSource.makeTimerSource(queue: video)
      tick.schedule(deadline: .now(), repeating: 1.0 / 30)
      tick.setEventHandler { [weak self] in autoreleasepool { self?.demoFrame() } }
      timer = tick
      tick.resume()
      return
    }
    setup.async { [weak self] in
      guard let self else { return }
      do {
        try self.connect()
        self.monitor = NotificationCenter.default.addObserver(
          forName: AVCaptureSession.runtimeErrorNotification,
          object: self.source, queue: nil
        ) { [weak self] note in
          self?.fail(
            note.userInfo?[AVCaptureSessionErrorKey] as? Error
              ?? Failure.message("Сбой видеозахвата"))
        }
        self.disconnection = NotificationCenter.default.addObserver(
          forName: AVCaptureDevice.wasDisconnectedNotification,
          object: nil, queue: nil
        ) { [weak self] note in
          guard let id = (note.object as? AVCaptureDevice)?.uniqueID else { return }
          self?.setup.async { [weak self] in
            guard let self, self.cameraID == id else { return }
            self.fail(
              Failure.message("Камера отключена. Выбери источник, чтобы возобновить захват."))
          }
        }
        self.base = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        self.source.startRunning()
        if !self.source.isRunning { throw Failure.message("Камера не запустилась") }
      } catch { self.fail(error) }
    }
  }
  private func connect() throws {
    source.beginConfiguration()
    defer { source.commitConfiguration() }
    if source.canSetSessionPreset(.hd1280x720) { source.sessionPreset = .hd1280x720 }
    let camera = try CameraChoice.input(cameraID)
    guard let mic = AVCaptureDevice.default(for: .audio) else {
      throw Failure.message("Нет микрофона")
    }
    guard !["VeilCast Microphone", "BlackHole 2ch"].contains(mic.localizedName) else {
      throw Failure.message("Выбери физический микрофон в macOS, чтобы избежать петли")
    }
    cameraInput = camera
    for input in [camera, try AVCaptureDeviceInput(device: mic)] {
      guard source.canAddInput(input) else { throw Failure.message("Источник занят") }
      source.addInput(input)
    }
    let v = AVCaptureVideoDataOutput()
    let a = AVCaptureAudioDataOutput()
    v.alwaysDiscardsLateVideoFrames = true
    v.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    v.setSampleBufferDelegate(self, queue: video)
    a.audioSettings = pcmSettings
    a.setSampleBufferDelegate(self, queue: audio)
    guard source.canAddOutput(v) else { throw Failure.message("Нет видеовыхода") }
    source.addOutput(v)
    guard source.canAddOutput(a) else { throw Failure.message("Нет аудиовыхода") }
    source.addOutput(a)
  }
  func stop() {
    timer?.cancel()
    timer = nil
    setup.async { [self] in
      if let monitor { NotificationCenter.default.removeObserver(monitor) }
      if let disconnection { NotificationCenter.default.removeObserver(disconnection) }
      if source.isRunning { source.stopRunning() }
    }
    sink.async { [self] in
      playback = nil
      virtualCamera = nil
      broadcast = nil
      finish()
    }
  }
  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    let pts = sampleBuffer.presentationTimeStamp
    let t = pts.seconds - base
    guard t.isFinite else { return }
    do {
      if let src = sampleBuffer.imageBuffer {
        push(try picture.process(src, time: t, config: config, clickAge: clickAge()), pts)
      } else if sampleBuffer.numSamples > 0 {
        push(try Sound(capture: sampleBuffer), pts)
      }
    } catch { fail(error) }
  }
  private func demoFrame() {
    let pts = CMTime(value: demoIndex, timescale: 30)
    demoIndex += 1
    let cfg = config
    do {
      push(try picture.process(nil, time: pts.seconds, config: cfg), pts)
      var s = Sound(silence: 1600)
      s.process(pts.seconds, cfg)
      push(s, pts)
    } catch { fail(error) }
  }
  private func push(_ frame: Frame, _ pts: CMTime) {
    sink.async { [weak self] in
      guard let self else { return }
      self.w = CVPixelBufferGetWidth(frame.pixels)
      self.h = CVPixelBufferGetHeight(frame.pixels)
      do { try self.broadcast?(frame) } catch {
        self.broadcast = nil
        self.fail(error)
      }
      do { try self.virtualCamera?.send(frame) } catch {
        self.virtualCamera = nil
        self.cameraResult(false, error.localizedDescription)
      }
      do { try self.movie?.append(frame, pts) } catch { self.recordError(error) }
    }
    let ci = CIImage(cvPixelBuffer: frame.pixels)
    if let image = context.createCGImage(ci, from: ci.extent) {
      DispatchQueue.main.async { [weak self] in self?.onImage?(image, frame) }
    }
  }
  private func push(_ s: Sound, _ pts: CMTime) {
    sink.async { [weak self] in
      guard let self else { return }
      do { try self.movie?.append(s, pts) } catch { self.recordError(error) }
      do {
        if let msg = try self.playback?.play(s, demo: self.isDemo, settings: self.config, onClick: {
          self.lock.lock()
          self.echoTime = ProcessInfo.processInfo.systemUptime
          self.lock.unlock()
        }) {
          self.routeResult(true, msg)
        }
      } catch {
        self.playback = nil
        self.routeResult(false, error.localizedDescription)
      }
      if pts.seconds - self.lastMeter > 0.04 {
        self.lastMeter = pts.seconds
        let peak = s.samples.reduce(0 as Float) { max($0, abs($1)) }
        DispatchQueue.main.async { [weak self] in self?.onMeter?(peak) }
      }
    }
  }
  private func routeResult(_ yes: Bool, _ msg: String) {
    DispatchQueue.main.async { [weak self] in self?.onRoute?(yes, msg) }
  }
  func route(_ enabled: Bool) {
    sink.async { [self] in
      do {
        lock.lock()
        echoTime = nil
        lock.unlock()
        playback = enabled ? try Playback(demo: isDemo, seed: config.seed) : nil
        routeResult(
          enabled,
          enabled
            ? (isDemo ? "Тестовые щелчки в динамиках" : "Калибровка 6 с. Нажимай клавиши молча")
            : "Аудиовыход выключен")
      } catch {
        playback = nil
        routeResult(false, error.localizedDescription)
      }
    }
  }
  private func recordError(_ error: Error) {
    movie?.writer.cancelWriting()
    movie = nil
    DispatchQueue.main.async { [weak self] in self?.onRecording?(false, error.localizedDescription)
    }
  }
  func record(_ url: URL?) {
    sink.async { [self] in
      if let url {
        do {
          movie = try Movie(url, width: w, height: h, live: true)
          DispatchQueue.main.async { [weak self] in
            self?.onRecording?(true, "Запись в " + url.lastPathComponent)
          }
        } catch { recordError(error) }
      } else {
        finish()
      }
    }
  }
  private func finish() {
    guard let writer = movie else { return }
    movie = nil
    writer.finish { [weak self] error in
      DispatchQueue.main.async {
        self?.onRecording?(
          false, error?.localizedDescription ?? "Сохранено в " + writer.writer.outputURL.path)
      }
    }
  }
}
