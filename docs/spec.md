# LinkBar - plan and spec

Status: phases 0 to 7 are built and pass lint, the unit tests and both builds. The transport, modes, zoom, framing and every registry control have been run against the camera (firmware v0.3.5.8). Sticky re-apply across a stream restart, the popover checks and the picture controls have been confirmed by eye. Still open: audio mode and noise reduction (still experimental), mic latency, the sandbox test and the first run of `make release`.

LinkBar is a native macOS menu bar app, with a `linkctl` CLI, that controls an Insta360 Link 2C Pro: framing, modes, audio, image settings and presets. It replaces the Objective-C `linkcam` app and avoids running the official controller.

## 1. Findings from exploration

Test hardware: Insta360 Link 2C Pro, USB `2e1a:4c05`, firmware v0.3.5.8. Fixed lens, no gimbal. Host: macOS 27.2, Xcode 27.2, Swift 6.4.2.

- `../linkcam` (Objective-C): hardware-confirmed protocol for zoom, crop pan/tilt, video modes, auto framing and the streaming-only rule.
- `../probe/uvcprobe.c`: a working transport using plain control requests on the USB default pipe, without opening the device.
- `../probe/probe-out.txt`: every extension unit selector on the 2C Pro with its length, access and current value.
- Official Link Controller 2.2.5 binary: unstripped C++ symbols. Disassembly gave the unit and selector for about 55 controls.
- Official app translations: the feature list and the audio mode names.

Details are in [protocol-reference.md](protocol-reference.md).

What linkcam does today: zoom, pan/tilt (digital crop on the 2C Pro), recentre, auto framing, whiteboard and DeskView modes, a menu bar popover with live preview, and a CLI with JSON status.

What linkcam gets wrong or lacks:

- No presets, audio controls or image controls.
- State is three booleans plus `usleep` calls behind an `NSLock`. Timing rules are scattered through one 1,089 line file.
- Two control paths (CoreMediaIO and vendored `uvc-util`) that disagree. CoreMediaIO caches zoom and drops writes that match its cache.
- 4,000 lines of vendored manual-retain-release Objective-C.
- Each new stream starts in normal mode, so auto framing is lost whenever the camera restarts.

New protocol facts found during this exploration (selector known, value encoding still to verify on hardware):

- Audio mode: unit 10, selector `0x14`, 1 byte. Four modes on Pro models: Standard, Wide, Focus, Original.
- Beamforming pattern: unit 10, selector `0x1f`, 1 byte. Omnidirectional, cardioid, supercardioid.
- AI noise reduction: unit 9, selector `0x07`, 1 byte.
- Also located: privacy mode, exposure compensation, ISO, auto exposure, exposure curve, image filter, composition style, tracking speed, composition bias, on-camera preset slots, image templates.
- Brightness, contrast, saturation, sharpness and white balance are standard UVC controls and answer direct requests. The standard exposure controls stall, so exposure goes through the vendor selectors.

## 2. Goals and non-goals

Goals:

- Fast menu bar control of every setting the camera stores or applies itself.
- Presets that save and restore framing, mode and image together or separately. They never hold audio.
- A CLI with the same capabilities, for scripts and Stream Deck style tools.
- Camera support is a driver behind a brand-neutral interface. A new Insta360 model is a new profile. A new brand is a new driver target.
- Every build, lint, test and release step runs from the Makefile. The Xcode GUI is never needed.
- Tests run in seconds with no camera attached.
- Nothing in the design blocks a sandboxed App Store build later.

Non-goals:

- Host-side video effects (virtual camera, background blur, bokeh or replacement, green screen, beauty, 3D LUTs, overlays, smart whiteboard). The official app does these in a system extension on the Mac, and the camera has no command for any of them.
- Firmware update, AI recording and transcription, factory and calibration commands.
- Windows, Linux, Intel Macs.

## 3. Features

In scope:

