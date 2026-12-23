# VeilCast 0.3.6 for Windows

## Run from the archive

Extract the entire ZIP into a separate folder and open `VeilCast.exe`. The required `_internal` directory must remain beside the EXE. Select a camera and click «Включить для звонка» (Enable for call) or «Только предпросмотр» (Preview only). The camera and microphone do not start automatically. Select OBS Virtual Camera in your calling app. VeilCast sends video directly to that device. Close other programs already sending video to it.

Audio is optional. Before starting, enable «Эхо клавиш» (Key echo) and select the input microphone and Windows WASAPI stereo speakers. Select the physical microphone and stereo speakers in the calling app. Stop and restart the session to recalibrate.

During calibration, type for six seconds without speaking. Up to 32 samples of up to 160 ms are kept in memory until the session stops and are not written to disk. They may contain speech. A sharp sound can then trigger playback with a delay of 68–133 ms before the attack, plus buffer latency. Results are not guaranteed and the calling app may filter the sounds. See the [0.3.6 report](../docs/acoustic-replay.md).

## OBS Virtual Camera

[OBS Studio 33.0.3](https://github.com/obsproject/obs-studio/releases/tag/33.0.3) was tested. The archive places the setup script beside `VeilCast.exe`. When running from that folder, use `.\setup-virtual-camera.ps1`. The commands below run from the source project root in 64-bit PowerShell.

```powershell
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\setup-virtual-camera.ps1 -CheckOnly
```

If the check fails, open PowerShell as administrator and choose one command. The first registers the camera from the installed OBS. The second can also install OBS after verifying its SHA-256 and digital signature.

```powershell
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\setup-virtual-camera.ps1
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\setup-virtual-camera.ps1 -Install
```

The execution policy parameter applies to this PowerShell invocation. See the [OBS instructions](https://obsproject.com/kb/virtual-camera-troubleshooting) and [pyvirtualcam 0.13.0 documentation](https://pypi.org/project/pyvirtualcam/0.13.0/).

## Build

You need 64-bit PowerShell, [uv](https://docs.astral.sh/uv/getting-started/installation/), [rustup](https://rustup.rs/) and network access for the initial dependency download. Run the commands below from the project root. The first is needed only if the specified Rust toolchain is missing. The environment variable selects the GNU toolchain tested on Windows x64 for the current PowerShell window. The script creates a Python 3.11 `.venv`, builds `veilcast.dll` and packages the program directory with PyInstaller.

```powershell
rustup toolchain install 1.88.0-x86_64-pc-windows-gnu --profile minimal
$env:RUSTUP_TOOLCHAIN = '1.88.0-x86_64-pc-windows-gnu'
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\build.ps1
```

The result is in `build\windows\VeilCast`. Keep the whole directory when transferring it. `-SkipPackage` builds and checks the source without packaging. `-Headless` checks the controls without a visible window and works in Windows SSH session 0.

```powershell
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\build.ps1 -Headless
powershell.exe -ExecutionPolicy RemoteSigned -File .\windows\build.ps1 -Headless -SkipPackage
```

## Verification

The video checks use a local file and do not open a physical camera or microphone. The optional `--output` saves the processed video. Add `--verify-camera` to check the virtual camera.

```powershell
.\build\windows\VeilCast\VeilCast.exe --check-controls
.\build\windows\VeilCast\VeilCast.exe --test-video .\input.mp4 --output .\processed.mp4
.\build\windows\VeilCast\VeilCast.exe --test-video .\input.mp4 --verify-camera
```

Run additional tests from the project root with `cargo test --locked --offline --lib`, `.\.venv\Scripts\python.exe windows\test_adapter.py` and `.\.venv\Scripts\python.exe windows\check_echo.py`. Put a test file at `build\fixtures\akiyo.mp4` to check the modes. The corresponding test is skipped without it.

Only `--verify-camera` adds test markers to frames sent to the virtual camera. A separate stream reads OBS Virtual Camera via DirectShow and checks each frame's number and content outside the marker against a downscaled image. Markers are not added to saved video or normal calls.

The historical 0.3.3 check extracted a standalone 134 MiB ZIP separately and ran `--check-controls` and `--test-video`. Both test clips processed all 90 frames. OBS confirmed 88 distinct Akiyo frames and 89 Johnny frames. This test includes receiver startup time and does not measure network loss. See the [0.3.3 report](../docs/windows-0.3.3.json). At that time, the physical camera and microphone, interactive view in a user session and external calls had not been tested. `--check-ui` could not display a window before user login.
