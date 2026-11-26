# Protocol reference

Working notes for the Insta360 Link 2C Pro (USB `2e1a:4c05`, firmware v0.3.5.8). Serial numbers and identity payloads are left out on purpose.

## Sources and confidence

- **Confirmed**: written and read back on real hardware by linkcam, or behaviour observed with LinkBar on firmware v0.3.5.8. Exposure, ISO, shutter, filter, HDR, mirror and flip were checked by eye in the preview.
- **Written**: decoded, then written and read back by LinkBar on firmware v0.3.5.8. The visible or audible effect has not been checked, so the app still marks the control experimental.
- **Decoded**: unit and selector taken from disassembly of the official Link Controller 2.2.5 (`MacUVCCameraExtendController`). The value encodings under "Decoded value encodings" come from the same disassembly.
- **Length differs**: decoded, and the length the official app sends differs from the length this camera reports. Treat the selector as doubtful until tested.
- **Never write**: changes USB mode, storage mode or factory state.

The decoded entries come from a script that reads the selector argument before each `SendCommand` or `GetCommand` call. `SendCommand`, `SendCommand2` and `SendCommand3` target the first, second and third extension unit.

## Device layout

- Composite device: video control (interface 0), video streaming (1), audio control (2), audio streaming (3).
- Camera terminal ID 1, processing unit ID 5.
- Extension units, addressed by GUID in code:

| Role | ID | GUID |
| --- | --- | --- |
| Primary | 9 | `FAF1672D-B71B-4793-8C91-7B1C9B7F95F8` |
| Secondary | 10 | `E307E649-4618-A3FF-82FC-2D8B5F216773` |
| Tertiary | 11 | `A8BD5DF2-1A98-474E-8DD0-D92672D194FA` |

Transport: USB control request on the default pipe. `bmRequestType` `0xA1` for GET and `0x21` for SET, `wValue = selector << 8`, `wIndex = unit << 8 | interface`. Requests: `SET_CUR 0x01`, `GET_CUR 0x81`, `GET_MIN 0x82`, `GET_MAX 0x83`, `GET_LEN 0x85`, `GET_INFO 0x86`.

## Confirmed behaviour (from linkcam)

Video mode, primary unit, selector `0x02`:

- 61 bytes on the 2C Pro, 56 on gimbal models. Send the length from `GET_LEN`, zero-padded.
- Byte 0 is the mode: 0 normal, 1 subject tracking (gimbal), 4 whiteboard, 5 overhead, 6 DeskView, 7 auto framing, `0xff` change pending.
- Offset `0x26`: crop centre x then y as `uint16`. `0xffff` leaves an axis unchanged.
- Offsets `0x2a` and `0x2e`: `int32` 3610. Offset `0x32`: `int32` -29491200, omitted for whiteboard.
- A zero-filled payload can reset position, so always send the defaults above.
- The camera changes mode only while a stream is running. When idle it accepts the write, reports `0xff` and starts the next stream in normal mode.
- A streaming camera settles within about two seconds.
- Auto framing is mode 7 alone. The feature mask is not involved on the 2C Pro.

Crop pan/tilt, secondary unit, selector `0x13`, 8 bytes:

- `uint16` zoom, `uint16` x, `uint16` y, then `0x14 0x14`.
- `0x7fff` is centre. x grows right, y grows down.
- linkcam maps one degree to 1% of the frame. Travel is zero at 1x, +/-24 at 2x, +/-36.5 at 4x.
- The camera stops 1% short of each edge and ignores 0 and `0xffff`. Clamp before writing.
- The new centre appears in the mode payload up to 0.6 s after the write.

Zoom: standard camera terminal control `0x0B`, 100 to 400 for 1x to 4x. CoreMediaIO caches this value and skips writes equal to its cache.

Measured with LinkBar on firmware v0.3.5.8:

- The camera is a USB 2.0 device (`bcdUSB` 0x0200). 480 Mb/s is its full speed on any port.
- Control requests on the default pipe work without opening the device, while another app streams.
- Idle, a zoom write reads back and then reverts to 1x within about 2 s. The crop write is ignored. Both hold while a stream is open, so LinkBar defers them like the mode.
- The camera keeps the zoom of its last stream and starts the next one with it. Idle, the zoom control reads 1x while secondary `0x1e` holds the kept zoom in hundredths (`aa 00` for 1.7x). An idle zoom write does not change it. LinkBar reports the kept zoom while device status says idle.
- The crop centre is kept the same way and the next stream starts with it. Idle, the mode payload still reports it.
- A mode change takes 0.6 to 2 s to show in the mode payload.
- Normal resets zoom to 1x. DeskView sets it to 1.2x. Whiteboard keeps the zoom and centres the crop. Auto framing leaves the zoom control value alone and moves the crop itself.
- A vendor write that arrives within about 1 s of another one can be dropped with no error. Writes 1.5 s apart all applied. LinkBar reads back after each write and sends it once more after 900 ms if the value did not change.
- Brightness and the other processing unit controls hold while idle.

Gimbal models only (not used on the 2C Pro): position at primary `0x1a` (two `int32`, 1/3600 degree), tracking bit 8 of the feature mask at primary `0x1b`, tracking target at primary `0x15` (four floats), candidates at secondary `0x18`. Measured travel: pan +/-145 degrees, tilt -90 to +100.

## Standard controls on the 2C Pro (read by the probe)

| Control | Unit | Selector | Range | Value at probe |
| --- | --- | --- | --- | --- |
| Brightness | PU | `0x02` | 0 to 100 | 50 |
| Contrast | PU | `0x03` | 0 to 100 | 50 |
| Saturation | PU | `0x07` | 0 to 100 | 50 |
| Sharpness | PU | `0x08` | 0 to 100 | 50 |
| White balance temperature | PU | `0x0A` | 2000 to 10000 K | 4074 |
| White balance auto | PU | `0x0B` | 0 or 1 | 1 |
| Focus absolute | CT | `0x06` | 0 to 100 | 76 |
| Focus auto | CT | `0x08` | 0 or 1 | 1 |
| Zoom absolute | CT | `0x0B` | 100 to 400 | 100 |
| Power line frequency | PU | `0x05` | 0 off, 1 50 Hz, 2 60 Hz, 3 auto | not read |
| AE mode | CT | `0x02` | request stalls | - |
| Exposure absolute | CT | `0x04` | request stalls | - |

The processing unit's `bmControls` (`5f 14`) advertises power line frequency and hue. The first probe did not read either.

Exposure is handled by vendor selectors, listed under "Decoded value encodings".

## Audio

| Control | Unit | Selector | Length | Value at probe |
| --- | --- | --- | --- | --- |
| Audio mode (Pro models) | 10 | `0x1f` | 1 | `00` |
| Capture mode (Link 2, 2C) | 10 | `0x14` | 1 | `01` |
| AI noise reduction | 9 | `0x07` | 1 | `01` |

- Audio mode on the 2C Pro and 2 Pro: 0 Standard, 1 Wide, 2 Focus, 3 Original.
- Capture mode on the Link 2 and 2C: 0 Voice Suppression, 1 Voice Focus, 2 Music Balance. The official app does not use it for `4c05` or `4c06`, and LinkBar does not write it.
- Noise reduction: 0 off, 1 on.
- The official binary has no microphone keep-alive or standby control.

The official app reports audio modes as unavailable at 4K30 in portrait and switches to Original. The camera keeps the last audio mode across restarts. Input volume and mute are host-side CoreAudio properties on the USB audio device.

## Decoded value encodings

All multi-byte values are little-endian. `SendCommand` pads a short payload with zeros to the length the camera reports.

Exposure, primary unit:

