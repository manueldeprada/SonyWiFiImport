# Sony Wi-Fi Import

<img src="Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="96" align="right" alt="">

Receives photos and videos from a Sony camera's **Send to Computer** over Wi-Fi. Requires macOS 27. Tested with an ILCE-6400 (a6400). Not affiliated with Sony.

**[Download the latest release](https://github.com/manueldeprada/SonyWiFiImport/releases/latest)** (signed with Developer ID and notarized), then move the app to Applications.

<p align="center"><img src="docs/screenshot.png" width="560" alt="Sony Wi-Fi Import main window, ready to import"></p>

## Setup

1. **Pair once over USB.** Set the camera's USB Connection to Mass Storage, click **Pair camera…** and connect the camera. Then choose **Use with Sony Wi-Fi Import** for the camera in the menu bar's accessories menu.
2. **On the camera, choose Send to Computer.** The app imports new files by itself and keeps listening from the menu bar.

A file is imported once per camera, even if you later move or delete it. If an import fails, end Send to Computer on the camera and start it again; the Activity window shows each step.

## Changes from SonyWirelessTransfer

This app is a rewrite of [RoyHansson/SonyWirelessTransfer](https://github.com/RoyHansson/SonyWirelessTransfer):

- **Pairing works on macOS 27** through AccessoryAccess, which replaces libusb run as root, and on cameras other than the A6000.
- **Each Mac has its own pairing ID.** The original used one ID for every installation.
- **The camera starts every import, and the app never probes it.** The original's periodic probe blocked the camera's single PTP/IP connection.
- **Sessions end cleanly** with Sony's end-of-transfer operation and CloseSession.
- **Downloads stream to disk** and only appear under their real name when complete.

[docs/how-it-works.md](docs/how-it-works.md) describes the pairing command, discovery and session.

## Build

Requires Xcode 27, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and a paid developer team, because the Claim USB Accessory capability needs a provisioning profile. Set your team in `project.yml`, then:

```sh
xcodegen generate
xcodebuild -scheme SonyWiFiImport -allowProvisioningUpdates build
```

`scripts/release.sh` builds a signed and notarized release.

## Credits

Roy Hansson (SonyWirelessTransfer, MIT), Clemens Fruhwirth (USB pairing command, 2016), and [libgphoto2](https://github.com/gphoto/libgphoto2) (Sony PTP/IP operations `0x9280` and `0x9281`).

## License

MIT