- **Framing**: zoom 1x to 4x, crop pan/tilt, nudge, recentre.
- **Modes**: normal, auto framing, whiteboard, DeskView, where the 2C Pro supports them.
- **Presets**: save, rename, reorder, apply, delete. Each preset picks which controls it covers.
- **Sticky settings**: the app re-applies the chosen mode and framing each time a stream starts. This fixes the camera resetting to normal mode on every new stream.
- **Audio**: audio mode, noise reduction, beamforming, input volume, mute.
- **Image**: brightness, contrast, saturation, sharpness, white balance, exposure compensation, ISO, shutter, auto exposure, HDR, anti-flicker.
- **Device panel**: model, firmware, serial and USB link speed. The Link 2C Pro is a USB 2.0 device (`bcdUSB` 0x0200), so 480 Mb/s is its full speed on any port and no warning is shown.
- **Launch at login**: a toggle in settings.
- **App**: menu bar popover with live preview, settings window.
- **CLI**: `linkctl` with every control, presets and `--json` output.
- **Diagnostics in `linkctl`**: descriptor dump, selector scan, scan diff, raw get. This is the method used to reverse-engineer each control, and phases 4 and 5 depend on it.

Launch at login uses `SMAppService.mainApp`, which registers the app itself as a login item. No launch daemon or agent is involved. A daemon runs as root at boot and suits neither a menu bar app nor the sandbox.

Backlog (not planned):

- Global hotkeys for presets, mute, recentre and zoom steps.
- Rules that pick a preset by the app using the camera.
- Shortcuts actions and Control Centre controls through App Intents.
- Privacy mode toggle, auto framing tuning, flip and mirror, gesture control on/off.
- Preset import and export, syncing presets to the camera's own ten slots.
- Gimbal models (Link 2, Link 2 Pro). The protocol is known from linkcam but cannot be tested here.

## 4. Architecture

```mermaid
flowchart TD
    App["LinkBar<br>SwiftUI menu bar app"]:::components
    CLI["linkctl<br>CLI"]:::components
    Store[("Presets and settings<br>JSON file")]:::storage
    Reconciler["Reconciler<br>desired vs live settings"]:::process
    Monitors["Monitors<br>hotplug, stream running, audio device"]:::process
    DriverAPI["CameraDriver protocol<br>control descriptors, read, write"]:::data
    Insta["Insta360Driver<br>profiles, vendor controls, payload codecs"]:::process
    Generic["GenericUVCDriver<br>standard UVC controls"]:::process
    Transport["USB transport<br>IOKit control requests"]:::api
    Device["Camera"]:::inputOutput

    App --> Reconciler
    CLI --> Reconciler
    App --> Store
    CLI --> Store
    Monitors --> Reconciler
    Reconciler --> DriverAPI
    DriverAPI --> Insta
    DriverAPI --> Generic
    Insta --> Generic
    Insta --> Transport
    Generic --> Transport
    Transport --> Device

    classDef inputOutput fill:#F5F5F5,stroke:#9E9E9E,color:#616161
    classDef components fill:#F3E5F5,stroke:#BA68C8,color:#8E24AA
    classDef process fill:#E0F2F1,stroke:#4DB6AC,color:#00897B
    classDef data fill:#E3F2FD,stroke:#64B5F6,color:#1976D2
    classDef storage fill:#F1F8E9,stroke:#9CCC65,color:#689F38
    classDef api fill:#FFF9C4,stroke:#FDD835,color:#F9A825
```

### 4.1 Layout

```
link-controller/
  Makefile                   the only entry point
  Package.swift
  project.yml                XcodeGen spec for the app target
  Sources/CameraKit/             brand-neutral core
  Sources/Insta360Driver/        Insta360 profiles, vendor controls, codecs
  Sources/CameraDrivers/         the one list of drivers the app and CLI ship with
  Sources/CameraKitTestSupport/  fake transport and the probe fixture
  Sources/linkctl/               CLI
  Sources/LinkBarUpdater/        Sparkle updates from the gated feed, linked by the app only
  Tests/                         Swift Testing
  App/                           SwiftUI views and entitlements
  Snapshot/                      renders the app's windows to PNG files for design checks
  scripts/                       sign, notarise, DMG, appcast and publish, called by the Makefile
  updates-worker/                Cloudflare Worker that serves updates to key holders
  RELEASING.md                   release steps, tester keys and recovery
  docs/
```

- `CameraKit` knows nothing about Insta360. It holds the driver protocol, control model, USB transport, UVC descriptor parsing, the generic UVC driver, reconciler, preset store, monitors and CoreAudio helpers.
- `Insta360Driver` depends on `CameraKit` and holds everything in [protocol-reference.md](protocol-reference.md).
- The app and CLI depend on `CameraKit` and take their drivers from `CameraDrivers`.

