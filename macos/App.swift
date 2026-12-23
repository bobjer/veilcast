import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

private let mint = Color(red: 0.37, green: 0.90, blue: 0.78)

final class Studio: ObservableObject {
  @Published var settings = Settings.restored() {
    didSet {
      settings.saveChanges(from: oldValue)
      session?.config = settings
    }
  }
  @Published var image: CGImage?
  @Published var demo = true
  @Published var recording = false
  @Published var busy = false
  @Published var routing = false
  @Published var cameraRouting = false
  let installer = CameraInstaller()
  func installCamera() {
    installer.notify = { [weak self] text in self?.status = text }
    installer.request()
  }
  func routeCamera() { session?.cameraRoute(!cameraRouting) }
  @Published var loupe = false
  @Published var eyes = false
  @Published var shoulders = false
  @Published var level: Float = 0
  @Published var status = "Демо работает без камеры и микрофона"
  @Published private(set) var cameras: [CameraChoice] = []
  @Published private(set) var cameraID = ""
  private let cameraKey = "selectedCamera"
  private var session: Session?

  enum CallState { case off, starting, active }
  @Published private(set) var call: CallState = .off
  private var output: OBSOutput?
  private var firstFrameTimeout: DispatchWorkItem?
  private var ownsCapture = false
  private var testLink = false
  var checkResult: ((Bool, String) -> Void)?
  var frames = 0, eyeFrames = 0, shoulderFrames = 0
  private var poseOnly = 0, fromPose = 0, fromContour = 0, heldOnly = 0, both = 0
  var inCall: Bool { call != .off }

  func toggleCall(testLink: Bool = false) {
    if inCall {
      endCall("Передача в звонок остановлена")
      return
    }
    guard !busy, !recording else { return }
    guard testLink || available else {
      callFailed("Выбери доступную камеру")
      return
    }
    guard !settings.bypass else {
      callFailed("Выключи «Исходник», чтобы передавать обработанное видео")
      return
    }
    do {
      output = try OBSOutput()
    } catch {
      callFailed(error.localizedDescription)
      return
    }
    self.testLink = testLink
    ownsCapture = demo && !testLink
    call = .starting
    frames = 0
    eyeFrames = 0
    shoulderFrames = 0
    poseOnly = 0
    fromPose = 0
    fromContour = 0
    heldOnly = 0
    both = 0
    status = "Ожидаю первый кадр из VeilCast…"
    if ownsCapture { start(false) } else { waitForFrame() }
  }

