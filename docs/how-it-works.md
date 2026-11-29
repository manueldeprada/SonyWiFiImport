# How Send to Computer works

This document describes the three protocols the app uses and the camera behavior that shaped its design. Observations come from an ILCE-6400 on firmware current in November 2026, captured with `tcpdump` on the Mac. All multi-byte values are little-endian.

## Pairing over USB

Send to Computer only talks to a computer whose ID was written to the camera over USB. The camera must be in USB Mass Storage mode (`054c:0ca8` on the a6400, interface class 08, subclass 06, protocol 50: SCSI over Bulk-Only Transport).

The write is one vendor SCSI command, reverse engineered by Clemens Fruhwirth in 2016:

1. GET MAX LUN (class request `A1 FE`). The command goes to the highest LUN; the a6400 reports 1.
2. A Command Block Wrapper with tag 1, a data length of 8192, direction out, and the 9-byte CDB `7A 04 00 00 00 00 00 00 00`.
3. An 8192-byte payload:

   | Offset | Bytes | Content |
   |---|---|---|
   | 0 | 5 | `25 01 00 00 08` |
   | 17 | 16 | Computer name, up to 7 ASCII characters as UTF-16LE |
   | 177 | 4 | `10 00 00 00` |
   | 181 | 16 | The 16-byte ID, as two 8-byte halves |

   All other bytes are zero.
4. The Command Status Wrapper. Status 0 means the camera stored the ID.

The app generates a random ID per Mac. Each half starts with `FF FF`, like the IDs Sony's own software writes.

On macOS 27, a process cannot open a mass storage interface through IOKit, even as root: `IOCreatePlugInInterfaceForService` returns `kIOReturnNoResources` and `IOUSBHostInterface` returns `kIOReturnInternalError`, with or without capturing the device. AccessoryAccess is the supported route. The app registers a listener, the user assigns the camera to the app from the menu bar's accessories menu, and AccessoryAccess hands over an `IOUSBHostDevice` whose interface the app can open. The app needs the `com.apple.developer.accessory-access.usb` entitlement for this.

## Discovery over SSDP

While Send to Computer waits for a computer, the camera multicasts SSDP NOTIFY messages to `239.255.255.250:1900`, a burst of four about every 2.5 seconds. The app listens for this one:

```
NOTIFY * HTTP/1.1
NT: urn:microsoft-com:device:mtp:1
NTS: ssdp:alive
USN: uuid:00000000-0001-0010-8000-d44da4bd1dc3::urn:microsoft-com:device:mtp:1
X-AV-Server-Info: av=5.0; hn=""; cn="Sony Corporation"; mn="SonyImagingDevice"; mv="1.0";
```

The UUID in the USN identifies the camera; its last 12 hex digits are the camera's Wi-Fi MAC address. At launch, and after a network change, the app also sends an M-SEARCH for `urn:microsoft-com:device:mtp:1` so it finds a camera that was already waiting.

## Transfer over PTP/IP

The camera serves PTP/IP (CIPA DC-005) on TCP port 15740. A session:

1. **Init.** On a first connection, InitCommandRequest with the paired ID, the computer name and protocol version 1.0. The camera answers InitCommandAck with a connection number, its own GUID and its name ("ILCE-6400"), or InitFail when the ID is unknown. A second connection sends InitEventRequest with the connection number and gets InitEventAck.
2. **OpenSession** (`0x1002`, session 1, transaction 0), then **GetDeviceInfo** (`0x1001`). The camera reports the MTP vendor extension with manufacturer "Sony Corporation", and lists operations `0x9280` and `0x9281`.
3. **Sony start.** Operation `0x9280` with parameter 4 and an 18-byte data-out block (`02 00 00 00 02 00 00 00`, eight zero bytes, `01 01`), then `0x9281` with parameter 4, which returns data that the app discards. libgphoto2 sends this pair because "some Sony cameras expect this before filesystem reading is available".
4. **Listing.** GetObjectHandles (`0x1007`, all storages, all formats) and GetObjectInfo (`0x1008`) for each handle.
5. **Downloads.** GetObject (`0x1009`) per file. StartData carries the 64-bit total length; Data and EndData packets carry the bytes, which the app writes to disk as they arrive.
6. **Sony end.** `0x9280` with parameter 4 and a 16-byte block (`00 00 00 00 05 00 00 00`, eight zero bytes), then `0x9281`. libgphoto2: "Sony cameras expect to be issued this shutdown command after any operation in PTPIP mode".
7. **CloseSession** (`0x1003`), then both connections close.

Sending data to the camera (step 3 and 6) uses data phase 2 in the operation request, followed by a StartData and an EndData packet from the Mac.

## Camera behavior the design depends on

- **One connection at a time.** The PTP/IP server serves a single client. An abandoned connection stays half-closed on the camera for 10 to 30 seconds and blocks new ones. The app therefore never probes the port, makes one connection attempt at a time, and resets (rather than closes) a connection it gives up on.
- **Announces before listening.** The first NOTIFY can arrive before the server accepts connections, so the app waits 2 seconds before connecting.
- **Silent during a session.** The camera stops announcing while a session runs.
- **Keeps announcing after a session.** After a transfer the camera can stay in Send to Computer and announce again, but it does not answer a new InitCommandRequest. The app ignores a camera's announcements after a session until it has been silent for 15 seconds or sends `ssdp:byebye`.