Makefile targets: `lint`, `format`, `test`, `build`, `run`, `snapshot`, `app`, `install`, `setup-signing`, `setup-release-keychain`, `setup-update-key`, `deploy-worker`, `release`, `publish`, `clean`. `make snapshot` builds the views into a command-line tool and writes light and dark pictures of the popover and settings to `build/snapshots`. It reads the camera and never writes to it. `make app` runs `xcodegen` then `xcodebuild`, copies `linkctl` into `LinkBar.app/Contents/Helpers` and signs both. `make install` links that copy onto the PATH. The generated `.xcodeproj` is git-ignored and `project.yml` is the source of truth. The version is written once, in `Sources/CameraKit/Version.swift`.

### 4.2 Control model

Settings are a dictionary keyed by control ID. This one shape serves the live snapshot, the desired state and presets. A missing key means "leave it alone". A new control or a new brand adds keys without changing any type or the preset file format.

```swift
struct ControlID: Hashable, Codable, Sendable { let rawValue: String }  // "zoom", "audio.mode", "insta360.compositionStyle"

enum ControlValue: Codable, Sendable, Equatable {
    case bool(Bool)
    case number(Double)
    case choice(String)
    case point(x: Double, y: Double)
}

typealias CameraSettings = [ControlID: ControlValue]

struct ControlDescriptor: Sendable, Identifiable {
    let id: ControlID
    let title: String
    let group: ControlGroup          // framing, mode, image, audio, device
    let kind: ControlKind            // toggle, range(min, max, step), choice([options]), point
    let stage: ApplyStage            // mode, zoom, framing, image, audio
    let needsStream: Bool
}

struct Preset: Codable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var settings: CameraSettings
}
```

- Well-known IDs (`zoom`, `framing.centre`, `mode`, `image.brightness`, `audio.mode`) are defined in `CameraKit`, so the UI and CLI give them purpose-built controls on any camera that offers them.
- Vendor-only controls use a namespaced ID. The UI renders them from the descriptor as a generic toggle, slider or picker.
- Units are normalised at the driver boundary. Zoom is a multiplier and framing is a centre point from -1 to 1 per axis, so a preset means the same thing on a crop camera and a gimbal camera.

### 4.3 Driver interface

```swift
protocol CameraDriver: Actor {
    var info: DeviceInfo { get }                    // model, firmware, serial, link speed
    var controls: [ControlDescriptor] { get }
    func read(_ ids: Set<ControlID>) async throws -> CameraSettings
    /// Writes one control, waits for the camera to settle, and returns the value read back.
    func write(_ id: ControlID, _ value: ControlValue) async throws -> ControlValue
}

protocol CameraDriverFactory: Sendable {
    func makeDriver(for device: USBDeviceInfo, transport: any ControlTransport) async throws -> (any CameraDriver)?
}
```

- Factories are tried in order and the first to return a driver wins. `GenericUVCDriver` is last and accepts any UVC camera, exposing the standard controls its descriptor advertises.
- `Insta360Driver` reuses the generic driver for standard controls and adds vendor controls on top. Having two drivers from the start keeps the interface honest.
- Inside `Insta360Driver`, a `DeviceProfile` describes each model: fixed lens or gimbal, mode payload length, supported modes, audio mode set, travel limits. Simple one or two byte controls are declared as data in a registry. Compound operations (the 61-byte mode payload, the crop write and its readback wait) are hand-written.
- Timing rules live inside the driver. Callers never sleep.
- A brand that needs a different transport (HID, for example) brings its own. `ControlTransport` covers UVC control requests only.

### 4.4 Transport

- IOKit `IOUSBDeviceInterface.DeviceRequestTO` on the default pipe. No device open and no interface claim, so the system UVC driver keeps streaming. `uvcprobe.c` proves this works on macOS 27.2.
- One Swift file wraps the IOKit plug-in pointers. Everything above it sees `protocol ControlTransport { get, set, length, info }`.
- Standard and vendor controls both use this path. CoreMediaIO stays only for detecting whether the camera is streaming. The vendored `uvc-util` code is dropped.
- Extension units are found by GUID from the descriptor, so unit IDs are never hard-coded.
- Tests use a fake transport seeded from `probe-out.txt`.

### 4.5 Concurrency

- Each driver is an actor on its own serial dispatch queue executor. USB requests block for up to a second, and this keeps them off the shared pool.
- The app target defaults to `MainActor` isolation. One `@Observable` model holds the live snapshot and forwards user intents.
- Monitors publish `AsyncStream` events: device attached or removed, stream started or stopped, audio device changed.

### 4.6 Reconciler and sticky settings