- Auto exposure `0x1e`, 1 byte: 2 auto, 1 manual. Before it switches to manual the official app writes the current ISO and shutter back, so the picture does not jump.
- Exposure compensation `0x09`, `int16`: EV x 100. The official app offers -3 to 3.
- ISO `0x19`, `uint16`: the ISO number, 100 to 3200.
- Shutter `0x1d`, `uint16`: the denominator of the shutter time, so 100 means 1/100 s. In auto exposure the camera reports speeds between the ones the official app lists (120 and 125 were seen), so LinkBar shows the nearest listed speed.
- Exposure curve `0x10` is a tone curve the official app edits as a spline. It is not a manual exposure control and LinkBar leaves it alone. A read returns 255 bytes: one leading byte, then 127 `uint16` samples. On this camera they read 0, 0, 4, 8 and so on up to 500, a straight line. The write format has not been decoded.

Feature mask, primary `0x1b`, `uint16`. Read it, change one bit and write it back:

| Bit | Feature |
| --- | --- |
| 0 | AI zoom |
| 2 | HDR |
| 3 | Horizontal flip |
| 5 | Vertical screen |
| 6 | Startup parameters |
| 7 | Single-tap tracking |
| 8 | Auto tracking |
| 9 | Smart adjustment |
| 10 | Forced vertical |
| 11 | Mute in privacy mode |
| 12 | Vertical flip |
| 13 | Low resolution |
| 15 | Host adjusts mic volume |

The 2C Pro refuses bit 11: it reads back 0 after a write of 1, so LinkBar does not offer it. Bits 2, 3, 12 and 15 write and read back. Bit 15 is confirmed on the 2C Pro.

Single-byte choices:

- Filter, secondary `0x16`: 0 none, 3 portrait, 4 daylight, 5 vintage 1, 6 vintage 2, 7 neon, 8 clear.
- Composition style, primary `0x13`: 1 head, 2 half body, 3 whole body. It writes and reads back while idle. Head is confirmed by eye on firmware v0.3.5.8. LinkBar sets head when the user switches auto framing on.
- Track speed, primary `0x12`: 0 fast, 1 normal, 2 slow. Writes read back but made no visible difference on the 2C Pro, so LinkBar leaves it at the camera's default.

Not in the camera: background blur, bokeh, background replacement, green screen, beauty and 3D LUTs. In Link Controller 2.2.5 these belong to `VirtualCameraController` and run in the camera extension on the Mac (segmentation models, Metal blur, `neural_lut`). `MacUVCCameraExtendController` has no command for them.

Status:

- Device status, primary `0x0b`: byte 3 is 1 while a stream is open (confirmed: `31 2d 00 01 00` streaming, `2f 00 00 00 00` idle), byte 4 is 1 during a firmware upgrade.
- Privacy mode is written at secondary `0x0f` (1 byte). Its state is read from bit 0 of the video mode payload at offset `0x36`.
- The serial number is ASCII at primary `0x0c`. This camera has no USB serial string, so LinkBar keys saved presets on the vendor serial.

## Selector map

"Sent" is the length the official app passes. "Reported" is `GET_LEN` on the 2C Pro.

