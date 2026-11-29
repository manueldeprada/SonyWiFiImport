# Sony Wi-Fi Import

<p align="center"><img src="Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" alt="App icon"></p>

Sony Wi-Fi Import is a macOS 27 app that receives photos and videos from a Sony camera's **Send to Computer** over Wi-Fi. It is not affiliated with Sony.

It has been tested with an ILCE-6400 (a6400). Other Sony cameras that offer Send to Computer use the same protocol and should work.

## Requirements

- macOS 27 or later.
- A Sony camera with Send to Computer, and a USB cable for the one-time pairing.
- The camera and the Mac on the same Wi-Fi network.

## Install

Download the latest release, unzip it, and move **Sony Wi-Fi Import** to Applications.

## First import

1. **Pair the camera once.** Click **Pair camera…** and follow the steps:
   set the camera's USB Connection to Mass Storage, click Start and connect the camera by USB.
   Then click the accessories icon (a plug) in the menu bar, choose the camera and select **Use with Sony Wi-Fi Import**.
   macOS 27 gives an app access to a USB device only after you choose this.
2. **Connect the camera to your Wi-Fi network.** On the a6400 this is Network › Wi-Fi Settings › Access Point Set.
3. **On the camera, choose Send to Computer.** The app imports the new photos and videos by itself.

The app keeps running in the menu bar when you close its window, so it imports whenever the camera sends.

## Behavior

- **New files only.** The app remembers which files it imported from each camera, so files you move or delete are not imported again. Files already in the folder with the same name and size are skipped too.
- **Folders.** One folder per capture day (the default), Photos and Videos folders, or no subfolders.
- **Dates.** Each file gets the camera's capture time as its creation and modification date.
- **No half files.** A download is written to a hidden partial file and gets its real name only when complete.
- **File types.** JPEG, RAW (ARW), HEIF and the camera's video formats. Sidecar files such as clip XML files are left on the camera.
- **Reset.** Settings › Reset restores the defaults and forgets cameras and the import history. It can keep this Mac's pairing ID, or discard it, in which case the camera has to be paired again.

## Troubleshooting

- **The camera says the computer information is not set.** Pair the camera (step 1).
- **The app never sees the camera.** Check that both are on the same network, that macOS allows the app local network access (System Settings › Privacy & Security › Local Network), and that the network does not isolate its clients, as some guest networks do.
- **"The camera accepted the connection but did not answer."** End Send to Computer on the camera and start it again.
- **Anything else.** The Activity window (from the main window or the menu bar icon) shows each step. The same messages are in Console under the subsystem `com.manueldeprada.SonyWiFiImport`.

## How it works

Pairing writes a 16-byte ID and a short computer name to the camera with a Sony vendor SCSI command over USB. In Send to Computer, the camera announces itself with SSDP and opens a PTP/IP server on port 15740. The app downloads over that connection with standard PTP operations, framed by two Sony operations at the start and end of the session. [docs/how-it-works.md](docs/how-it-works.md) has the packet layouts and the camera behavior they were derived from.

## Changes from SonyWirelessTransfer

This app started as a rewrite of [RoyHansson/SonyWirelessTransfer](https://github.com/RoyHansson/SonyWirelessTransfer), which stopped working on macOS 27. The main differences:

- **Pairing on macOS 27.** On macOS 27 the original's USB access (libusb, run as root) can no longer open the camera's mass storage interface. This app uses Apple's AccessoryAccess framework, with no root helper, admin password or libusb.
- **Pairing errors are reported.** The original passed the A6000's USB product ID (`054c:07c3`) to its helper, so the a6400 (`054c:0ca8`) was never found, and the helper exited with success anyway. This app finds any Sony camera in Mass Storage mode and reports failures.
- **One pairing ID per Mac.** The original wrote the same ID for every installation, so a camera paired with one copy accepted any other copy on the network. This app generates an ID for each Mac.
- **No probing.** The original's automatic mode opened and closed a TCP connection to the camera every 10 seconds. The camera serves one connection at a time and keeps an abandoned one for 10 to 30 seconds, which made real transfers time out. This app connects only after the camera asks, resets failed connections, and never re-imports while the camera keeps announcing after a session.
- **The camera starts every import.** The original had a Transfer button that only worked when pressed before Send to Computer. This app has no such button.
- **Clean session end.** The app sends Sony's end-of-transfer operation and CloseSession, as libgphoto2 does.
- **Large files.** Downloads stream to disk instead of memory, and sizes are 64-bit.
- **App behavior.** One instance at a time, Quit quits, import history, folder layouts, notifications, and a reset.

## Build from source

Requirements: Xcode 27, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and a paid Apple Developer Program team, because the Claim USB Accessory capability (`com.apple.developer.accessory-access.usb`) needs a provisioning profile.

Set your team ID and bundle ID prefix in `project.yml`, then:

```sh
xcodegen generate
xcodebuild -scheme SonyWiFiImport -allowProvisioningUpdates build
xcodebuild -scheme SonyWiFiImport -allowProvisioningUpdates test
```

`scripts/release.sh` archives, signs with Developer ID, notarizes and packages a release. `scripts/make-icon.swift` renders the app icon.

## Credits

- Roy Hansson wrote [SonyWirelessTransfer](https://github.com/RoyHansson/SonyWirelessTransfer) (MIT), the starting point of this app.
- Clemens Fruhwirth reverse engineered Sony's USB pairing command in 2016 (`sony-guid-setter`).
- [libgphoto2](https://github.com/gphoto/libgphoto2) documents Sony's PTP/IP start and end operations, `0x9280` and `0x9281`, and [sony-pm-alt](https://github.com/falk0069/sony-pm-alt) describes Send to Computer's discovery.

## License

MIT. See [LICENSE](LICENSE).