The reconciler holds a desired `CameraSettings` per camera and makes the camera match it. It runs on device attach, stream start, preset apply and user edits.

It writes controls sorted by `stage`, because a mode change resets zoom and crop:

1. Mode.
2. Zoom.
3. Framing.
4. Image.
5. Audio (no dependency on video, can run any time).

At stream start the reconciler skips any control that already holds the wanted value. If the mode has to change, zoom and framing are written again after it. While auto framing is on, the Insta360 driver ignores zoom and framing writes and reports the live values, because the camera is moving them.

A choice option can carry defaults (`ControlOption.defaults`). Picking the option by hand, in the popover or with `linkctl mode`, also sets them. Auto framing carries head composition. Presets and sticky settings apply their own saved values and skip the defaults.

The app sends user edits and the stream-start pass through one queue, so they never overlap. What the camera reports after a write is what gets remembered, so a value the camera clamped is not asked for again.

Controls marked `needsStream` wait in the desired state until a stream starts. The UI shows them as "applies when the camera is in use". Sticky settings are this same mechanism with the desired state persisted. A settings toggle chooses which groups are sticky.

### 4.7 Presets and storage

- One JSON file, `settings.json`, keyed by camera serial. The Link 2C Pro has no USB serial string, so its driver reads the vendor serial. A camera with neither is keyed by USB vendor and product ID. Written atomically. Read with `JSONDecoder.allowsJSON5`, so hand edits with comments and trailing commas load. Comments are lost on the next save.
- The app and CLI share the file. The app watches it for changes.
- The file location is resolved in one function. Today that is `~/Library/Application Support/LinkBar`. A sandboxed build would move it to an App Group container.

### 4.8 Write safety

- A driver writes only to addresses listed in its registry.
- `linkctl raw set` exists for reverse engineering. It needs `--unsafe` and still refuses the never-write list: USB mode switch, storage mode, factory reset, serial and licence writes, firmware and script selectors.
- A test asserts no registry entry points at a never-write address.

### 4.9 App Store readiness

The first builds are not sandboxed. These rules keep a sandboxed build possible:

- No shelling out and no private API.
- USB access goes through one transport type. Phase 0 tests it in a sandboxed build with the `com.apple.security.device.usb` entitlement. The result decides whether the App Store is open at all.
- Storage paths resolve in one place (4.7).
- Updates through Sparkle would be a build-time option, off for an App Store build.
- `linkctl` ships inside the bundle. An App Store app cannot link it onto the PATH by itself, so that build would document the symlink step.

## 5. Tech stack

| Concern | Choice |
| --- | --- |
| Language | Swift 6.4, Swift 6 language mode |
| Minimum OS | macOS 27, arm64 |
| UI | SwiftUI, `MenuBarExtra`, `@Observable` |
| Preview | `AVCaptureVideoPreviewLayer` |
| Tests | Swift Testing |
| Lint and format | `swift format` |
| Logging | `os.Logger` |
| CLI parsing | swift-argument-parser 1.8.2 |
| Project generation | XcodeGen 2.48.0 |
| Login item | `SMAppService` |

- Strict concurrency checking is on for every target.
- The preview runs only while the popover or the detached preview window is on screen. The popover is hidden, not destroyed, so capture follows `AppModel.isPopoverOpen` and `AppModel.isPreviewDetached`. Both previews share one capture session.
- The preview starts with the camera locked for configuration, so the session keeps the video format already in use. Left to choose its own, it changed the format and froze the picture in a running call for 2 to 3 seconds.
- swift-argument-parser is the only package dependency. XcodeGen is a build tool, already installed through Homebrew.
- The app target needs `xcodebuild` for the asset catalogue, entitlements and archive steps. All logic lives in the Swift package and also builds with `swift build`.
- Signing uses the hardened runtime. The app has the camera entitlement for the preview. `linkctl` has the audio-input entitlement for `diag mic-latency`.
- Local builds sign with `APPLE_SIGNING_IDENTITY`, then the Keychain's development identity, then ad-hoc. macOS asks for the camera again after every ad-hoc rebuild.
- Swift 6.4 adds async `defer` and task cancellation shields, which suit the apply and rollback paths. Confirm both against the release notes when first used.

## 6. Interfaces