  private func waitForFrame() {
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.firstFrameTimeout != nil else { return }
      self.callFailed("Камера не передала кадры. Проверь источник.")
    }
    firstFrameTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
  }

  private func beginBroadcast(_ current: Session) {
    guard let output, current.isDemo == testLink else { return }
    firstFrameTimeout?.cancel()
    firstFrameTimeout = nil
    status = "Подключаю Syphon и OBS…"
    current.setBroadcast(output.publisher.send) { [weak self, weak output] error in
      guard let self, let output, self.output === output else { return }
      if let error {
        self.callFailed(error.localizedDescription)
        return
      }
      do {
        try output.launch(camera: !self.testLink) { [weak self, weak output] result in
          guard let self, let output, self.output === output else { return }
          switch result {
          case .success:
            self.call = .active
            self.status =
              self.testLink
              ? "OBS получает тестовые кадры Syphon"
              : "В звонке выбери OBS Virtual Camera и обычный микрофон"
            self.checkResult?(true, self.status)
          case .failure(let error): self.callFailed(error.localizedDescription)
          }
        }
      } catch { self.callFailed(error.localizedDescription) }
    }
  }

  private func callFailed(_ message: String) {
    endCall(message)
    checkResult?(false, message)
  }
  private func releaseOutput() {
    firstFrameTimeout?.cancel()
    firstFrameTimeout = nil
    if output != nil {
      session?.setBroadcast(nil) { _ in }
      routing = false
    }
    output?.stop()
    output = nil
    call = .off
    ownsCapture = false
    testLink = false
  }
  func endCall(_ message: String) {
    let stopCapture = ownsCapture
    releaseOutput()
    if stopCapture && !demo && !busy { start(true) }
    status = message
  }

  var available: Bool { cameras.contains(where: { $0.id == cameraID }) }
  func refresh() {
    cameras = CameraChoice.discover()
    if cameraID.isEmpty {
      cameraID = CameraChoice.selected(
        cameras, saved: UserDefaults.standard.string(forKey: cameraKey))
    }
  }
  func choose(_ id: String) {
    guard id != cameraID, !recording, !busy, let item = cameras.first(where: { $0.id == id }) else {
      return
    }
    func save() {
      cameraID = id
      UserDefaults.standard.set(id, forKey: cameraKey)
      status = "Выбрана камера " + item.name
    }
    guard let current = session, !demo else {
      save()
      return
    }
    busy = true
    current.switchCamera(id) { [weak self, weak current] error in
      guard let self, self.session === current else { return }
      self.busy = false
      if let error { self.status = error } else { save() }
    }
  }
  private var focus: CGRect?
  var preview: CGImage? {
    if loupe, let focus { return image?.cropping(to: focus) }
    return image
  }

  func start(_ test: Bool) {
    guard !recording && !busy else { return }
    session?.stop()
    session = nil
    image = nil
    level = 0
    routing = false
    eyes = false
    shoulders = false
    demo = test
    if test {
      connect(true)
      return
    }
    busy = true
    status = "Ожидаю разрешения macOS"
    Task { @MainActor in
      let v = await AVCaptureDevice.requestAccess(for: .video)
      let a = v ? await AVCaptureDevice.requestAccess(for: .audio) : false
      self.busy = false
      if v && a {
        if self.inCall { self.waitForFrame() }
        self.connect(false)
      } else {
        self.connect(true)
        self.callFailed("Нужен доступ к камере и микрофону в настройках конфиденциальности macOS")
      }
    }
  }
  private func connect(_ test: Bool) {
    let s = Session(demo: test, cameraID: cameraID)
    cameraRouting = false
    s.onCameraRoute = { [weak self, weak s] on, msg in
      guard let self, self.session === s else { return }
      self.cameraRouting = on
      self.status = msg
    }
    session = s
    demo = test
    settings.seed = UInt64.random(in: 1 ... .max)
    s.config = settings
    s.onImage = { [weak self, weak s] img, f in
      guard let self, let s, self.session === s else { return }
      if self.inCall {
        self.frames += 1
        if f.hasEyes { self.eyeFrames += 1 }
        if f.hasShoulders { self.shoulderFrames += 1 }
        if self.checkResult != nil {
          let sample = f.shoulderSample
          if sample.firstPose { self.poseOnly += 1 }
          if f.marks[8] > 0 && f.marks[10] > 0 { self.both += 1 }
          if sample.direct { self.fromPose += 1 }
          if sample.contour { self.fromContour += 1 }
          if sample.held && !sample.direct && !sample.contour { self.heldOnly += 1 }
        }
        if self.firstFrameTimeout != nil { self.beginBroadcast(s) }
      }
      self.eyes = f.hasEyes
      self.shoulders = f.hasShoulders
      if f.hasEyes {
        let w = min(CGFloat(img.width), max(64, CGFloat(f.marks[2]) * 5.5))
        self.focus = CGRect(
          x: CGFloat(f.marks[0]) - w / 2, y: CGFloat(f.marks[1]) - w * 0.28125, width: w,
          height: w * 0.5625
        )
        .intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
      } else {
        self.focus = nil
      }
      self.image = img
    }
    s.onMeter = { [weak self, weak s] value in
      guard let self, self.session === s else { return }
      self.level = max(self.level * 0.78, min(sqrt(value) * 2.0, 1))
    }
    s.onFailure = { [weak self, weak s] msg in
      guard let self, self.session === s, self.session != nil else { return }
      let wasCalling = self.inCall
      self.releaseOutput()
      self.session?.stop()
      self.session = nil
      self.image = nil
      self.recording = false
      self.routing = false
      self.busy = false
      if !test { self.connect(true) }
      self.status = msg
      if wasCalling { self.checkResult?(false, msg) }
    }
    s.onRecording = { [weak self] active, msg in
      self?.recording = active
      self?.busy = false
      self?.status = msg
    }
    s.onRoute = { [weak self, weak s] active, msg in
      guard let self, self.session === s else { return }
      self.routing = active
      self.status = msg
    }
    status =
      test ? "Демо работает без камеры и микрофона" : "Локальная обработка камеры и микрофона"
    s.start()
  }
  func route() { session?.route(!routing) }
  // Opt-in, time-limited diagnostic. Never switches the saved camera or records media.
  func runCallCheckIfRequested() {
    guard let arg = CommandLine.arguments.dropFirst().first,
      ["--check-obs-link", "--check-obs-usb"].contains(arg)
    else { return }
    let live = arg == "--check-obs-usb"
    if live {
      let matching = cameras.filter { $0.name == "USB CAMERA" }
      guard matching.count == 1, let device = matching.first else {
        fputs("Expected one USB CAMERA\n", stderr)
        NSApplication.shared.terminate(nil)
        return
      }
      cameraID = device.id
    }
    checkResult = { [weak self] success, message in
      guard let self else { return }
      fputs("VeilCast check ready=\(success) live=\(live) \(message)\n", stderr)
      DispatchQueue.main.asyncAfter(deadline: .now() + (success ? (live ? 34 : 3) : 0)) {
        fputs(
          "VeilCast check frames=\(self.frames) eyes=\(self.eyeFrames) shoulders=\(self.shoulderFrames) both=\(self.both) baseline=\(self.poseOnly) pose=\(self.fromPose) contour=\(self.fromContour) heldOnly=\(self.heldOnly)\n",
          stderr)
        if self.inCall { self.toggleCall() }
        self.close()
        NSApplication.shared.terminate(nil)
      }
    }
    toggleCall(testLink: !live)
  }

  func toggleMovie() {
    if recording {
      busy = true
      session?.record(nil)
      return
    }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.quickTimeMovie]
    panel.nameFieldStringValue = "VeilCast-" + String(Int(Date().timeIntervalSince1970)) + ".mov"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard !FileManager.default.fileExists(atPath: url.path) else {
      status = "Укажи новое имя файла"
      return
    }
    busy = true
    session?.record(url)
  }
  func close() {
    releaseOutput()
    session?.stop()
    session = nil
    image = nil
  }
}

