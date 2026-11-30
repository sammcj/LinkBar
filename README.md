<p align="center"><img src="App/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" alt="LinkBar icon"></p>

# LinkBar

A macOS menu bar app and `linkctl` CLI for the Insta360 Link 2C Pro webcam. It controls framing, modes, image, audio and presets directly over USB, so the official Link Controller app doesn't need to be running.

<p align="center"><img src="docs/images/screenshot.png" width="600" alt="LinkBar popover in light and dark mode"></p>

## Features

- **Framing**: zoom 1x to 4x, pan and tilt within the frame, recentre.
- **Modes**: normal, auto framing, whiteboard and DeskView.
- **Sticky settings**: the camera resets to normal mode on every new stream. LinkBar puts the chosen mode and framing back each time a stream starts.
- **Presets**: save and apply groups of settings. The app and `linkctl` share them.
- **Image and audio**: exposure, white balance, HDR, anti-flicker, filters, mic volume and mute.
- **Live preview** in the popover or its own resizable window, captured only while one is open, plus launch at login.

## Requirements

- macOS 27 on Apple silicon
- Xcode 27 command line tools, [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Install

Build from source. This installs `LinkBar.app` to `/Applications` and links `linkctl` into `~/.local/bin`:

```bash
make install
```

`APP_INSTALL_DIR` and `CLI_INSTALL_DIR` override either location.

## linkctl

```bash
linkctl status --json             # camera info and every setting
linkctl zoom 1.5
linkctl mode auto-framing
linkctl centre
linkctl format 1080p60            # video format for the next app that starts the video
linkctl set image.hdr on
linkctl controls                  # every control ID and the values it accepts
linkctl preset save desk
linkctl preset apply desk
```

Mode, zoom and framing apply only while an app is using the camera's video. `linkctl controls` marks them.

Settings and presets live in `~/Library/Application Support/LinkBar/settings.json`. It is JSON5, so hand edits with comments and trailing commas load.

## Development

```bash
make test       # unit tests, no camera needed
make lint
make run        # build and launch the app
make snapshot   # render the popover and settings window to build/snapshots
make icon       # regenerate the app icon from Design/AppIcon.svg
```

`make help` lists every target. The Xcode GUI is never needed.

- [docs/spec.md](docs/spec.md): design, architecture and status
- [docs/protocol-reference.md](docs/protocol-reference.md): the camera's USB control protocol
- [RELEASING.md](RELEASING.md): signing, notarisation and the private update feed

## Cameras

Tested on the Insta360 Link 2C Pro (USB `2e1a:4c05`, firmware v0.3.5.8). Camera support sits behind a driver interface, and `linkctl` falls back to standard UVC controls on other cameras.