Popover, 340 pt wide, top to bottom: header (camera name, live or idle badge, pin, menu), 16:9 preview, preset chips, mode tiles, framing card (zoom slider, zoom shortcuts, round direction pad with recentre), mic card (mute, volume, audio mode), then links to the image, audio and auto framing sections. A section, and the new preset form, replaces everything under the preview as a page with a back button at the top and another under its rows. The image page has a reset button beside the bottom back button. The preview's expand button opens it in its own floating, resizable 16:9 window that remembers its frame. While that window is open the popover shows no preview and stays pinned. Zoom shortcuts are 1x, 1.5x, 1.7x, 2x, 3x and 4x. Settings window: general (launch at login, preview, accent colour, sticky groups, experimental controls), presets, device panel.

Shell: AppKit owns the menu bar icon (`NSStatusItem`), the popover (a borderless non-activating `NSPanel`) and the settings window, and hosts the SwiftUI views in them. `MenuBarExtra` cannot keep its window open, which the pin needs. The popover closes on a click elsewhere unless pinned. A pinned popover floats above other windows and can be dragged by its header. The pin is not saved.

Look: `App/Theme.swift` holds the spacing, fills and button styles every view uses. One accent colour tints selected tiles, chips, sliders and icons. It follows the macOS accent by default and Settings offers six fixed colours, stored as `preferences.accent`.

CLI:

```
linkctl status [--json]
linkctl list                                  # cameras and the driver each one matched
linkctl controls                              # every control and the values it accepts
linkctl get <control> | set <control> <value> # any control by ID
linkctl set <control> <value> --experimental  # controls not yet confirmed on hardware
linkctl zoom 1.5 | pan -10 | tilt 5 | centre  # pan and tilt are percent of the frame
linkctl mode normal|auto-framing|whiteboard|deskview
linkctl format [1080p60 | 1920x1080@60]        # show or set the video format
linkctl preset list | save <name> [--include groups] | apply <name> | delete <name>
linkctl diag probe | scan [--out file] | diff <a> <b> [--idle c]
linkctl diag raw get <unit> <sel> | raw set <unit> <sel> <hex...> --unsafe
linkctl diag mic-latency [--runs n]
```

## 7. Phases

Each phase ends with `make lint test` passing and the listed check done on the real camera.

Build state: the code for every phase exists and passes `make lint test build`.

Checked on the camera so far (details in the protocol reference):

- Phase 0: the Swift scan matches the probe (96 selectors, same lengths). Brightness and zoom set by direct request while Photo Booth streams. Sandbox test not done.
- Phase 1: modes, zoom and framing work while streaming. Idle, all three are deferred until a stream starts.
- Phase 4: all four audio modes and noise reduction write and read back. Not yet compared with the official app. Beamforming does not apply to the 2C Pro.
- Phase 5: exposure, ISO, shutter, HDR, mirror, flip, filter and anti-flicker write and read back. "Mute in privacy mode" is refused by this camera, so LinkBar does not offer it.
- Phases 2, 3, 6: not yet checked on the camera.
- Phase 6: `linkctl diag mic-latency` takes the measurements. Step 4 is answered: the official binary has no standby or keep-alive control.
- Phase 7: `make release` follows the release pattern of the owner's other apps and has not been run. Tested without credentials: the DMG step with an ad-hoc signature, the feed stamped into a build, the Worker's tests and config, and the upload as a dry run. The update Worker is deployed. Not yet run: notarisation, appcast signing and its verification, and a real update.

**Phase 0 - scaffold and transport**

- Scope: package, Makefile, lint and test setup, Swift USB transport, `linkctl diag probe`.
- Exit: probe output matches `probe-out.txt`. Brightness and zoom can be set by direct request while another app streams. Hotplug events arrive. The transport is tested inside a sandboxed binary and the result is recorded.

**Phase 1 - core, Insta360 driver and CLI**

- Scope: control model, driver protocol, `Insta360Driver` for the 2C Pro (zoom, crop, modes, auto framing), `linkctl` including `diag scan` and `diag diff`.
- Exit: `linkctl` matches linkcam behaviour on the 2C Pro, including the not-streaming case.

**Phase 2 - LinkBar app**

- Scope: XcodeGen project, menu bar popover, preview, framing and mode controls, stream monitor, reconciler, sticky settings, launch at login.
- Exit: `make app` builds without opening Xcode. A mode chosen while idle applies when a stream starts and again on the next stream. The app starts at login.

**Phase 3 - presets**

- Scope: store, apply order, per-preset control selection, CLI commands.
- Exit: a preset saved in the app applies from the CLI, and the reverse.

**Phase 4 - audio**