struct Monitor: View {
  let image: CGImage?
  var body: some View {
    ZStack {
      Color.black
      if let image {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
      }
    }.ignoresSafeArea()
  }
}

struct Controls: View {
  @ObservedObject var model: Studio
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismissWindow) private var dismissWindow
  private func slider(
    _ icon: String, _ title: String, _ value: Binding<Float>, _ range: ClosedRange<Float> = 0...1
  ) -> some View {
    VStack(spacing: 6) {
      HStack {
        Image(systemName: icon).foregroundStyle(mint).frame(width: 18)
        Text(title).fontWeight(.medium)
        Spacer()
        Text("\(Int((value.wrappedValue*100).rounded()))%").monospacedDigit().foregroundStyle(
          .secondary)
      }
      Slider(value: value, in: range).controlSize(.small).tint(mint)
    }
  }
  private func flag(_ name: String, _ ok: Bool) -> some View {
    HStack(spacing: 5) {
      Circle().fill(ok ? mint : Color.orange).frame(width: 6, height: 6)
      Text(name).font(.caption)
    }.foregroundStyle(.secondary)
  }
  var body: some View {
    VStack(spacing: 18) {
      HStack(spacing: 10) {
        Image(systemName: "eye.circle.fill").font(.system(size: 32)).foregroundStyle(mint)
        Text("VeilCast").font(.system(size: 23, weight: .semibold, design: .rounded))
        Spacer()
        Picker("Камера", selection: Binding(get: { model.cameraID }, set: { model.choose($0) })) {
          if !model.available {
            Text(model.cameras.isEmpty ? "Нет камер" : "Камера недоступна").tag(model.cameraID)
          }
          ForEach(model.cameras) { item in Text(item.name).tag(item.id) }
        }.frame(maxWidth: 232).disabled(model.busy || model.recording || model.inCall)
        if model.recording {
          Label("Запись", systemImage: "record.circle.fill").foregroundStyle(.red)
        }
        Button {
          model.start(!model.demo)
        } label: {
          Label(
            model.demo ? "Предпросмотр" : "Остановить захват",
            systemImage: model.demo ? "video.fill" : "stop.fill")
        }.disabled(
          model.busy || model.recording || model.inCall || (model.demo && !model.available))
        Button {
          model.toggleCall()
        } label: {
          Label(
            model.call == .starting
              ? "Отменить" : model.inCall ? "Остановить передачу" : "Включить для звонка",
            systemImage: model.inCall ? "stop.fill" : "video.badge.waveform.fill")
        }.buttonStyle(.borderedProminent).tint(model.inCall ? .orange : mint)
          .foregroundStyle(.black).disabled(
            model.busy || model.recording || (!model.inCall && !model.available)
          )
          .help("Камера → VeilCast → Syphon → OBS Virtual Camera. Для звука выбери обычный микрофон")
      }
      HStack(alignment: .top, spacing: 22) {
        VStack(spacing: 13) {
          Monitor(image: model.preview).aspectRatio(16 / 9, contentMode: .fit).clipShape(
            RoundedRectangle(cornerRadius: 14)
          )
          .overlay(alignment: .topLeading) {
            Text(model.settings.bypass ? "ИСХОДНИК" : model.demo ? "ДЕМО" : "КАМЕРА")
              .font(.system(size: 10, weight: .bold)).tracking(1.1).padding(.horizontal, 10)
              .padding(.vertical, 5)
              .background(.black.opacity(0.64), in: Capsule()).padding(12)
          }
          HStack(spacing: 14) {
            flag("Глаза", model.eyes)
            flag("Плечи", model.shoulders)
            Image(systemName: "waveform")
            ProgressView(value: model.level).frame(maxWidth: 92).tint(mint)
            Spacer()
            Toggle(isOn: $model.loupe) { Label("Глаз", systemImage: "plus.magnifyingglass") }
              .toggleStyle(.button).disabled(!model.eyes && !model.loupe)
            Toggle("Исходник", isOn: $model.settings.bypass).toggleStyle(.button).disabled(
              model.inCall
            )
            .help("Отключает все эффекты в предпросмотре, выходе и записи")
          }
          Divider()
          HStack {
            Button {
              model.toggleMovie()
            } label: {
              Label(
                model.recording ? "Завершить" : "Записать MOV",
                systemImage: model.recording ? "stop.circle" : "record.circle")
            }.disabled(model.busy || model.image == nil || model.inCall)
            Button {
              model.route()
            } label: {
              Label(
                model.routing
                  ? "Выключить звук" : model.demo ? "Послушать" : "Эхо клавиш",
                systemImage: model.routing ? "speaker.slash" : "waveform")
            }.disabled(model.busy)
            Spacer()
            Menu {
              Button(model.cameraRouting ? "Выключить VeilCast Camera" : "Включить VeilCast Camera")
              { model.routeCamera() }
              if CameraInstaller.bundled {
                Button("Активировать расширение macOS…") { model.installCamera() }
              }
              Divider()
              Button("Окно для OBS") { openWindow(id: "out") }
            } label: {
              Label(model.cameraRouting ? "VeilCast Camera" : "Видеовыход", systemImage: "video")
            }
            .fixedSize().disabled(model.busy || model.image == nil || model.inCall)
          }
          Text(model.status).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).lineLimit(2).textSelection(.enabled)
        }
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("Эффекты").font(.title3.bold())
            Spacer()
            Button("Сбросить") {
              let seed = model.settings.seed
              model.settings = Settings()
              model.settings.seed = seed
            }.buttonStyle(.plain).foregroundStyle(mint)
          }
          Group {
            Picker("Взгляд", selection: $model.settings.gazeMode) {
              ForEach(GazeMode.allCases, id: \.self) { mode in
                Text(mode.label).tag(mode)
              }
            }.pickerStyle(.menu)
            Text(model.settings.gazeMode.hint)
              .font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            if model.settings.gazeMode != .off {
              slider("scope", "Сила коррекции", $model.settings.gaze)
              slider("arrow.up.and.down", "Высота взгляда", $model.settings.height, -0.25...0.25)
            }
            Divider()
            Toggle("Дружелюбное выражение", isOn: $model.settings.friendly)
              .toggleStyle(.switch).controlSize(.small).tint(mint)
              .help("Мягкая улыбка, лёгкий подъём щёк и расслабление бровей")
            if model.settings.friendly {
              slider("face.smiling", "Сила мимики", $model.settings.expression)
            }
            Divider()
            slider("sparkles", "Блики с текстом", $model.settings.eyes)
            HStack(spacing: 8) {
              Text("Текст").font(.caption).foregroundStyle(.secondary)
              TextField(
                "Текст в бликах",
                text: Binding(
                  get: { model.settings.reflectionText },
                  set: { model.settings.reflectionText = ReflectionStrip.line($0) }
                ), prompt: Text("Без текста")
              )
              .textFieldStyle(.roundedBorder)
              .labelsHidden().accessibilityLabel("Текст в бликах")
              .help("До 128 символов. Удали текст, чтобы оставить только блики.")
            }
            Divider()
            slider("keyboard", "Щелчки клавиш", $model.settings.clicks)
            slider("figure.arms.open", "Движения плеч", $model.settings.shoulders)
          }.disabled(model.settings.bypass)
        }.padding(19).frame(width: 306).background(
          .white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
      }
      Spacer(minLength: 0)
    }.padding(22).frame(minWidth: 980, minHeight: 630)
      .background(Color(red: 0.063, green: 0.079, blue: 0.102)).preferredColorScheme(.dark)
      .onAppear {
        model.refresh()
        model.start(true)
        model.runCallCheckIfRequested()
      }
      .onReceive(
        NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)
      ) { _ in model.refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)
      ) { _ in model.refresh() }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification))
    { _ in model.close() }
      .onDisappear {
        model.close()
        dismissWindow(id: "out")
      }
  }
}