| Unit | Selector | Official functions | Sent | Reported | Access | Value at probe | Status |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 9 | 0x02 | SetVideoMode, GetVideoMode | 56 | 61 | GET/SET | (29 bytes) | Confirmed |
| 9 | 0x03 | GetDeviceInfo, GetCameraType | - | 234 | GET/SET | (omitted) | Decoded |
| 9 | 0x04 | GetPTZVersionInfo | 255 | 262 | GET/SET | `00 00 00 00 00 00` | Never write |
| 9 | 0x05 | EnableGestureWork, GetGestureStatus | - | 1 | GET/SET | `00` | Decoded |
| 9 | 0x06 | GestureBinding, GetGestureBindingMap | - | 5 | GET/SET | `00 00 00 00 00` | Decoded |
| 9 | 0x07 | EnableAudioNoiseReduction, GetAudioNoiseStatus | 1 | 1 | GET/SET | `01` | Written |
| 9 | 0x08 | SetDrawBoxType, GetDrawBoxStatus | 1 | 102 | GET/SET | `8a 24 b0 91 00 10` | Length differs |
| 9 | 0x09 | SetExposureCompensation, GetExposureCompensation | - | 2 | GET/SET | `00 00` | Confirmed |
| 9 | 0x0a | SwitchStorageMode | 1 | 129 | GET/SET | `00` | Never write |
| 9 | 0x0b | GetDeviceStatus | - | 5 | GET | `2b 29 00 00 00` | Confirmed |
| 9 | 0x0c | GetSerialNumber | - | 32 | GET/SET | (omitted) | Decoded |
| 9 | 0x0e | LoadFactoryDefault | 1 | 1 | SET | - | Never write |
| 9 | 0x10 | SetExpouseCurve, GetExpouseCurve | 255/256 | 255 | GET/SET | (31 bytes) | Decoded |
| 9 | 0x11 | SwitchSimpleClass, SwitchMscReadOnlyClass, SwitchNormalMode | 1 | 1 | GET/SET | `00` | Never write |
| 9 | 0x12 | SetTrackSpeed, GetTrackSpeed | 1 | 1 | GET/SET | `01` | Written |
| 9 | 0x13 | SetCompositionStyle, GetCompositionStyle | 1 | 1 | GET/SET | `01` | Confirmed |
| 9 | 0x14 | GetTrackObjLists | - | 97 | GET | `00` | Decoded |
| 9 | 0x15 | SetTrackObj | - | 16 | GET/SET | (16 bytes) | Confirmed |
| 9 | 0x16 | SetPanTiltRelative, GetPanTiltRelative | 4 | 4 | GET/SET | `00 03 00 03` | Decoded |
| 9 | 0x18 | SetCompositionBias, GetCompositionBias | 4 | 4 | GET/SET | `00 00 00 00` | Decoded |
| 9 | 0x19 | SetISOValue, GetISOValue | 8 | 2 | GET/SET | `9d 00` | Confirmed |
| 9 | 0x1a | GetPanTiltAbsoluteValue, SetPanTiltAbsolute | 8 | 8 | GET/SET | `00 d0 02 40 00 00 00 00` | Confirmed |
| 9 | 0x1b | EnableExtendFuncWork, GetExtendFuncStatus | - | 2 | GET/SET | `cc 01` | Confirmed |
| 9 | 0x1c | GetCameraPlayRes | - | 10 | GET/SET | (10 bytes) | Decoded |
| 9 | 0x1d | Shutter value | 2 | 2 | GET/SET | `64 00` | Confirmed |
| 9 | 0x1e | EnableAutoExposure, GetAutoExposureStatus | 1 | 1 | GET/SET | `02` | Confirmed |
| 10 | 0x01 | GetReportData | - | 8 | GET | (omitted) | Decoded |
| 10 | 0x02 | GetReportData | 32 | 32 | GET/SET | (omitted) | Decoded |
| 10 | 0x03 | SetPtzTrackingBox | 9 | 9 | SET | - | Decoded |
| 10 | 0x04 | GetImageTemplateInfo, SetImageTemplate, DeleteTemplate | 11 | 11 | GET/SET | (11 bytes) | Decoded |
| 10 | 0x05 | GetImageTemplateName, SetImageTemplateName | 129 | 129 | GET/SET | (omitted) | Decoded |
| 10 | 0x07 | SetTimestamp | 8 | 8 | SET | - | Decoded |
| 10 | 0x08 | GetFillLightParam | - | 8 | GET/SET | `00 00 00 00 00 00 00 00` | Decoded |
| 10 | 0x09 | SetIQSwitch | - | 1 | GET/SET | `00` | Decoded |
| 10 | 0x0c | RestoreFactorySet | 1 | 2 | SET | - | Never write |
| 10 | 0x0f | SetPrivacyMode, GetPrivacyMode | 1 | 2 | GET/SET | `03 00` | Length differs |
| 10 | 0x13 | SetHostPTZ | 8 | 8 | GET/SET | `03 00 00 00 00 00 00 00` | Confirmed |
| 10 | 0x14 | GetAudioCaptureMode, SetAudioCaptureMode | 1 | 1 | GET/SET | `01` | Decoded |
| 10 | 0x15 | SetTrackForbiddenArea, GetTrackForbiddenArea | 90 | 90 | GET/SET | (26 bytes) | Decoded |
| 10 | 0x16 | SetFilter, GetFilter | 1 | 1 | GET/SET | `00` | Confirmed |
| 10 | 0x17 | EnterTrackForbiddenAreaSetting, ExitTrackForbiddenAreaSetting | 1 | 1 | GET/SET | `00` | Decoded |
| 10 | 0x18 | GetNewTrackObjLists | - | 49 | GET | (17 bytes) | Confirmed |
| 10 | 0x1a | SetDefaultTrackMode, GetDefaultTrackMode | 1 | 1 | GET/SET | `01` | Decoded |
| 10 | 0x1b | ForceSetSmatrWhiteBoard | 1 | 1 | GET/SET | `01` | Decoded |
| 10 | 0x1c | EnableHorizontalCorrection, GetEnableHorizontalCorrection | 1 | 25 | GET/SET | (25 bytes) | Length differs |
| 10 | 0x1d | GetUDiskOpenCount, SetUDiskOpenCount | 4 | 4 | GET/SET | `00 00 00 00` | Never write |
| 10 | 0x1e | GetRealZoomValue | - | 2 | GET/SET | `96 00` | Confirmed |
| 10 | 0x1f | GetAudioDirectionMode, SetAudioDirectionMode | 1 | 1 | GET/SET | `00` | Written |
| 11 | 0x03 | GetPresetSupportNum | - | 1 | GET | `0a` | Decoded |
| 11 | 0x04 | SetCurrentPreset, GetCurrentPreset | 1 | 1 | GET/SET | `03` | Decoded |
| 11 | 0x05 | GotoPreset | 1 | 1 | SET | - | Decoded |
| 11 | 0x06 | SetPresetStatus, GetPresetStatus, DeletePreset | 66 | 10 | GET/SET | (10 bytes) | Length differs |
| 11 | 0x07 | SyncLocalPresetToCamera | 62 | 10 | GET/SET | (10 bytes) | Length differs |
| 11 | 0x1b | GetCurrentPresetId, SetCurrentPresetId | 1 | 1 | GET/SET | `01` | Decoded |
| 11 | 0x1c | GetPresetInfoFromCamera, SyncPresetInfoToCamera | 127 | 127 | GET/SET | (31 bytes) | Decoded |
| 11 | 0x1f | GetTrackAreaInfo, SetTrackAreaInfo | 19 | 19 | GET/SET | (19 bytes) | Decoded |

Note: primary `0x1a` is not a gimbal position on the 2C Pro and is never read or written there.

Selectors present on the camera with no decoded function are listed in `../probe/probe-out.txt`.

## Never-write list

- Primary `0x0a` storage mode, `0x0e` factory default, `0x11` USB class switch, `0x04` gimbal firmware command.
- Secondary `0x0c` restore factory settings, `0x1d` storage open count.
- Any selector for serial number, licence, public key, firmware upgrade, file upload or download, or script execution.

## Verifying a decoded control

1. Scan all selectors with the feature off: `linkctl diag scan --out before.json`. Scans hold the serial number, so keep them out of git.
2. Change the feature in the official app and scan again.
3. Scan a third time while idle to find values that drift on their own.
4. Diff with `linkctl diag diff <before> <after> --idle <idle>`, then confirm by writing the candidate value and reading it back.
5. Record the firmware version with the result.
