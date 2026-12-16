<p align="center">
  <img src="assets/icon/icon.png" width="128" alt="thermaLab Bird icon">
</p>

# thermaLab Bird

thermaLab Bird is a GPL-3.0 fork of [thezenox/thermaLab](https://github.com/thezenox/thermaLab)
for finding birds at night and observing wildlife in the field with an Android
phone and a USB-C thermal camera. It supports the InfiRay T2S+, P2 Pro,
Topdon TC001 and related models without a vendor app.

## Bird features

### Dual-camera birding

Add **Dual camera** under **Settings → Viewer shortcuts** or assign it to
the **Toolbar shortcut button**. Tap the shortcut to show the thermal image
and the rear camera preview together in picture-in-picture mode. The rear
preview uses Android’s public Camera2 API. Tap the inset to swap views.

- With the visible view in front, tap a subject to focus. On supported phones,
  adjust exposure by up to ±2 EV. The controls fade after one second.
- The floating zoom selector offers 1×, 3×, 6× and 8× as supported by the
  camera. Phones supporting 10× use that in place of 8×. These are requests,
  not proof of optical zoom. To check 3× and 10× separately, use **ⓘ →
  Test lens** in Dual mode. [Field test and result labels](docs/rear-lens-probe.md).
- To mark where the thermal crosshair points, open **Edit → Calibrate ring**
  and drag the ring over the same landmark in the visible view. Tap **Done**
  to lock it. The app saves the position and adjusts the ring as you zoom.
  The visible preview and its ring stay out of thermal photos and videos.

### Thermal enhancement and highlight

**Enhance** offers two GPU upscaling modes. V1 uses clamped Catmull–Rom
interpolation and RCAS sharpening. V2 adds self-guided detail enhancement
(DDE) in the temperature domain and uses SGSR upscaling with RCAS.
**Anti-sky** uses plateau histogram equalization (Plateau HE) to keep cold
sky from dominating the scale. In **Edit**, highlight the hottest 5–40% of
the scale or choose **Bird alert** (观鸟红热) or **Bird dusk** (夜观琥珀).

### Field ergonomics and layout

- **Focus assist** shows an 85% mark and a resettable peak in the top margin.
  It starts enabled and remembers your preference. In landscape the colour
  scale moves into the margin, while exports keep it inside the image.
- The display rotates in all four directions. Double-tap for a clean view
  and double-tap again to bring back the controls.
- Customize the bottom shortcuts and the primary button beside the release.
  With volume shortcuts enabled, volume up cycles thermal zoom and volume
  down triggers shutter correction.
- The grouped settings cards include a dark red **Night vision UI** and
  language choices for English, Chinese or the system default.

### Live stream security

Streaming stays off after an app restart. The server checks browser WebSocket
`Origin` headers against the requested host and port. Enable **Require access PIN**
for a random six-digit PIN covering the live view, remote control and CSV
access (`/csv` and `/csvdata`). Choosing **New PIN** disconnects existing viewers.

## Features

- **Live thermal view** with centre, hottest and coldest spot, a colour scale
  and a timestamp in the picture
- **Measurement points**: long-press to add, drag to move, drag onto the bin to
  delete (up to 8)
- **Temperature readings** based on the camera's factory calibration
- **Automatic shutter correction**, repeated on its own while the camera
  warms up
- **Lens shading correction** against warmer edges and a cooler centre
- **Photo and video** (H.264) into the gallery album *thermaLab*, including all
  markers
- **CSV temperature log** of hottest, coldest, centre and every measurement
  point over time
- **Live stream in the browser**: a sharp view drawn in the browser itself,
  temperature under the mouse pointer, live table and line graph of the
  temperature log, photo and CSV download with your own file name patterns
- **Remote control** from the browser: set and move points, trigger the
  shutter, take photos, record video and CSV, change display settings.
  Files are always saved on the phone.
- **Edit mode with live preview**: show or hide clock, colour bar and each
  marker, drag clock and colour bar where you want them, rotate and mirror the
  image, choose the palette, turn the whole display for landscape use, set the
  label outline
- Fixed or automatic colour scale with a minimum span

## Supported hardware

The app recognises the camera on its own: first by its USB ID, otherwise by
the shape of the video stream it offers.

| Camera | USB ID | Protocol | Status |
|---|---|---|---|
| InfiRay / Xinfrared T2S+ V2 ("T2S+_A2") | `04b4:0100` | Xtherm | tested |
| T2S+ V2, other IDs seen in the wild | `1514:0001`, `3474:6002` | Xtherm | should work, untested |
| InfiRay P2 Pro | `0bda:5830` | Tiny1-C | tested |
| Topdon TC001 (same module and USB ID as the P2 Pro) | `0bda:5830` | Tiny1-C | should work, untested |
| Other Xtherm cameras: T2S+ V1, T2L, T3S, T3Pro, HT-301 (256, 384 or 640 px wide) | various | Xtherm | detected by stream size, untested |
| Other Tiny1-C modules (picture and temperatures in one double-height stream) | various | Tiny1-C | detected by stream size, untested |

The test status above comes from upstream. To report a different camera,
open *Settings → Device & calibration → Diagnostics* and export a snapshot.

Any Android phone with USB-C host support and Android 7.0 or newer should do.
Rear-camera features depend on the phone’s Camera2 capabilities.

## Installation

Download the APK from the
[releases page](https://github.com/LK30-G/thermalab-bird/releases) and install
it. Android asks you to allow installing apps from this source.

The Bird package ID is `io.github.lk30g.thermalab_bird`, so it can be installed
alongside the original thermaLab. To build from source, see [Building](#building).

## Using the app

### First start

1. Plug in the camera. Android offers to open thermaLab Bird; tick "always" if you
   like.
2. Allow **camera** access (Android only grants USB access to video devices to
   apps with this permission) and **USB** access to the camera.
3. The app recognises the camera and connects on its own. A T2S+ first runs a
   shutter correction; a loading screen shows until the image is clean.
4. On the very first start the app offers to set up the lens shading
   correction (see below). You can also do it later.

The camera needs one to two minutes to warm up. During that time it drifts
quickly; the app re-calibrates more often, so expect a few shutter clicks.

### Main screen

| Control | Action |
|---|---|
| **PHOTO / VIDEO** | Chooses what the release button does. |
| **Release button** | White: takes a photo (a short flash confirms it). Red dot: starts a video; a red square stops it, the elapsed time shows above. Photos and videos include all markers and go to the gallery album *thermaLab*. |
| **Shutter** shortcut | Closes the shutter and re-calibrates the image. Use it if the picture gets streaky or after big temperature changes. Greyed out for cameras that calibrate on their own (P2 Pro). |
| **Settings** | Scale, shutter, temperature log, live stream and diagnostics. |
| **Gear with pencil** (top right) | Edit mode, see below. |

In the picture:

- **+** centre temperature
- **▲** (red) hottest and **▽** (blue) coldest spot. They follow the scene
  smoothly and ignore changes below 0.2 °C, so they do not jump around on
  evenly warm surfaces.
- **Numbered yellow discs** are your measurement points.

### Edit mode

Tap the gear with the pencil at the top right to preview changes live.

- **Show** toggles the clock, colour bar, crosshair and temperature markers.
- **Image** lets you rotate the thermal image in 90° steps, mirror it and
  choose a palette.
- **Label outline** offers a shadow or a normal or thick outline.

Drag the clock or crosshair to reposition it. In portrait you can also drag
the colour bar. **Done** saves the layout and **Reset layout** restores the
default. To lock the display orientation, use **Settings → Screen orientation**.

### Measurement points

- **Long-press** anywhere in the image to add a point. Keep your finger down to
  place it precisely.
- **Drag** a point to move it.
- **Drag a point onto the bin** that appears at the bottom to delete it.

### Temperature log (CSV)

Enable it in *Settings → Recording & sharing → CSV logging* and choose the interval (0.5 to 10 s).
A second row of buttons appears:

- **CSV** starts, pauses and resumes the recording.
- **Save CSV** closes the file and opens the share sheet, so you can save it to
  your files, cloud storage or send it.

Each file starts with comment lines (`#`) describing the log. Whenever
measurement points are added or moved, a line lists their positions, followed
by a fresh column header:

```
# points: P1=(120,80) P2=(40,150)
time,elapsed_s,hottest_C,coldest_C,centre_C,P1_C,P2_C
2026-11-06 09:40:01,3.0,26.14,23.71,24.95,24.80,25.10
```

Point positions use the unrotated sensor grid. On a 256×192 sensor, x runs
from 0 to 255 and y from 0 to 191.

### Live stream and remote control

*Settings → Recording & sharing → Stream to browsers* starts a web server on the phone.
The address (for example `http://192.168.178.31:8080/`) is shown with copy and
share buttons. Open it in a browser on the same Wi-Fi. If prompted, enter
the **Access PIN** shown on the phone. The shared address omits the PIN.

The browser view offers:

- the live image, drawn sharply at any size, with **Fit / 75 % / 50 %** size and
  **Fullscreen**
- the **temperature under the mouse pointer**
- **Table**: the temperature log beside the image, newest row on top, with an
  optional **line graph** below
- **⤓ Download**: photo and CSV download with a file name pattern (see below)

With *Allow remote control* switched on, the browser can also trigger the
shutter, take photos, record video, start, pause and close CSV logs, change
display settings and work with measurement points (long-press or double-click
to add, drag to move, drag onto the bin to delete). Everything is saved on the
phone.

*Stream frame rate* (5 to 25 fps) limits the network load.

> **Privacy:** By default, anyone on the same Wi-Fi can watch and download CSV
> without a password. Enable a 6-digit PIN in Settings to protect viewing, CSV
> and any enabled remote controls. Streaming stays off after an app restart.

#### File name patterns

In the browser's download panel you can enter a pattern such as
`Measurement_with_fan_`. With *Append date and time* on, the current date and
time are added, for example `Measurement_with_fan_2026-11-06_14-30-05.png`. A
preview line shows the resulting name. The **?** button lists all placeholders:

| Placeholder | Example |
|---|---|
| `{date}` `{time}` `{datetime}` | `2026-11-06`, `14-30-05`, `2026-11-06_14-30-05` |
| `{yyyy}` `{yy}` `{MM}` `{dd}` `{HH}` `{mm}` `{ss}` | date and time parts |
| `{n}`, `{n:3}` | running number, optionally zero-padded (`007`) |
| `{max}` `{min}` `{centre}` | temperatures, e.g. `41.2C` |
| `{p1}` `{p2}` … | temperature of a measurement point |
| `{palette}` | colour palette name |

### Settings

- **Viewing & controls** includes orientation, night mode, focus assist,
  the visible alignment ring, volume keys and shortcuts.
- **Image & temperature** controls the temperature range and minimum span.
  Use the viewer editor for palettes, enhancement and layout.
- **Hardware & sharing** groups *Device & calibration* (shutter, lens
  shading and diagnostics) and *Recording & sharing* (CSV and live stream).
- **General** includes language and app information.

### Lens shading correction

The lens and its housing make the edges of the picture read warmer than the
centre (typically 2–3 °C). To correct this once per camera:

1. Point the camera at a surface that has the same temperature everywhere: a
   plain wall, a closed door, or a sheet of paper a few centimetres in front of
   the lens (blurry is fine).
2. *Settings → Device & calibration → Measure lens shading*, hold still for about three seconds.

The centre readings stay as they are; the rest of the image is evened out to
match. The size of the effect depends a little on how warm the camera is
compared to the scene, so very hot or cold scenes are corrected approximately.

### Accuracy

- Temperatures assume an emissivity of 0.95, which suits most matte, painted
  or organic surfaces. Bare and polished metal reads far too cold.
- In upstream tests, readings matched the vendor app within about 2 °C on a mug of hot water and
  within about 1.5 °C on a room-temperature wall.
- Give the camera a few minutes after plugging in before taking measurements
  that matter.

### Troubleshooting

| Problem | Fix |
|---|---|
| "Plug in the camera" although it is plugged in | Tap *Connect*; check that camera and USB access were allowed. Close the vendor app; only one app can use the camera. |
| Image striped or noisy | Tap **Shutter**. |
| Readings drift after plugging in | Normal during warm-up; the automatic shutter catches up. |
| Camera stream stalled | Tap **Reconnect**. If calibration fails, tap **Retry**. |
| Browser shows "Connection lost" | Phone and computer must be in the same Wi-Fi; keep the app in the foreground. |

## For developers

### How the cameras work

All supported cameras are USB Video Class devices. The app talks to them with
its own copy of libuvc, not through Android's camera API. There are two
protocol families.

#### Xtherm (T2S+ and relatives)

- **Raw frames:** after the command `0x8004` the camera streams 256×196 YUY2
  frames whose bytes are really little-endian 16-bit words: 192 rows of 14-bit
  sensor counts plus 4 rows of metadata (factory calibration constants
  `cal00`…`cal05`, focal-plane and shutter temperature, emissivity, distance,
  humidity, …). Converting the stream to RGB, as every webcam viewer does,
  destroys this data.
- **Commands** go through the standard UVC "Zoom, Absolute" control (camera
  terminal selector `0x0B`), which the firmware uses as a register channel:

  | Value | Meaning |
  |---|---|
  | `0x8000` | close the shutter (sent repeatedly it stays closed) |
  | `0x8004` | raw 16-bit mode |
  | `0x8020` / `0x8021` | range −20…120 °C / 120…450 °C |
  | `0x80FF` | commit radiometric parameters |
  | `(offset + i) << 8 \| byte` | write parameter bytes (emissivity, distance, …) |

- **Temperatures** come from a radiometric model: the metadata feed a
  Planck-style inversion with atmospheric transmission, evaluated into a
  16384-entry table that maps every count to °C.
- **V2 units** stream uncorrected counts. The app closes the shutter, averages a
  reference frame and subtracts it. The closed-shutter level is anchored at the
  count where the model returns the shutter temperature, and that temperature
  is taken from the focal-plane sensor, because the V2 shutter register does
  not track the real shutter.
- **V1 or V2:** the app checks USB IDs and available model or serial
  information (for example, DV-DP09 on `1514:0001` is V1). Otherwise it measures the
  pixel-to-pixel noise of the first frames. Uncorrected V2 frames show strong
  stripes, frames a V1 camera has corrected itself do not.

#### Tiny1-C (P2 Pro, TC001)

- The camera offers a 256×384 YUY2 stream: the upper half is a ready-coloured
  picture, the lower half holds 16-bit temperatures, T(°C) = raw / 64 − 273.15.
- The module runs its own shutter calibration; the app has no command to
  trigger it, so the Shutter button is disabled.
- Commands are vendor control transfers (request `0x45` out, `0x44` in, value
  `0x78`, the command address in wIndex), followed by polling until the module
  reports ready. The app uses them to set emissivity and to switch the gain
  (high gain = normal range, low gain = high-temperature range).

#### Both

- **Lens shading** is a degree-4 polynomial surface fitted to a uniform scene
  and subtracted relative to the image centre.
- Inside the app, temperatures from Tiny1-C cameras are stored as counts on a
  linear scale (0.05 °C steps) so the same pipeline serves both families.

### Project layout

```
lib/
  t2s/        frame decoding, commands, temperature model, shutter and
              lens shading correction (pure Dart, unit tested)
  probe/      camera controller (connection, frame loop, settings, markers)
              and the diagnostics screen
  render/     palettes, geometry (rotation, mirror) and the scene painter
              shared by screen, photo, video and stream
    thermal_enhance.dart    enhancement modes, DDE and Plateau HE
    focus_assist_meter.dart thermal focus score and peak tracking
  app/        main viewer, settings and scene assembly
    rear_probe.dart         rear camera preview, PiP and alignment ring
    quick_actions.dart      configurable shortcut choices
    app_strings.dart        English and Chinese UI strings
    night_ui.dart           night vision theme
  capture/    photo, video, CSV logger, live stream server and remote control
  overlay/    phone camera overlay (hidden, see below)
assets/web/   the browser viewer (one HTML file, no external resources)
android/app/src/main/kotlin/io/github/thezenox/thermalab/
  RearProbe.kt       Camera2 preview, focus metering and exposure
  MainActivity.kt    Volume keys, orientation, storage and video queue
  VideoEncoder.kt    H.264 encoding and MP4 output
android/app/src/test/java/io/github/thezenox/thermalab/
  RearMeteringTest.java   JUnit 4 tests for rear camera metering bounds
packages/flutter_ffi_uvc/  vendored libuvc plugin with raw frame access
test/         Flutter unit and widget tests
```

### Building

Requirements: Flutter 3.50 or newer, Android SDK 36, NDK 27.0.12077973 and
JDK 21 or newer (Android Studio 2026.2 bundles one, which Flutter uses). The
Gradle wrapper fetches Gradle 9.5, the Android Gradle Plugin 9.3 and Kotlin
2.4 on the first build.

```bash
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release --target-platform android-arm64
(cd android && ./gradlew :app:testDebugUnitTest)
```

The first Flutter Android build prepares the ignored Gradle wrapper and
`android/local.properties`. To run Android unit tests without building an APK
on a fresh checkout, follow the SDK and wrapper setup in
[CI](.github/workflows/ci.yml), then run `cd android && ./gradlew :app:testDebugUnitTest`.

The app icon is generated by `tools/make_icon.py` (Python with numpy and
Pillow) and turned into launcher icons with
`dart run flutter_launcher_icons`.

The APK is in `build/app/outputs/flutter-apk/app-release.apk`.

### Release signing

Without a keystore, release builds are signed with the debug key, which is
fine for testing. For releases, create a key once (`keytool` comes with
the JDK) and keep it, together with its passwords, safe and outside the
repository: Android only installs updates signed with the same key.

```bash
keytool -genkeypair -v -keystore ~/keys/thermalab-release.jks -alias thermalab -keyalg RSA -keysize 4096 -validity 10000
```

Then create `android/key.properties` (ignored by git):

```properties
storeFile=C:/Users/you/keys/thermalab-release.jks
storePassword=...
keyAlias=thermalab
keyPassword=...
```

`flutter build apk --release` picks it up automatically.

### Debugging on the phone

The phone's USB port is taken by the camera, so use wireless debugging
(Android 11+): enable *Developer options → Wireless debugging*, then

```bash
adb pair PHONE_IP:PAIRING_PORT
```

```bash
adb connect PHONE_IP:PORT
```

The app logs to logcat with the prefixes `[probe]`, `[capture]` and
`[overlay]`; every 75 frames it prints a line with frame rate, sensor and
shutter temperatures and the centre reading. *Diagnostics → Export* shares a
raw frame, the shutter reference and a JSON report with all metadata.

### Web viewer protocol

The phone serves `assets/web/index.html` and a WebSocket at `/ws`.

- **Phone → browser:** one binary message per frame:
  `[uint32 LE header length][header JSON][pad to even][int16 LE grid]`. The
  grid holds temperatures in 0.1 °C in sensor orientation, row-delta coded so
  that WebSocket compression shrinks it well. The header carries scale,
  markers, timestamp, settings, recording and CSV state, and the palette as a
  colour table whenever it changes.
- **Browser → phone:** JSON commands, `{"c": "ack"}` after each frame (flow
  control, at most two frames in flight) and remote-control commands such as
  `shutter`, `photo`, `record`, `csv`, `csvNew`, `add`, `move`, `remove` and
  `set` (key/value display settings).
- **Access:** `/status` reports `pinRequired` and `authorized`. The viewer
  sends the PIN in the WebSocket query and the `X-ThermaLab-Pin` header for CSV.
  The server uses HTTP and WebSocket without TLS. Use a trusted network.
- **HTTP:** `/csv` returns the current or last CSV log, `/csvdata?from=N` the
  log rows from index N as JSON for the live table.

### Camera overlay (hidden)

An overlay of the phone's own camera (edges or blend, with automatic
alignment) is implemented in `lib/overlay/` but switched off in
`lib/overlay/overlay_feature.dart`: it costs too much performance, and one
calibration only fits one distance, because the two cameras are about 10 cm
apart and there is no depth information.

Birding uses a separate picture-in-picture preview in `lib/app/rear_probe.dart`
and `RearProbe.kt`. It works with the overlay disabled.

## Credits

- Thanks to [thezenox/thermaLab](https://github.com/thezenox/thermaLab)
  (GPL-3.0) for the original app and the foundation of this fork.
- Frame layout, commands and the radiometric model are ported from
  [IR-Py-Thermal](https://github.com/diminDDL/IR-Py-Thermal) (GPL-3.0).
- The Tiny1-C stream layout and vendor commands follow
  [P2Pro-Viewer](https://github.com/LeoDJ/P2Pro-Viewer) and
  [PyThermalCamera](https://github.com/leswright1977/PyThermalCamera).
- V2 findings from [t2s-thermal-macos](https://github.com/dzaczek/t2s-thermal-macos)
  and [Dmytro Engineering](https://dmytroengineering.com/content/projects/t2s-plus-thermal-camera-hacking).
- USB access through a modified copy of
  [flutter_ffi_uvc](https://github.com/cornpip/flutter_ffi_uvc) (BSD-3-Clause),
  see `packages/flutter_ffi_uvc/FORK.md`.

## Licence

GNU General Public License v3.0, see [LICENSE](LICENSE). The vendored
flutter_ffi_uvc plugin keeps its BSD-3-Clause licence.

InfiRay, Xinfrared and Xtherm are trademarks of their respective owners. This
project is not affiliated with them.