@main
struct VeilCast: App {
  @StateObject var model = Studio()
  init() {
    if CommandLine.arguments.dropFirst().first == "--setup-virtual-camera" {
      do {
        try OBSOutput().configureCamera()
        exit(0)
      } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
      }
    }
    if CommandLine.arguments.dropFirst().first == "--check-routing" {
      do {
        try VirtualCamera.verifyQueue()
        print("Audio route uses stereo speakers")
        exit(0)
      } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
      }
    }
    if CommandLine.arguments.dropFirst().first == "--check-cameras" {
      print(
        "Access camera=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) microphone=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)"
      )
      print("OBS Virtual Camera registered:", OBSOutput.cameraAvailable)
      verifyCameras()
      exit(0)
    }
    if CommandLine.arguments.count == 3,
      ["--demo", "--baseline"].contains(CommandLine.arguments[1])
    {
      do {
        try renderDemo(
          URL(fileURLWithPath: CommandLine.arguments[2]),
          bypass: CommandLine.arguments[1] == "--baseline")
        exit(0)
      } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
      }
    }
  }
  var body: some Scene {
    Window("VeilCast", id: "main") { Controls(model: model) }
      .defaultSize(width: 1060, height: 640).windowResizability(.contentMinSize)
    Window("VeilCast Output", id: "out") { Monitor(image: model.image) }
      .defaultSize(width: 960, height: 540).windowStyle(.hiddenTitleBar)
  }
}
