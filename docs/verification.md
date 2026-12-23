# Verification and integration

## macOS call video

Select a camera and click «Включить для звонка» (Enable for call). In the calling app, select OBS Virtual Camera, the physical microphone and stereo speakers. Grant camera and microphone access when prompted. If OBS requests extension permission, enable it under System Settings → General → Login Items & Extensions → OBS and retry.

VeilCast starts OBS in the background with a separate 1280 × 720, 30 fps scene and profile. Syphon supplies processed frames without screen capture. `macos/VeilCast.lua` starts the virtual camera after the extension connects. «Остановить передачу» (Stop transmission) stops virtual outputs and closes the OBS instance started by VeilCast. Close an already running OBS first. A preview started before the call remains local after transmission stops.

For manual control, use «Видеовыход» → «Включить VeilCast Camera» (Video output → Enable VeilCast Camera) or «Видеовыход» → «Окно для OBS» (Video output → Window for OBS). VeilCast Camera requires a separate system extension.

## Key echo

On macOS, start a live preview or call before clicking «Эхо клавиш» (Key echo). In demo mode, «Послушать» (Listen) plays synthetic sounds without a microphone and the same button stops them. On Windows, enable key echo and select a microphone and stereo speakers before starting the camera. Restart the session to recalibrate. On both systems select the physical microphone and stereo speakers in the calling app.

Type for the first six seconds without speaking. The app keeps up to 32 samples of up to 160 ms in memory until the session stops and does not write them to disk. Samples may contain speech. After calibration, a sharp sound can trigger playback through the speakers with a delay of 68–133 ms before the attack, plus buffer latency. The calling app may filter these sounds. A macOS MOV recording starts separately on request and saves video and audio. See the [0.3.6 acoustic test](acoustic-replay.md).

## macOS checks

```sh
cargo test --locked --offline
build/VeilCast.app/Contents/MacOS/VeilCast --check-cameras
build/VeilCast.app/Contents/MacOS/VeilCast --demo /tmp/veilcast-demo.mov
build/VeilCast.app/Contents/MacOS/VeilCast --baseline /tmp/veilcast-baseline.mov
```

Use a new, nonexistent path for each MOV. Manually check the demo, capture permissions, camera selection and switching, magnifier, MOV recording and audio. For system devices, compare video and audio in the receiving app.

The six-second `--demo` starts two seconds before the first gaze shift and exaggerates clicks, reflections and motion for inspection. `--baseline` records the same scene without effects. Neither needs a camera or microphone.

After building, run `./macos/check-vision.sh /path/to/astronaut.png` to check Vision and real input formats. The [NASA test portrait from scikit-image](https://raw.githubusercontent.com/scikit-image/scikit-image/v0.22.0/skimage/data/astronaut.png) is suitable. The check compares pixels around both eyes and the shoulders, checks audio sample passthrough and does not modify the image. `build/VeilCast.app/Contents/MacOS/VeilCast --check-obs-link` checks the application-to-OBS link with synthetic frames. It does not verify a virtual camera in a call.

Capture initially selects the largest face, then favors a face matching position and size. Shoulder processing pauses without a matching visible face. Vision shoulder confidence must exceed 0.38. With a visible face, a missing joint may be estimated from the segmentation-mask contour. Each side is measured independently and its last measurement may be held for up to 0.38 seconds while the face matches. The contour is approximate and depends on visibility, segmentation and framing. Shoulders outside the frame are not reconstructed.

The `--check-obs-usb` report counts output frames with each signal. `baseline` uses Vision's first person and the previous threshold, `pose` uses the selected person's joints, `contour` uses the contour, `heldOnly` uses held points without current joints or contour, and `both` means both final points are present. These counts overlap and do not add up to the total frame count.

To replay local video, install `ffmpeg` and the project build tools. [Xiph](https://media.xiph.org/video/derf/) provides sample videos. Select a local file containing a person with visible shoulders.

```sh
./macos/Checks/replay-shoulders.sh /path/to/video.mp4
```

The script feeds 1280 × 720 frames at 30 fps to the processor without a camera or microphone. `tracked` counts frames with at least one shoulder point, including held points. `switches` counts transitions between shoulder presence and absence, and `maxGap` is the longest sequence without a shoulder. These are coverage measures, not proof of position accuracy.

## Historical HAL and system camera checks

These commands concern the previous virtual microphone path and are not required for 0.3.5 key echo. The HAL test loads the driver only in a test process. System installation required administrator rights.

```sh
./macos/Audio/build.sh
./macos/Camera/build.sh
build/VeilCast.app/Contents/MacOS/VeilCast --check-routing
```

The historical camera-enabled package uses `macos/package-native.sh` and requires signatures, profiles and a system extension. These checks do not establish that key echo works in a call.

## Historical local WebRTC checks

These scenarios use the obsolete virtual microphone path and do not check 0.3.5 key echo. They require Google Chrome at `/Applications/Google Chrome.app`, Node.js with `require('playwright')` available, and project build tools. Prepare the helpers and test synthetic video and audio without device access.

```sh
./macos/Checks/prepare-call.sh
node macos/Checks/call.cjs --self-test
```

For live checks, replace `--self-test` with one of the modes below. Chrome needs macOS permission for the selected devices and each mode requires an installed `VeilCast Microphone`.

- `--processed-usb` uses the USB test camera and the microphone specified by `VEILCAST_TEST_MICROPHONE` (exact browser device name without the trailing hardware ID or Built-in suffix) in Chrome, sends processed video through a browser video stream and audio through the virtual microphone. It works without a registered virtual camera.
- `--browser-usb` sends unprocessed `USB CAMERA` video and only synthetic clicks through the virtual microphone.
- `--native` checks both VeilCast system devices. First select the USB camera in the app, start capture and enable both virtual outputs. It fails if the camera is not registered.
- `--obs` selects exactly `OBS Virtual Camera` and `VeilCast Microphone`. The test client asks Chrome to preserve resolution, but other calling apps may reduce it.

For the full historical path run `./macos/Checks/check-obs-call.sh` with OBS closed. It requires a signed `/Applications/VeilCast.app`, an enabled OBS Virtual Camera, a physical `USB CAMERA` and Playwright. The script runs `--check-obs-usb` through the call button's processor, connects two `--obs` clients and checks stopping. Its USB selection does not change the saved camera.

Both participants run locally in Chrome. The test measures received frames and audio without saving media or using a public signaling server. WebRTC counters cover the entire call, including startup. In `--processed-usb`, frames and audio blocks are also counted separately for ten seconds after connection.

## Integration

The [C interface](../include/veilcast.h) uses BGRA with row stride in bytes, interleaved Float32 audio, pixel coordinates from the top-left corner, shared session time in seconds and one seed for both streams. For each frame pass points to `vc_track` and copy the result. In call mode, `vc_call_eyes_pose` can adjust a copy of the points and eyelids before `vc_expression`, `vc_gaze_mode` and `vc_video_text`. For key echo, create state with `vc_echo_new`, pass mono input and stereo output to `vc_echo`, then release it with `vc_echo_free`. Integration examples are in [Picture.swift](../macos/Picture.swift), [Media.swift](../macos/Media.swift) and [engine.py](../windows/engine.py).

The Windows adapter uses MediaPipe and system input and output. Linux remains untested and would need a landmark detector and system input and output.
