import AVFoundation
import AppKit

// Only VeilCast's own instance may be stopped. OBS loads a private scene with
// no capture sources except the Syphon server for this session.
final class OBSOutput {
  static let bundleID = "com.obsproject.obs-studio"
  static let application = URL(
    fileURLWithPath:
      ProcessInfo.processInfo.environment["VEILCAST_OBS_APP"] ?? "/Applications/OBS.app")
  static var cameraAvailable: Bool {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.external], mediaType: .video, position: .unspecified
    )
    .devices.contains { $0.isConnected && $0.localizedName == "OBS Virtual Camera" }
  }
  private let home = URL.applicationSupportDirectory.appending(path: "VeilCast/OBS-Studio")
  private var config: URL { home.appending(path: "Library/Application Support/obs-studio") }
  let publisher: SyphonOutput
  private var app: NSRunningApplication?
  private var control: URL { config.appending(path: "VeilCast.command") }
  private var monitor: Task<Void, Never>?
  private var stopped = false

  init() throws {
    guard Bundle(url: Self.application)?.bundleIdentifier == Self.bundleID else {
      throw Failure.message("Установи OBS Studio в /Applications")
    }
    guard NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    else {
      throw Failure.message("OBS уже открыт. Закрой его перед запуском из VeilCast.")
    }
    if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
      let version = Bundle(url: Self.application)?.object(
        forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
      version == "32.2.2"
    {
      throw Failure.message(
        "Обнови OBS до 33.0.3 или новее. Версия 32.2.2 падает при запуске на этом Mac.")
    }
    publisher = try SyphonOutput()
  }

  func configureCamera() throws {
    guard Self.cameraAvailable else {
      throw Failure.message(
        "В OBS запусти виртуальную камеру, разреши её расширение в настройках macOS и закрой OBS.")
    }
    try prepare(camera: true)
    print("VeilCast OBS profile ready at", config.path)
  }

  private func prepare(camera: Bool) throws {
    let fm = FileManager.default
    let scenes = config.appending(path: "basic/scenes")
    let profile = config.appending(path: "basic/profiles/VeilCast")
    for folder in [scenes, profile] {
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    // These files belong only to the managed instance. Never edit the user's OBS settings.
    let global = """
      [General]
      EnableAutoUpdates=false
      MacOSPermissionsDialogLastShown=1
      [Video]
      Renderer=OpenGL
      """
    let user = """
      [General]
      FirstRun=true
      ConfirmOnExit=false
      [Basic]
      Profile=VeilCast
      ProfileDir=VeilCast
      SceneCollection=VeilCast
      SceneCollectionFile=VeilCast
      ConfigOnNewProfile=false
      [BasicWindow]
      SysTrayEnabled=true
      SysTrayWhenStarted=true
      PreviewEnabled=true
      """
    let video = """
      [General]
      Name=VeilCast
      [Video]
      BaseCX=1280
      BaseCY=720
      OutputCX=1280
      OutputCY=720
      FPSType=0
      FPSCommon=30
      ColorFormat=NV12
      ColorSpace=709
      ColorRange=Partial
      [Audio]
      SampleRate=48000
      ChannelSetup=Stereo
      """
    for (file, contents) in [
      (config.appending(path: "global.ini"), global),
      (config.appending(path: "user.ini"), user), (profile.appending(path: "basic.ini"), video),
    ] {
      try (contents + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
    // The scene loads only the script shipped in the signed VeilCast bundle.
    var script: URL?
    if camera {
      guard let url = Bundle.main.url(forResource: "VeilCast", withExtension: "lua")
      else { throw Failure.message("Не найден модуль управления OBS") }
      script = url
      try command("wait")
    }
    let scene = try Self.scene(uuid: publisher.uuid, appName: publisher.appName, script: script)
    try scene.write(to: scenes.appending(path: "VeilCast.json"), options: .atomic)
  }

  static func scene(uuid: String, appName: String, script: URL?) throws -> Data {
    guard !uuid.isEmpty, !appName.isEmpty else {
      throw Failure.message("Syphon не опубликовал идентификатор сервера")
    }
    let name = "VeilCast"
    let input = "VeilCast Syphon"
    let sourceID = UUID().uuidString.lowercased()
    let source: [String: Any] = [
      "name": input, "id": "syphon-input", "versioned_id": "syphon-input", "uuid": sourceID,
      "settings": ["uuid": uuid, "name": name, "app_name": appName], "enabled": true,
    ]
    // OBS_BOUNDS_SCALE_INNER and centred alignment keep non-16:9 USB sources proportional.
    let item: [String: Any] = [
      "name": input, "source_uuid": sourceID, "id": 1, "visible": true, "locked": true,
      "pos": ["x": 640, "y": 360], "scale": ["x": 1, "y": 1], "align": 0,
      "bounds_type": 2, "bounds_align": 0, "bounds": ["x": 1280, "y": 720],
    ]
    let scene: [String: Any] = [
      "name": name, "id": "scene", "versioned_id": "scene", "uuid": UUID().uuidString.lowercased(),
      "settings": ["id_counter": 1, "items": [item]],
    ]
    var collection: [String: Any] = [
      "name": name, "current_scene": name, "current_program_scene": name,
      "scene_order": [["name": name]], "sources": [source, scene], "version": 1,
    ]
    if let script {
      collection["modules"] = [
        "scripts-tool": [["path": script.path, "settings": [:] as [String: String]]]
      ]
    }
    return try JSONSerialization.data(withJSONObject: collection, options: [.sortedKeys])
  }

  private func command(_ text: String) throws {
    try text.write(to: control, atomically: true, encoding: .utf8)
  }

  // On macOS --startvirtualcam can run before the asynchronous extension
  // activation. Wait for the current OBS instance and Syphon to be ready first.
  private func startupLog(since: Date) -> String {
    let logs = config.appending(path: "logs")
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: logs, includingPropertiesForKeys: [.creationDateKey]),
      let file = files.filter({ $0.pathExtension == "txt" }).max(by: {
        $0.lastPathComponent < $1.lastPathComponent
      }),
      let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
      created >= since,
      let log = try? String(contentsOf: file, encoding: .utf8)
    else { return "" }
    return log
  }

  // The callback and process handle are owned by the main thread. A cancelled launch
  // may still return a new process, which must also be closed.
  func launch(camera: Bool = true, report: @escaping (Result<Void, Error>) -> Void) throws {
    try prepare(camera: camera)
    let options = NSWorkspace.OpenConfiguration()
    options.activates = false
    options.hides = true
    options.createsNewApplicationInstance = true
    options.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path]
    options.arguments = [
      "--profile", "VeilCast", "--collection", "VeilCast", "--scene", "VeilCast",
      "--minimize-to-tray", "--disable-updater", "--only-bundled-plugins",
    ]
    if camera { options.environment["VEILCAST_COMMAND"] = control.path }
    let since = Date().addingTimeInterval(-1)
    monitor = Task { @MainActor [self] in
      do {
        let process = try await NSWorkspace.shared.openApplication(
          at: Self.application, configuration: options)
        guard !stopped else {
          process.terminate()
          return
        }
        app = process
        var requested = false
        var ready = false
        let deadline = ContinuousClock.now + .seconds(22)
        var lost = 0
        while !stopped {
          try await Task.sleep(for: .milliseconds(ready ? 1000 : 400))
          if process.isTerminated { throw Failure.message("Фоновый OBS закрылся") }
          if !ready {
            let log = camera ? startupLog(since: since) : ""
            if log.contains("Camera Extension user approval required") {
              throw Failure.message(
                "Разреши OBS в настройках macOS → Основные → Объекты входа и расширения → Расширения камеры"
              )
            }
            if camera && !requested && publisher.hasClients && Self.cameraAvailable
              && log.contains("macOS Camera Extension activated successfully")
            {
              try command("start")
              requested = true
            }
            if publisher.hasClients
              && (!camera || (requested && log.contains("==== Virtual Camera Start")))
            {
              ready = true
              report(.success(()))
            } else if ContinuousClock.now >= deadline {
              if camera && !Self.cameraAvailable {
                throw Failure.message(
                  "Разреши OBS в настройках macOS → Основные → Объекты входа и расширения → Расширения камеры"
                )
              }
              throw Failure.message(
                publisher.hasClients
                  ? "OBS не запустил виртуальную камеру" : "OBS не подключился к Syphon")
            }
          } else {
            lost = publisher.hasClients ? 0 : lost + 1
            if lost >= 3 { throw Failure.message("OBS отключился от Syphon") }
          }
        }
      } catch {
        if !stopped { report(.failure(error)) }
      }
    }
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    monitor?.cancel()
    monitor = nil
    if let app, !app.isTerminated {
      try? command("stop")
      app.terminate()
    }
    app = nil
    publisher.stop()
  }
}
