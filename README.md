# VeilCast

**You stopped sharing your screen. Can your microphone still give you away?**

VeilCast is an experimental **video call privacy** tool for macOS and Windows. It changes where you appear to look and plays decoy clicks sampled from your own keyboard. The Rust engine runs locally and never reads which keys you press.

**Can AI tell the difference?** In our [blind test](#can-an-ai-hear-the-difference), a model mistook 3 of 12 decoys for real keystrokes. Your real clicks can still be heard.

**macOS 14+ · Windows x64 · Rust · v0.3.6**

[Download for macOS](https://github.com/bobjer/veilcast/releases/download/v0.3.6/VeilCast-0.3.6-macOS-arm64.zip) · [Download for Windows](https://github.com/bobjer/veilcast/releases/download/v0.3.6/VeilCast-0.3.6-windows-x64.zip) · [SHA256 checksums](https://github.com/bobjer/veilcast/releases/download/v0.3.6/SHA256SUMS.txt)

[Privacy checklist](#how-to-protect-personal-information-on-video-calls) · [Try it](#try-it) · [Blind test results](#can-an-ai-hear-the-difference) · [Build and verify](docs/verification.md)

## Which side looks like it’s reading?

![Two synchronized views of Johnny with enlarged eye movements below each face. Watch for a quick sideways jump.](docs/gaze-challenge.gif)

<details>
<summary><strong>Reveal the answer</strong></summary>

**Right.** Watch the pupils drift across a line, then jump back to the start. On the left, the gaze stays just below the lens and shifts between points on an imaginary face.

Both sides start with the **same three seconds** of [Johnny from the Xiph collection](https://media.xiph.org/video/derf/). Both use VeilCast. Only the gaze preset changes. The lower row magnifies the eyes.

This loop comes from the [four-mode renderer](macos/Checks/GazeModes.swift) in v0.3.5. The v0.3.6 update changed the audio engine.

</details>

## Can an AI hear the difference?

We gave GPT-6.3 Astra 24 mystery clips from the far end of a call. Twelve contained recorded keystrokes. Twelve contained clicks that VeilCast replayed from a different part of the same recording.

**Astra called three of the twelve decoys real. It also called three real clicks fake.** That happened both with and without Chrome echo cancellation.

| VeilCast | Echo cancellation off | Echo cancellation on |
| --- | ---: | ---: |
| 0.3.5 | 20/24 correct | 18/24 correct |
| **0.3.6** | **18/24 correct** | **18/24 correct** |

Four independent sessions heard numbered WAV files without the answer key. Each had to pick a side. We played both kinds of sound through the same speakers and recorded what reached the other end of a WebRTC call.

On v0.3.6, the model still got **75% right**. We reused one keyboard recording in one room. Nobody typed live during the calls. This test measures whether a model can distinguish the clips. It tells us nothing about whether a password can be recovered.

[Inspect all 96 decisions](docs/acoustic-replay.csv) · [Read the experiment log](docs/acoustic-replay.md) · [Compare the earlier digital tests](docs/call-validation.md)

## How to protect personal information on video calls

[Acoustic side-channel research](https://arxiv.org/abs/2308.01074) has shown that a trained model can classify keystrokes recorded over Zoom under controlled conditions. VeilCast plays decoy clicks, but the original clicks remain audible and its experiments do not establish whether typed information can be recovered.

- **Keyboard sound leakage.** Before typing sensitive information, mute the mic in your meeting app and turn off Keyboard Echo. Stay quiet during calibration because the samples can capture speech.
- **Webcam privacy.** Keep private screens, papers and reflections out of frame. Gaze correction changes eye movement. It leaves the rest of your surroundings visible.
- **Check the outgoing video.** Select OBS Virtual Camera in your meeting app and check its preview. On Windows, VeilCast passes through the original frame if the detector finds no face or more than one.

## Try it

The app controls are in Russian. The labels below match the app. For calls, choose **OBS Virtual Camera** as the camera in your meeting app. Keep your **physical microphone** and **stereo speakers** selected for audio. Keyboard Echo needs no virtual audio cable.

### macOS

Unpack the macOS ZIP and move `VeilCast.app` to `/Applications`. Install OBS Studio at `/Applications/OBS.app`. The download is ad hoc signed. Apple has not notarized it, so macOS may block the first launch. You can also build from source.

To build from source, install Swift development tools, Rust 1.88+ and OBS Studio at `/Applications/OBS.app`. The build copies Syphon and its license from OBS, then signs VeilCast locally. We tested with OBS 33.0.3.

```sh
./macos/build.sh
open build/VeilCast.app
```

1. **Preview.** Select a camera and click **Предпросмотр**. Grant camera and microphone access when prompted. The built-in camera is the first choice. You can select a USB camera and VeilCast remembers it. If it disconnects, VeilCast won’t silently switch cameras.
2. **Set up OBS once.** Enable the OBS camera extension under **System Settings → General → Login Items & Extensions → OBS**. Quit OBS and VeilCast, then run the commands for your installation.

**Downloaded app**

```sh
/Applications/VeilCast.app/Contents/MacOS/VeilCast --setup-virtual-camera
/Applications/VeilCast.app/Contents/MacOS/VeilCast --check-cameras
```

**Source build**

```sh
./macos/setup-virtual-camera.sh
./macos/setup-virtual-camera.sh --check
```

3. **Go live.** Reopen VeilCast and click **Включить для звонка**. VeilCast starts a background OBS instance with a separate 720p30 scene. Syphon sends processed frames directly to OBS without screen capture. **Остановить передачу** stops the output and closes that instance. If preview was already running, it stays local.

<details>
<summary>Preview, recording and manual outputs</summary>

**Глаз** magnifies an eye in preview only. **Исходник** bypasses effects across preview, recording and manual outputs. OBS transmission locks that switch. You can switch cameras during preview, but recording and transmission lock the camera choice.

**Записать MOV** saves processed video and audio. The **Видеовыход** menu also offers a window for OBS and an experimental VeilCast Camera output. The latter requires a separate system extension.

</details>

### Windows

If you have a packaged build, extract the entire ZIP and keep `_internal` beside `VeilCast.exe`. For a source build, install [uv](https://docs.astral.sh/uv/getting-started/installation/) and [rustup](https://rustup.rs/). Run these commands from the repository root in 64-bit PowerShell.

```powershell
rustup toolchain install 1.88.0-x86_64-pc-windows-gnu --profile minimal
$env:RUSTUP_TOOLCHAIN = '1.88.0-x86_64-pc-windows-gnu'
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\build.ps1
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\setup-virtual-camera.ps1 -CheckOnly
```

If the camera check fails, follow the [Windows registration and installation guide](windows/README.md). Open `build\windows\VeilCast\VeilCast.exe`, pick your camera and choose **Только предпросмотр** for preview or **Включить для звонка** for a call. VeilCast writes directly to the OBS virtual camera on Windows. Close any other program sending frames to it.

## Teach it your keyboard in six seconds

1. On Mac, start live preview or transmission, then click **Эхо клавиш**. On Windows, enable **Эхо клавиш** and choose a WASAPI microphone and stereo output **before** starting the camera.
2. Type random keys for six seconds. Stay quiet. The microphone can pick up nearby speech during calibration.
3. Keep typing. When a sound matches a learned attack and decays quickly, VeilCast plays a sampled click through the speakers. The microphone picks it up along with the actual sound.

VeilCast keeps up to 32 samples of up to 160 ms each in memory until the session stops. The bank cycles through the samples in shuffled order. Expect roughly 68–133 ms between the detected sound and the replayed attack, plus audio buffering. Your meeting app may filter out some clicks. Restart the session to recalibrate.

On the Mac demo screen, **Послушать** plays synthetic clicks without opening the microphone. Click again to stop.

## Choose what the camera sees

| Gaze preset | What changes |
| --- | --- |
| Camera with breaks · default | Looks toward the lens, glances away every 60–120 seconds, then returns after 0.65–1.6 seconds. |
| Direct | Holds eye contact without scheduled glances. |
| Video call | Looks just below the camera with small, irregular shifts. |
| Reading | Moves across a line in five stops, then jumps back. |
| Off | Keeps the original gaze while other effects stay available. |

**Shoulders** move slightly with replayed clicks. A segmentation mask helps keep the background still. **Iris reflections** can carry up to 128 characters of your choice, including Cyrillic. Clear the field for a plain highlight, set the effect to zero to remove it, or reset to `LOREM IPSUM`.

**Friendly expression** adjusts the mouth corners, cheeks and brows. On Mac it starts off, with strength set to 75% when enabled. Mac preferences persist locally. Windows settings last for the session.

In Video Call mode, VeilCast can reuse two small eye patches from the preceding two seconds during a nod. Fast movements can produce visible artifacts. Original reflections, gaze cues and real clicks can still come through. **Treat VeilCast as an experiment. Keep sensitive typing out of calls.**

## Under the hood

The [Rust core](src/lib.rs) has no third-party dependencies. Both platforms call the same [C API](include/veilcast.h). [Swift and Apple Vision](macos/Picture.swift) supply landmarks on macOS. [Python, MediaPipe and DirectShow](windows/engine.py) handle Windows. Linux still needs a platform adapter.

```sh
cargo test --locked --offline
```

[Verification and porting notes](docs/verification.md) · [Keyboard engine](src/echo.rs) · [Gaze engine](src/gaze.rs)

<details>
<summary>Earlier video experiments and GIFs</summary>

In the v0.3.3 blind viewing, Astra labeled both video-call clips as calls. Its answer changed on an identical control clip between runs. The two source videos were familiar to the developer. The experiment shows how the model described those clips, with no estimate of accuracy on new people.

- [Gaze comparison GIF](docs/expression/astra/call-eyes.gif) · [Method](docs/expression/astra/call-eyes.md) · [24 answers](docs/expression/astra/call-eyes-answers.md) · [Key and hashes](docs/expression/astra/call-eyes.csv)
- [Expression GIF](docs/expression/astra/face.gif) · [Eye contact GIF](docs/expression/astra/gaze.gif) · [Four modes](docs/expression/astra/modes.gif)
- [v0.3.2](docs/expression/astra/call.md) · [v0.3.1](docs/expression/astra/README.md) · [Original answers](docs/expression/astra/answers.md) · [Sol archive](docs/expression/README.md)

The original research notes and GIF captions are in Russian.

</details>