- Scope: verify audio mode, beamforming and noise reduction values with `diag diff` against the official app. CoreAudio volume and mute.
- Exit: each mode set by `linkctl` shows as selected in the official app.

**Phase 5 - image, generic driver and device panel**

- Scope: standard image controls in `GenericUVCDriver`, vendor exposure controls, HDR, anti-flicker. Device panel. Image controls added to presets.
- Exit: values persist across a stream restart or are re-applied by the reconciler. A second, non-Insta360 UVC camera shows its standard controls, if one is available to test.

**Phase 6 - mic wake investigation**

- Scope: measure, then decide. Plan below.
- Exit: a written result with numbers and a recommendation.

**Phase 7 - signed release**

- Scope: `make release` signs and notarises with Developer ID, following the release pattern of the owner's other apps. Assess the App Store route using the phase 0 sandbox result.
- Credentials: `make setup-release-keychain` stores the signing identities, the App Store Connect issuer and key ID, and the `.p8` key in the login keychain under `linkbar-release`. `COPY_FROM=<service>` offers the values another app already stored. `make setup-signing` shows what each build will use.
- Steps: preflight (credentials, clean tree, tag `v<version>` not taken), lint, test, build, sign inside-out, notarise and staple the app, build and sign the DMG, notarise and staple it, Gatekeeper and staple checks, move the DMG to `dist/`, write and verify the signed appcast, tag, publish. `NO_TAG=1` skips the tree check and the tag. `NO_PUBLISH=1` skips the upload.
- Updates: a release build carries a Sparkle feed at `linkbar.updates.smcleod.net`, served by a Cloudflare Worker to requests with a registered access key. The key is pasted into Settings and kept in the Keychain. Local builds have no feed and no update controls. A scheduled check never opens a window. It puts a dot on the popover's menu button and an install item in the menu. `RELEASING.md` has the setup, release and recovery steps.
- Exit: a notarised build passes Gatekeeper on a clean user account.

Phase 6 plan:

1. Measure the time from audio device start to the first non-silent buffer, with video idle and with video streaming.
2. Read device status (unit 9, selector `0x0b`) before and after to see whether the camera reports a sleep state.
3. Test whether a minimal CoreAudio input held open keeps the mic ready. Cost: the orange mic indicator stays on.
4. Check the device parameter selectors for a standby setting.

## 8. Risks

- **The system UVC driver may overwrite directly-set standard controls when a stream starts.** Checked in phase 0. Fallback: write those controls through CoreMediaIO, or re-apply them in the reconciler.
- **The USB transport may not work inside the sandbox.** Checked in phase 0. If it fails, the App Store route is closed and Developer ID distribution remains.
- **Value encodings for decoded selectors are guesses until tested.** A registry control is experimental until its effect has been seen, and `VendorControl.confirmed` lists the ones that have. The app hides an experimental control and `linkctl` refuses to write it without `--experimental`. Audio mode and AI noise reduction are still experimental.
- **Some decoded selectors report a different length on the 2C Pro.** Send the length the camera reports and zero-pad, as linkcam does for video mode.
- **Firmware updates can move selectors.** Registry entries carry the firmware version they were verified on. Probe output is kept as a fixture per version.
- **Audio modes are unavailable at 4K30 portrait.** Read back after every write and surface the mismatch.
- **The mic wake delay may be inside the camera firmware.** Phase 6 may conclude that holding the audio stream open is the only option.
- **The driver interface is designed against one brand.** The generic UVC driver is the second implementation. Expect interface changes when a third arrives.

## 9. Decisions

Recorded from review:

1. Names: LinkBar for the app, `linkctl` for the CLI.
2. Minimum macOS 27.
3. 2C Pro is the verified model. Code is structured as drivers behind a brand-neutral interface so other cameras and brands can be added.
4. The Makefile is the entry point for everything. `xcodebuild` is used from the command line. The Xcode GUI is never required.
5. Personal local builds first. Developer ID signing and notarisation follow in phase 7, reusing the owner's existing release pattern. The App Store stays an option if the sandbox does not limit function.
6. Extras in scope: sticky settings, device panel, `linkctl` diagnostics, launch at login.
7. Signing and notarisation reuse the release pattern of the owner's other apps.
8. Bundle identifier `net.smcleod.linkbar`. Override it with `BUNDLE_ID` in the Makefile. The team comes from the signing certificate.

Still open:

- The first `make release`, which is also the first real run of appcast signing. The update Worker is deployed and answers 401 without a key.
