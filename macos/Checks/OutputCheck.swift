import AVFoundation
import Foundation

// Exercises the actual HAL output without routing a physical microphone or playing a speaker.
@main
struct OutputCheck {
  static func main() throws {
    guard CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--veilcast-audio-only",
      Playback.device() != nil
    else { exit(2) }
    let player = try Playback(loopback: true)
    let config = Settings(clicks: 0.95, seed: 89)
    let stop = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
    stop.setEventHandler { exit(0) }
    stop.resume()
    let timer = DispatchSource.makeTimerSource(queue: .main)
    var index = 0
    timer.schedule(deadline: .now(), repeating: .milliseconds(20))
    timer.setEventHandler {
      if index >= 1800 { exit(2) }
      var chunk = Sound(silence: 960)
      chunk.process(Double(index) * 0.02, config)
      do { try player.play(chunk) } catch {
        fputs("VeilCast Microphone output failed\n", stderr)
        exit(2)
      }
      index += 1
    }
    timer.resume()
    print("Source: Rust keyboard sounds only -> VeilCast Microphone")
    withExtendedLifetime((stop, timer)) { dispatchMain() }
  }
}
