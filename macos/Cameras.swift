import AVFoundation
import Foundation

struct CameraChoice: Identifiable, Equatable {
  let id: String
  let name: String
  let builtIn: Bool
  static func discover() -> [CameraChoice] {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
      mediaType: .video, position: .unspecified
    ).devices
      .filter {
        $0.isConnected && !["VeilCast Camera", "OBS Virtual Camera"].contains($0.localizedName)
      }
      .map {
        CameraChoice(
          id: $0.uniqueID, name: $0.localizedName, builtIn: $0.deviceType == .builtInWideAngleCamera
        )
      }
      .sorted { a, b in a.builtIn != b.builtIn ? a.builtIn : a.name < b.name }
  }
  static func selected(_ cameras: [CameraChoice], saved: String?) -> String {
    if let saved, !saved.isEmpty { return saved }
    return cameras.first(where: { $0.builtIn })?.id ?? cameras.first?.id ?? ""
  }
  static func input(_ id: String) throws -> AVCaptureDeviceInput {
    guard !id.isEmpty, let device = AVCaptureDevice(uniqueID: id), device.isConnected,
      device.hasMediaType(.video),
      !["VeilCast Camera", "OBS Virtual Camera"].contains(device.localizedName)
    else {
      throw Failure.message("Выбранная камера отключена. Укажи другой источник.")
    }
    return try AVCaptureDeviceInput(device: device)
  }
}
func verifyCameras() {
  let usb = CameraChoice(id: "usb", name: "USB", builtIn: false)
  let builtin = CameraChoice(id: "internal", name: "Built-in", builtIn: true)
  precondition(CameraChoice.selected([usb, builtin], saved: nil) == builtin.id)
  precondition(CameraChoice.selected([usb, builtin], saved: "usb") == usb.id)
  precondition(CameraChoice.selected([builtin], saved: "usb") == usb.id)
  precondition(CameraChoice.selected([], saved: nil).isEmpty)
  let list = CameraChoice.discover()
  print(
    "First launch:",
    list.first(where: { $0.id == CameraChoice.selected(list, saved: nil) })?.name ?? "none")
  for camera in list {
    guard let device = AVCaptureDevice(uniqueID: camera.id), device.hasMediaType(.video) else {
      exit(1)
    }
    print(camera.name, "•", camera.builtIn ? "built-in" : "external", "• resolved")
  }
}
